import SwiftUI
import AppKit
import CoreAudio
import IOBluetooth
import IOKit
import Combine

// MARK: - Brightness via private DisplayServices (same API the original uses)

final class BrightnessService: ObservableObject {
    static let shared = BrightnessService()
    @Published var brightness: Float = 0.5
    @Published var available = false

    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private var getFn: GetFn?
    private var setFn: SetFn?
    private var loaded = false

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let g = dlsym(h, "DisplayServicesGetBrightness"),
              let s = dlsym(h, "DisplayServicesSetBrightness") else { return }
        getFn = unsafeBitCast(g, to: GetFn.self)
        setFn = unsafeBitCast(s, to: SetFn.self)
        available = getFn != nil && setFn != nil
        if available { refresh() }
    }

    func refresh() {
        load()
        guard let getFn else { available = false; return }
        var v: Float = 0
        if getFn(CGMainDisplayID(), &v) == 0 {
            brightness = min(max(v, 0), 1)
            available = true
        }
    }

    func set(_ value: Float) {
        load()
        guard let setFn else { return }
        let v = min(max(value, 0), 1)
        if setFn(CGMainDisplayID(), v) == 0 {
            brightness = v
            HudService.showFromAnywhere(kind: .brightness, fraction: v)
        }
    }
}

// MARK: - Audio output devices

struct AudioDeviceInfo: Identifiable, Equatable {
    var id: AudioDeviceID
    var name: String
}

@MainActor
final class AudioDeviceService: ObservableObject {
    static let shared = AudioDeviceService()
    @Published var devices: [AudioDeviceInfo] = []
    @Published var currentID: AudioDeviceID = 0

    func refresh() {
        var size = UInt32(MemoryLayout<UInt32>.size)
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &devicesAddr, 0, nil, &size) == noErr, size > 0 else { return }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &devicesAddr, 0, nil, &size, &ids) == noErr else { return }
        devices = ids.compactMap { id in
            guard let name = Self.deviceName(id) else { return nil }
            return AudioDeviceInfo(id: id, name: name)
        }
        currentID = Self.defaultOutputID() ?? 0
    }

    func setDefault(id: AudioDeviceID) {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var dev = id
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &dev)
        if status == noErr {
            currentID = id
            VolumeService.shared.refresh()
        }
    }

    private static func defaultOutputID() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &addr, 0, nil, &size, &id) == noErr else { return nil }
        return id
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? {
        var size = UInt32(MemoryLayout<CFString>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var cf: CFString?
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cf) == noErr, let cf else { return nil }
        return cf as String
    }

    private var volumeListenerFirstAt: Date?

    /// Install a listener for default-output volume changes (media keys etc.)
    /// so the edge HUD can react to external volume changes. The first
    /// callback (registration-time) only syncs the value, no HUD flash.
    func installVolumeListener() {
        guard let dev = Self.defaultOutputID() else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput, mElement: 0)
        let queue = DispatchQueue.global(qos: .utility)
        AudioObjectAddPropertyListenerBlock(dev, &addr, queue) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { VolumeService.shared.refresh(); return }
                let now = Date()
                if let first = self.volumeListenerFirstAt, now.timeIntervalSince(first) >= 2 {
                    VolumeService.shared.refreshExternal()
                } else {
                    if self.volumeListenerFirstAt == nil { self.volumeListenerFirstAt = now }
                    VolumeService.shared.refresh()
                }
            }
        }
    }
}

// MARK: - Edge HUD capsule (SideVolume-style)

enum HudKind { case volume, brightness }

@MainActor
final class HudService: ObservableObject {
    static let shared = HudService()
    @Published var kind: HudKind = .volume
    @Published var fraction: Float = 0.5
    @Published var visible = false

    private var window: NSPanel?
    private var hideWork: DispatchWorkItem?

    /// Callable from any isolation context (volume/brightness setters).
    nonisolated static func showFromAnywhere(kind: HudKind, fraction: Float) {
        Task { @MainActor in HudService.shared.show(kind: kind, fraction: fraction) }
    }

    private static let launchTime = Date()

    func show(kind: HudKind, fraction: Float) {
        // Registration-time listener bursts must not flash the HUD on launch.
        guard Date().timeIntervalSince(Self.launchTime) > 3 else { return }
        self.kind = kind
        self.fraction = min(max(fraction, 0), 1)
        visible = true
        presentWindow()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.visible = false }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    private func presentWindow() {
        guard let screen = NSScreen.main else { return }
        if window == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 26, height: 150),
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
        let hosting = NSHostingView(rootView: HudView().environmentObject(self))
        hosting.autoresizingMask = [.width, .height]
        hosting.sizingOptions = []
        window.contentView = hosting
        let f = screen.frame
        window.setFrame(NSRect(x: f.maxX - 26 - 10, y: f.midY - 75, width: 26, height: 150), display: true)
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            window.animator().alphaValue = 1
        }
        // Fade handled by `visible` state in the view; window stays ordered
        // for the next show (cheap), alpha animated there too.
    }

    func hideSoon() {
        guard let window else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.window?.orderOut(nil)
        })
    }
}

private struct HudView: View {
    @EnvironmentObject var hud: HudService

    var body: some View {
        ZStack {
            Capsule().fill(Color.black.opacity(0.72))
            VStack(spacing: 8) {
                Image(systemName: hud.kind == .volume ? "speaker.wave.3" : "sun.max.fill")
                    .font(.system(size: 10)).foregroundStyle(.white)
                ZStack(alignment: .bottom) {
                    Capsule().fill(Color.white.opacity(0.18))
                        .frame(width: 6, height: 86)
                    Capsule().fill(Color.white)
                        .frame(width: 6, height: CGFloat(hud.fraction) * 86)
                }
            }
            .padding(.vertical, 10)
        }
        .opacity(hud.visible ? 1 : 0)
        .animation(.easeInOut(duration: 0.2), value: hud.visible)
        .onChange(of: hud.visible) { vis in
            if !vis { HudService.shared.hideSoon() }
        }
    }
}

// MARK: - AirPods (paired-device battery + connect popup)

struct AirPodInfo: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var connected: Bool
    var battery: Int?    // percent, when the device exposes it
}

@MainActor
final class AirPodsService: ObservableObject {
    static let shared = AirPodsService()
    @Published var devices: [AirPodInfo] = []

    private var timer: Timer?
    private var wasConnected: Set<String> = []

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return }
        var out: [AirPodInfo] = []
        for d in paired {
            let name = d.name ?? ""
            guard name.localizedCaseInsensitiveContains("airpod") else { continue }
            let connected = d.isConnected()
            var battery: Int? = nil
            if connected {
                // BatteryBuddy-style KVC probe, AirPods devices only.
                if let n = d.value(forKey: "batteryLevel") as? NSNumber {
                    battery = n.intValue
                } else if let dict = d.value(forKey: "batteryLevel") as? NSDictionary,
                          let v = dict.allValues.first as? NSNumber {
                    battery = v.intValue
                }
            }
            out.append(AirPodInfo(name: name, connected: connected,
                                   battery: battery.map { min(max($0, 0), 100) }))
        }
        let nowConnected = Set(out.filter(\.connected).map(\.name))
        let newly = nowConnected.subtracting(wasConnected)
        if !newly.isEmpty, timer != nil {
            if let first = out.first(where: { newly.contains($0.name) }) {
                AirPodsPopup.shared.show(name: first.name, battery: first.battery)
            }
        }
        wasConnected = nowConnected
        devices = out
    }
}

// MARK: - AirPods connect popup (under the island)

@MainActor
final class AirPodsPopup: ObservableObject {
    static let shared = AirPodsPopup()
    @Published var name = ""
    @Published var battery: Int?
    @Published var visible = false
    private var window: NSPanel?
    private var hideWork: DispatchWorkItem?

    func show(name: String, battery: Int?) {
        self.name = name
        self.battery = battery
        visible = true
        present()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.visible = false; self?.window?.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    private func present() {
        guard let screen = NSScreen.main else { return }
        if window == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 230, height: 54),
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
        let hosting = NSHostingView(rootView: AirPodsPopupView().environmentObject(self))
        hosting.autoresizingMask = [.width, .height]
        hosting.sizingOptions = []
        window.contentView = hosting
        let f = screen.frame
        let y = SettingsStore.shared.islandMode == .floating ? f.maxY - 24 - 6 - 62 : f.maxY - 54 - 40
        window.setFrame(NSRect(x: f.midX - 115, y: y - 54, width: 230, height: 54), display: true)
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            window.animator().alphaValue = 1
        }
    }
}

private struct AirPodsPopupView: View {
    @EnvironmentObject var popup: AirPodsPopup

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "airpods").font(.system(size: 18)).foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text(popup.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                if let b = popup.battery {
                    HStack(spacing: 5) {
                        Image(systemName: b < 25 ? "battery.25" : (b < 60 ? "battery.50" : "battery.100"))
                            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.75))
                        Text("\(b)%").font(.system(size: 10)).foregroundStyle(.white.opacity(0.75))
                    }
                } else {
                    Text("Connected").font(.system(size: 10)).foregroundStyle(.white.opacity(0.65))
                }
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .background(Color.black.opacity(0.88))
        .cornerRadius(18)
        .padding(4)
    }
}

// MARK: - Per-app output volume (CoreAudio process objects, best-effort)

struct AudioProcessInfo: Identifiable, Equatable {
    var id: AudioObjectID
    var pid: Int32
    var name: String
    var volume: Float
}

/// 'volo' — per-process output volume scalar (not in public headers;
/// used by open-source audio tools; access is best-effort).
private let kAudioProcessPropertyVolumeForOutput: AudioObjectPropertySelector = 0x766F6C6F

@MainActor
final class AudioProcessService: ObservableObject {
    static let shared = AudioProcessService()
    @Published var processes: [AudioProcessInfo] = []

    func refresh() {
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &addr, 0, nil, &size) == noErr, size > 0 else { return }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &addr, 0, nil, &size, &ids) == noErr else { return }
        var out: [AudioProcessInfo] = []
        for id in ids {
            guard AudioObjectHasProperty(id, &addr) || true else { continue }
            guard let pid = Self.int32Property(id, kAudioProcessPropertyPID),
                  let vol = Self.floatProperty(id, kAudioProcessPropertyVolumeForOutput) else { continue }
            // Skip our own process and system daemons with no UI identity.
            if pid == ProcessInfo.processInfo.processIdentifier { continue }
            let bundle = Self.stringProperty(id, kAudioProcessPropertyBundleID) ?? ""
            let name = Self.appName(forBundleID: bundle, pid: pid)
            if name.isEmpty { continue }
            out.append(AudioProcessInfo(id: id, pid: pid, name: name, volume: vol))
        }
        processes = out.sorted { $0.name < $1.name }
    }

    func setVolume(_ proc: AudioProcessInfo, _ value: Float) {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyVolumeForOutput,
            mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var v = min(max(value, 0), 1)
        let status = AudioObjectSetPropertyData(proc.id, &addr, 0, nil,
                                                UInt32(MemoryLayout<Float>.size), &v)
        if status == noErr, let i = processes.firstIndex(where: { $0.id == proc.id }) {
            processes[i].volume = v
        }
    }

    private static func appName(forBundleID bundleID: String, pid: Int32) -> String {
        if !bundleID.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return (FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension
        }
        if let app = NSRunningApplication(processIdentifier: pid) {
            return app.localizedName ?? bundleID
        }
        return bundleID
    }

    private static func int32Property(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Int32? {
        var v: Int32 = 0
        var size = UInt32(MemoryLayout<Int32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: selector,
                                              mScope: kAudioObjectPropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return v
    }

    private static func floatProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Float? {
        var v: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)
        var addr = AudioObjectPropertyAddress(mSelector: selector,
                                              mScope: kAudioObjectPropertyScopeOutput,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return v
    }

    private static func stringProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var size = UInt32(MemoryLayout<CFString>.size)
        var addr = AudioObjectPropertyAddress(mSelector: selector,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var cf: CFString?
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cf) == noErr, let cf else { return nil }
        return cf as String
    }
}

// MARK: - Power / charging (IOKit public power sources)

struct PowerInfo: Equatable {
    var percent: Int = -1
    var isCharging = false
    var isPlugged = false
}

@MainActor
final class PowerService: ObservableObject {
    static let shared = PowerService()
    @Published var power = PowerInfo()
    private var timer: Timer?
    private var wasPlugged = false

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        // IOKit power-source symbols are not in the CLT Swift overlay:
        // resolve them dynamically (same pattern as DisplayServices).
        guard let info = Self.psInfo(), !Self.psList(info).isEmpty,
              let desc = Self.psDescription(info, Self.psList(info)[0]) else { return }
        let current = desc["Current Capacity"] as? Int ?? -1
        let maxCap = desc["Max Capacity"] as? Int ?? 100
        let percent = maxCap > 0 && current >= 0 ? Int(round(Double(current) * 100.0 / Double(maxCap))) : -1
        let charging = desc["Is Charging"] as? Bool ?? false
        let plugged = (desc["Power Source State"] as? String) == "AC Power"
        power = PowerInfo(percent: percent, isCharging: charging, isPlugged: plugged)
        if plugged, !wasPlugged, percent >= 0 {
            AirPodsPopup.shared.show(name: charging ? "Charging" : "Plugged in", battery: percent)
        }
        wasPlugged = plugged
    }

    private static func loadIOKit() -> UnsafeMutableRawPointer? {
        // dlopen is process-wide cached by dyld; repeated calls are cheap.
        dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    }

    private static func psInfo() -> CFTypeRef? {
        guard let h = loadIOKit(), let sym = dlsym(h, "IOPSCopyPowerSourcesInfo") else { return nil }
        let fn = unsafeBitCast(sym, to: (@convention(c) () -> CFTypeRef?).self)
        return fn()
    }

    private static func psList(_ info: CFTypeRef) -> [CFTypeRef] {
        guard let h = loadIOKit(), let sym = dlsym(h, "IOPSCopyPowerSourcesList") else { return [] }
        let fn = unsafeBitCast(sym, to: (@convention(c) (CFTypeRef) -> CFTypeRef?).self)
        guard let list = fn(info) else { return [] }
        return (list as? [CFTypeRef]) ?? []
    }

    private static func psDescription(_ info: CFTypeRef, _ src: CFTypeRef) -> [String: Any]? {
        guard let h = loadIOKit(), let sym = dlsym(h, "IOPSGetPowerSourceDescription") else { return nil }
        let fn = unsafeBitCast(sym, to: (@convention(c) (CFTypeRef, CFTypeRef) -> CFTypeRef?).self)
        guard let desc = fn(info, src) else { return nil }
        return desc as? [String: Any]
    }
}
