import Foundation
import CoreMedia
import ScreenCaptureKit
import Combine

/// Port of the decompiled BeatListener.measure algorithm
/// (evidence/ghidra/beat-measure.c):
/// - two cascaded one-pole lowpasses per band path:
///   deep path alpha = 0.015, mid path alpha = 0.23 (decompiled constants)
/// - energies: bass = LP-deep^2, mid = (LPdeep - LPmid)^2, treble = (x - LPdeep)^2
/// - per-band running peaks decay x0.9975 per buffer (floor 0.0002),
///   level = min(rms / peak, 1.4)
/// - beat on bass mean-square energy: eps = eps*0.985 + E*0.015 per buffer;
///   beat when E > 2e-6 and E > eps*1.45 and >0.2s since the last beat;
///   strength = min((E/eps - 1.45)/3 + 0.4, 1)
final class BeatMeasure {
    private var a1: Float = 0, a2: Float = 0   // deep path (alpha 0.015)
    private var b1: Float = 0, b2: Float = 0   // mid path (alpha 0.23)
    private var peakBass: Float = 0, peakMid: Float = 0, peakTreble: Float = 0
    private var avgBassE: Float = 0
    private var lastBeat: Double = 0
    private(set) var beats = 0
    private(set) var lastBeatStrength: Float = 0

    func process(samples: [Float], now: Double) -> AudioLevels {
        guard !samples.isEmpty else { return .zero }
        var eBass: Float = 0, eMid: Float = 0, eTreble: Float = 0
        for x in samples {
            a1 += 0.015 * (x - a1)
            a2 += 0.015 * (a1 - a2)
            b1 += 0.23 * (x - b1)
            b2 += 0.23 * (b1 - b2)
            eBass += a2 * a2
            let midDiff = a2 - b2
            eMid += midDiff * midDiff
            let hi = x - a2
            eTreble += hi * hi
        }
        let n = Float(samples.count)
        let bassE = eBass / n, midE = eMid / n, trebleE = eTreble / n
        let bassRMS = sqrt(bassE), midRMS = sqrt(midE), trebleRMS = sqrt(trebleE)

        peakBass = max(bassRMS, peakBass * 0.9975)
        peakMid = max(midRMS, peakMid * 0.9975)
        peakTreble = max(trebleRMS, peakTreble * 0.9975)

        let bass = min(bassRMS / max(peakBass, 0.0002), 1.4)
        let mid = min(midRMS / max(peakMid, 0.0002), 1.4)
        let treble = min(trebleRMS / max(peakTreble, 0.0002), 1.4)

        // Beat tracking on bass mean-square energy (decompiled order:
        // update the running average first, then test).
        if avgBassE == 0 { avgBassE = bassE } else { avgBassE = bassE * 0.015 + avgBassE * 0.985 }
        var kick: Float = 0
        if bassE > 2e-6, bassE > avgBassE * 1.45, now - lastBeat > 0.2 {
            lastBeat = now
            beats += 1
            let strength = min((bassE / max(avgBassE, 1e-9) - 1.45) / 3.0 + 0.4, 1.0)
            lastBeatStrength = strength
            kick = strength
        }

        return AudioLevels(bass: bass, mid: mid, treble: treble, kick: kick, heard: max(bass, max(mid, treble)))
    }
}

/// Real system-audio capture via ScreenCaptureKit (48 kHz, stereo), mono
/// mixdown -> BeatMeasure -> LevelsFollower. Requires Screen Recording
/// permission; any failure falls back to simulated levels. Mirrors the
/// original's CATap/CoreAudio tap (its Info.plist audio-capture purpose
/// string), implemented with the public ScreenCaptureKit API instead.
@MainActor
final class AudioTapService: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
    static let shared = AudioTapService()

    enum TapState: Equatable {
        case off, starting, running, deniedOrFailed(String)
        var label: String {
            switch self {
            case .off: return "Off — using simulated levels"
            case .starting: return "Starting…"
            case .running: return "Running (real audio)"
            case .deniedOrFailed(let m): return "Unavailable: \(m) — simulated levels"
            }
        }
    }

    @Published var state: TapState = .off
    private var stream: SCStream?
    private let measure = BeatMeasure()
    private let lock = NSLock()
    var isRunning: Bool { state == .running }

    /// Start/stop to match (enabled && playing), mirroring
    /// BeatGlowController.update(playing:locked:) starting its listener
    /// only while music plays.
    func update(enabled: Bool, playing: Bool) {
        if enabled && playing {
            // Don't retry after a failure (permission-denied TCC would spam);
            // toggling the setting off/on retries.
            if stream == nil, state != .starting {
                if case .deniedOrFailed = state { return }
                Task { await start() }
            }
        } else if stream != nil {
            stop()
        }
    }

    func start() async {
        guard stream == nil else { return }
        state = .starting
        do {
            let content = try await SCShareableContent.current
            guard let display = content.displays.first else {
                state = .deniedOrFailed("no display"); return
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.sampleRate = 48000
            config.channelCount = 2
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 10)
            let s = SCStream(filter: filter, configuration: config, delegate: self)
            try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: DispatchQueue.global(qos: .utility))
            try await s.startCapture()
            stream = s
            state = .running
        } catch {
            state = .deniedOrFailed(error.localizedDescription)
            stream = nil
        }
    }

    /// Allow a fresh start attempt after the user toggles the setting.
    func resetAfterToggle() {
        if case .deniedOrFailed = state { state = .off }
    }

    func stop() {
        guard let s = stream else { state = .off; return }
        stream = nil
        state = .off
        Task { try? await s.stopCapture() }
    }

    // SCStreamOutput (called on a utility queue)
    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        // ScreenCaptureKit audio buffers are contiguous Float32 samples;
        // read them via the sample's CMBlockBuffer data pointer.
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil,
                                          totalLengthOut: &totalLength, dataPointerOut: &dataPtr) == noErr,
              let dataPtr, totalLength >= 4 else { return }
        let floatCount = totalLength / 4
        let bytes = UnsafeRawPointer(dataPtr).assumingMemoryBound(to: Float.self)
        let channels = sampleBuffer.formatDescription.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0) }.map { Int($0.pointee.mChannelsPerFrame) } ?? 1
        var samples: [Float] = []
        if channels >= 2 {
            // Stereo interleaved: mono mixdown (L+R)/2, like the original.
            samples.reserveCapacity(floatCount / channels)
            var i = 0
            while i + channels - 1 < floatCount {
                samples.append((bytes[i] + bytes[i + 1]) * 0.5)
                i += channels
            }
        } else {
            samples = Array(UnsafeBufferPointer(start: bytes, count: floatCount))
        }
        let duration = CMTimeGetSeconds(sampleBuffer.duration)
        let now = CACurrentMediaTime()
        lock.lock()
        let levels = measure.process(samples: samples, now: now)
        lock.unlock()
        let seconds = duration > 0 ? duration : Double(samples.count) / 48000.0
        Task { @MainActor in LevelsFollower.shared.follow(levels, seconds: seconds) }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in
            AudioTapService.shared.stream = nil
            AudioTapService.shared.state = .deniedOrFailed(message)
        }
    }
}
