import SwiftUI
import Combine

/// Audio band levels. Field order mirrors Needle's BeatListener.Levels.
struct AudioLevels: Equatable {
    var bass: Float = 0
    var mid: Float = 0
    var treble: Float = 0
    var kick: Float = 0
    var heard: Float = 0

    static let zero = AudioLevels()

    /// Loudness normalisation decompiled from LyricsLevelsFollower.follow:
    /// clamp((max(bass, mid, treble) - 0.03) / 0.15, 0, 1).
    var heardNorm: Float {
        let m = max(bass, max(mid, treble))
        return min(max((m - 0.03) / 0.15, 0), 1)
    }
}

/// Spring follower decompiled from Needle.LyricsLevelsFollower.follow
/// (evidence/ghidra/levels-follow.c):
/// - inputs sanitised: bass/mid/treble clamped to [0, 1.4], kick to [0, 1],
///   heard-peak to [0, 1.6], non-finite -> 0
/// - integrated in 1/240 s substeps with per-band springs (semi-implicit Euler):
///     bass   k=174.0998  c=14.514157
///     mid    k=404.25894 c=28.952917
///     treble k=986.96027 c=53.407074
/// - heard peak decays with exp(-dt/0.035), smoothed output follows the peak
@MainActor
final class LevelsFollower: ObservableObject {
    static let shared = LevelsFollower()

    @Published var output = AudioLevels.zero

    private var xb: Float = 0, vb: Float = 0
    private var xm: Float = 0, vm: Float = 0
    private var xt: Float = 0, vt: Float = 0
    private var peak: Float = 0
    private var heardSm: Float = 0
    private var kickSm: Float = 0

    private func sanitize(_ v: Float, _ max: Float) -> Float {
        guard v.isFinite, v > 0 else { return 0 }
        return min(v, max)
    }

    func follow(_ target: AudioLevels, seconds dt: Double) {
        let tb = sanitize(target.bass, 1.4)
        let tm = sanitize(target.mid, 1.4)
        let tt = sanitize(target.treble, 1.4)
        let tk = sanitize(target.kick, 1.0)
        let th = sanitize(target.heard, 1.6)

        let steps = max(1, Int((dt / (1.0 / 240.0)).rounded(.down)))
        let h = Float(dt) / Float(steps)
        let decay = exp(-h / 0.035)

        for _ in 0..<steps {
            vb += h * ((tb - xb) * 174.0998 - 14.514157 * vb); xb += h * vb
            vm += h * ((tm - xm) * 404.25894 - 28.952917 * vm); xm += h * vm
            vt += h * ((tt - xt) * 986.96027 - 53.407074 * vt); xt += h * vt
            peak *= decay
            heardSm += (1 - decay) * (peak - heardSm)
        }
        peak = max(peak, th)
        // Kick: fast-follow target with short release (state += kick*2.4 in the
        // original's first stage for its beat-energy accumulator).
        kickSm = max(tk, kickSm * exp(-Float(dt) / 0.08))

        output = AudioLevels(bass: xb, mid: xm, treble: xt, kick: kickSm, heard: heardSm)
        objectWillChange.send()
    }

    /// Simulated band levels for the clone (the original taps system audio at
    /// 48 kHz via BeatListener; the clone has no audio tap, so levels are
    /// synthesised from playback position at a nominal 120 BPM).
    func simulatedLevels(playing: Bool, position: Double) -> AudioLevels {
        guard playing else { return .zero }
        let phase = position.truncatingRemainder(dividingBy: 0.5) / 0.5  // 120 BPM beat phase
        let kick = Float(exp(-phase * 6.0))
        let bass = 0.55 * kick + 0.22 * Float(0.5 + 0.5 * sin(position * 2.1))
        let mid = Float(0.38 + 0.18 * sin(position * 1.3 + 1.0))
        let treble = Float(0.22 + 0.14 * sin(position * 3.7))
        let loudest = max(bass, max(mid, treble))
        return AudioLevels(bass: bass, mid: mid, treble: treble, kick: kick, heard: loudest)
    }
}
