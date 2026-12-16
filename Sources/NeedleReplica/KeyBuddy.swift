import SwiftUI
import AppKit
import AVFoundation
import Combine

// MARK: - Synthesized key sounds (office thock / retro clack)
//
// Generated PCM WAVs written once to Application Support — no bundled
// recordings. Office: heavily low-passed noise burst (soft thock).
// Retro: brighter noise + short 1.8 kHz ping (typewriter clack).

enum KeySoundProfile: String, CaseIterable {
    case office = "Office"
    case retro = "Retro"
}

@MainActor
final class KeySoundEngine {
    static let shared = KeySoundEngine()
    private var players: [String: AVAudioPlayer] = [:]
    private var variantIndex = 0
    private var lastPlay: Date = .distantPast
    private var filesReady = false

    private var soundDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NeedleReplica/KeySounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func prepare() {
        guard !filesReady else { return }
        filesReady = true
        for profile in KeySoundProfile.allCases {
            for down in [true, false] {
                for v in 0..<3 {
                    let name = "\(profile.rawValue.lowercased())-\(down ? "down" : "up")\(v).wav"
                    let url = soundDir.appendingPathComponent(name)
                    if !FileManager.default.fileExists(atPath: url.path) {
                        try? Self.makeClick(profile: profile, down: down, variant: v).write(to: url)
                    }
                }
            }
        }
    }

    func play(profile: KeySoundProfile, down: Bool) {
        prepare()
        let now = Date()
        guard now.timeIntervalSince(lastPlay) > 0.015 else { return }
        lastPlay = now
        variantIndex = (variantIndex + 1) % 3
        let name = "\(profile.rawValue.lowercased())-\(down ? "down" : "up")\(variantIndex).wav"
        let url = soundDir.appendingPathComponent(name)
        if let existing = players[name] {
            existing.currentTime = 0
            existing.play()
            return
        }
        if let p = try? AVAudioPlayer(contentsOf: url) {
            p.prepareToPlay()
            players[name] = p
            p.play()
        }
    }

    private static func makeClick(profile: KeySoundProfile, down: Bool, variant: Int) -> Data {
        let sr = 44100.0
        let dur = down ? 0.055 : 0.04
        let n = Int(sr * dur)
        var samples = [Float](repeating: 0, count: n)
        var lp: Float = 0
        var rng = SeededRNG(seed: UInt64(1000 + variant * 77 + (down ? 5 : 11) + (profile == .retro ? 33 : 0)))
        let alpha: Float = profile == .office ? 0.22 : 0.65
        let pingFreq: Double = profile == .retro ? 1800.0 : 700.0
        let decay: Double = down ? 90.0 : 140.0
        let pingAmp: Double = profile == .retro ? 0.5 : 0.12
        for i in 0..<n {
            let t: Double = Double(i) / sr
            let env: Double = exp(-t * decay)
            let noise = Float(rng.nextDouble() * 2 - 1)
            lp += alpha * (noise - lp)
            let ping: Double = sin(2.0 * Double.pi * pingFreq * t) * exp(-t * 260.0) * pingAmp
            samples[i] = Float((Double(lp) * env + ping * env) * 0.85)
        }
        return wavData(samples: samples, sampleRate: Int(sr))
    }

    private static func wavData(samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; data.append(contentsOf: withUnsafeBytes(of: &x) { $0 }) }
        func u16(_ v: UInt16) { var x = v.littleEndian; data.append(contentsOf: withUnsafeBytes(of: &x) { $0 }) }
        let byteRate = UInt32(sampleRate * 2)
        let dataBytes = UInt32(samples.count * 2)
        data.append(contentsOf: "RIFF".utf8); u32(36 + dataBytes); data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(byteRate); u16(2); u16(16)
        data.append(contentsOf: "data".utf8); u32(dataBytes)
        for s in samples {
            let v = Int16(max(-1, min(1, s)) * 32767)
            u16(UInt16(bitPattern: v))
        }
        return data
    }
}

private struct SeededRNG {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func nextDouble() -> Double {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Double(state % 100000) / 100000.0
    }
}

// MARK: - Global key listener (CGEvent tap; needs Accessibility)

@MainActor
final class KeyBuddyService: ObservableObject {
    static let shared = KeyBuddyService()

    @Published var statusText = "Off"
    @Published var wpm: Int = 0
    @Published var pressCount: Int = 0
    @Published var lastKeyCode: Int = -1

    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var keyTimes: [Date] = []
    private var window: NSPanel?
    private var hideWork: DispatchWorkItem?

    var profile: KeySoundProfile = .office

    func setEnabled(_ on: Bool) {
        if on { startTap() } else { stopTap() }
    }

    func reloadProfile(_ p: KeySoundProfile) {
        profile = p
        KeySoundEngine.shared.prepare()
    }

    private func startTap() {
        if tapPort != nil { statusText = "Listening"; return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let svc = Unmanaged<KeyBuddyService>.fromOpaque(refcon).takeUnretainedValue()
            let down = type == .keyDown
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            DispatchQueue.main.async { svc.handleKey(down: down, code: code) }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            statusText = "Grant Accessibility to NeedleReplica in Privacy settings to hear keys"
            return
        }
        tapPort = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        statusText = "Listening"
        KeySoundEngine.shared.prepare()
        presentWindow()
    }

    private func stopTap() {
        if let port = tapPort { CGEvent.tapEnable(tap: port, enable: false) }
        if let source = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tapPort = nil
        runLoopSource = nil
        statusText = "Off"
        window?.orderOut(nil)
    }

    private func handleKey(down: Bool, code: Int) {
        guard tapPort != nil else { return }
        lastKeyCode = code
        if down {
            pressCount += 1
            let now = Date()
            keyTimes.append(now)
            keyTimes = keyTimes.filter { now.timeIntervalSince($0) < 10 }
            // Words per minute from the last 10 s: (keys/5) words per 10s * 6.
            wpm = Int(Double(keyTimes.count) * 1.2)
        }
        KeySoundEngine.shared.play(profile: profile, down: down)
        presentWindow()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.window?.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private func presentWindow() {
        guard let screen = NSScreen.main else { return }
        if window == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 150, height: 118),
                                styleMask: [.nonactivatingPanel, .borderless],
                                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            window = panel
        }
        guard let window else { return }
        let hosting = NSHostingView(rootView: KeycapBuddyView().environmentObject(self))
        hosting.autoresizingMask = [.width, .height]
        hosting.sizingOptions = []
        window.contentView = hosting
        let f = screen.frame
        window.setFrame(NSRect(x: f.midX - 75, y: f.minY + 26, width: 150, height: 118), display: true)
        window.orderFrontRegardless()
    }
}

// MARK: - Michael the keycap buddy

private struct KeycapBuddyView: View {
    @EnvironmentObject var buddy: KeyBuddyService

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [.white, Color(white: 0.78)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 84, height: 84)
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 5)
                VStack(spacing: 5) {
                    HStack(spacing: 16) {
                        Circle().fill(Color.black).frame(width: 9, height: 9)
                        Circle().fill(Color.black).frame(width: 9, height: 9)
                    }
                    .offset(x: eyeOffset)
                    Capsule().fill(Color.black.opacity(0.75)).frame(width: 22, height: 4)
                }
            }
            .scaleEffect(pressScale)
            .animation(.spring(response: 0.18, dampingFraction: 0.55), value: buddy.pressCount)
            Text("\(buddy.wpm) wpm · Michael")
                .font(.system(size: 10, weight: .medium)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.black.opacity(0.55)).cornerRadius(8)
        }
        .frame(width: 150, height: 118)
    }

    private var pressScale: CGFloat {
        buddy.pressCount % 2 == 0 ? 0.94 : 1.0
    }
    private var eyeOffset: CGFloat {
        let c = buddy.lastKeyCode
        guard c >= 0 else { return 0 }
        return CGFloat((c % 5) - 2) * 1.6
    }
}
