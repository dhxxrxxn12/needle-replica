import SwiftUI
import Combine

// MARK: - Settings

enum IslandMode: String, CaseIterable {
    case automatic = "Automatic (notch if present)"
    case notch = "Fit the notch"
    case floating = "Floating pill"
}

enum DesktopStyle: String, CaseIterable {
    case off = "Off"
    case turntable = "Turntable"
    case sleeve = "Sleeve"
    case aura = "Aura"
    case words = "Words"
    case voxel = "Voxel"
    case painting = "Winter Painting"

    /// Live scenes run full-screen at desktop level.
    var isLive: Bool {
        switch self { case .voxel, .painting: return true; default: return false }
    }
}

enum LyricsStyleSetting: String, CaseIterable {
    case classic = "Classic (word by word)"
    case lens = "Lens (focus word)"
    case terminal = "Terminal (typed lines)"
    case blurred = "Blurred cover"
    case stars = "Stars"
    case wave = "Wave"
    case bigWords = "Big words"
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    @Published var islandMode: IslandMode {
        didSet { UserDefaults.standard.set(islandMode.rawValue, forKey: Keys.mode) }
    }
    @Published var expandOnHover: Bool {
        didSet { UserDefaults.standard.set(expandOnHover, forKey: Keys.hover) }
    }
    @Published var collapseWhenPaused: Bool {
        didSet { UserDefaults.standard.set(collapseWhenPaused, forKey: Keys.collapsePaused) }
    }
    @Published var demoFallback: Bool {
        didSet { UserDefaults.standard.set(demoFallback, forKey: Keys.demo) }
    }
    @Published var desktopStyle: DesktopStyle {
        didSet {
            UserDefaults.standard.set(desktopStyle.rawValue, forKey: Keys.desktop)
            NotificationCenter.default.post(name: .desktopStyleChanged, object: nil)
        }
    }
    @Published var beatGlow: Bool {
        didSet {
            UserDefaults.standard.set(beatGlow, forKey: Keys.glow)
            NotificationCenter.default.post(name: .beatGlowChanged, object: nil)
        }
    }
    @Published var showLyrics: Bool {
        didSet { UserDefaults.standard.set(showLyrics, forKey: Keys.lyrics) }
    }
    @Published var showWeather: Bool {
        didSet { UserDefaults.standard.set(showWeather, forKey: Keys.weather) }
    }
    @Published var showCalendar: Bool {
        didSet { UserDefaults.standard.set(showCalendar, forKey: Keys.calendar) }
    }
    @Published var realAudio: Bool {
        didSet { UserDefaults.standard.set(realAudio, forKey: Keys.realAudio) }
    }
    @Published var lyricsStyle: LyricsStyleSetting {
        didSet { UserDefaults.standard.set(lyricsStyle.rawValue, forKey: Keys.lyricsStyle) }
    }
    @Published var keySoundsEnabled: Bool {
        didSet { UserDefaults.standard.set(keySoundsEnabled, forKey: Keys.keySounds) }
    }
    @Published var keySoundProfile: String {
        didSet { UserDefaults.standard.set(keySoundProfile, forKey: Keys.keyProfile) }
    }
    /// "automatic" (notch screen, else main) or a screen index as string.
    @Published var screenChoice: String {
        didSet {
            UserDefaults.standard.set(screenChoice, forKey: Keys.screenChoice)
            NotificationCenter.default.post(name: .screenChoiceChanged, object: nil)
        }
    }
    @Published var liquidGlass: Bool {
        didSet { UserDefaults.standard.set(liquidGlass, forKey: Keys.liquidGlass) }
    }
    @Published var screenKeeper: Bool {
        didSet { UserDefaults.standard.set(screenKeeper, forKey: Keys.screenKeeper) }
    }
    @Published var hotkeyEnabled: Bool {
        didSet { UserDefaults.standard.set(hotkeyEnabled, forKey: Keys.hotkey) }
    }
    /// Winter Painting variant index (0..<25).
    @Published var paintingVariant: Int {
        didSet { UserDefaults.standard.set(paintingVariant, forKey: Keys.paintingVariant) }
    }

    private enum Keys {
        static let mode = "islandMode", hover = "expandOnHover", collapsePaused = "collapseWhenPaused"
        static let demo = "demoFallback", desktop = "desktopStyle", glow = "beatGlow"
        static let lyrics = "showLyrics", weather = "showWeather", calendar = "showCalendar"
        static let realAudio = "realAudioLevels"
        static let lyricsStyle = "lyricsStyle"
        static let keySounds = "keySoundsEnabled"
        static let keyProfile = "keySoundProfile"
        static let screenChoice = "islandScreenChoice"
        static let paintingVariant = "paintingVariant"
        static let screenKeeper = "screenKeeper"
        static let hotkey = "hotkeyEnabled"
        static let liquidGlass = "liquidGlass"
    }

    private init() {
        let d = UserDefaults.standard
        islandMode = IslandMode(rawValue: d.string(forKey: Keys.mode) ?? "") ?? .automatic
        expandOnHover = d.object(forKey: Keys.hover) as? Bool ?? true
        collapseWhenPaused = d.object(forKey: Keys.collapsePaused) as? Bool ?? true
        demoFallback = d.object(forKey: Keys.demo) as? Bool ?? true
        desktopStyle = DesktopStyle(rawValue: d.string(forKey: Keys.desktop) ?? "") ?? .off
        beatGlow = d.object(forKey: Keys.glow) as? Bool ?? false
        showLyrics = d.object(forKey: Keys.lyrics) as? Bool ?? true
        showWeather = d.object(forKey: Keys.weather) as? Bool ?? true
        showCalendar = d.object(forKey: Keys.calendar) as? Bool ?? true
        realAudio = d.object(forKey: Keys.realAudio) as? Bool ?? false
        lyricsStyle = LyricsStyleSetting(rawValue: d.string(forKey: Keys.lyricsStyle) ?? "") ?? .classic
        keySoundsEnabled = d.object(forKey: Keys.keySounds) as? Bool ?? false
        keySoundProfile = d.string(forKey: Keys.keyProfile) ?? KeySoundProfile.office.rawValue
        screenChoice = d.string(forKey: Keys.screenChoice) ?? "automatic"
        paintingVariant = d.integer(forKey: Keys.paintingVariant)
        liquidGlass = d.object(forKey: Keys.liquidGlass) as? Bool ?? true
        screenKeeper = d.object(forKey: Keys.screenKeeper) as? Bool ?? false
        hotkeyEnabled = d.object(forKey: Keys.hotkey) as? Bool ?? true
    }
}

extension Notification.Name {
    static let desktopStyleChanged = Notification.Name("needleReplica.desktopStyleChanged")
    static let beatGlowChanged = Notification.Name("needleReplica.beatGlowChanged")
    static let screenChoiceChanged = Notification.Name("needleReplica.screenChoiceChanged")
}

/// The screen the island/desktop scenes should live on.
@MainActor
func preferredScreen() -> NSScreen {
    let screens = NSScreen.screens
    let choice = SettingsStore.shared.screenChoice
    if choice != "automatic", let idx = Int(choice), screens.indices.contains(idx) {
        return screens[idx]
    }
    return screens.first { $0.auxiliaryTopLeftArea != nil || $0.auxiliaryTopRightArea != nil }
        ?? NSScreen.main ?? screens.first!
}

// MARK: - Now playing model

struct Track: Equatable {
    var title: String
    var artist: String
    var album: String
    var source: String            // "Spotify" | "Music" | "Demo"
    var isPlaying: Bool
    var duration: Double          // seconds, 0 = unknown
    var baseElapsed: Double       // seconds at baseDate
    var baseDate: Date
    var isShuffled: Bool = false
    /// Non-nil when this track came from MediaRemote (any app); value is the
    /// owning app's bundle identifier (parent app for web processes).
    var mrBundleID: String? = nil
    /// Exact artwork URL (Spotify AppleScript) when available.
    var artworkURL: String? = nil
    /// Exact artwork image data (Music AppleScript raw data) when available.
    var artworkData: Data? = nil
    var artworkKey: String { "\(title)|\(artist)|\(album)" }

    var elapsed: Double {
        let extra = isPlaying ? Date().timeIntervalSince(baseDate) : 0
        let v = baseElapsed + extra
        return duration > 0 ? min(max(v, 0), duration) : max(v, 0)
    }
}

struct LyricLine: Equatable {
    var time: Double
    var text: String
}

/// Per-word timing, mirroring Needle.LyricWord(id:line:text:start:end:).
struct LyricWord: Equatable {
    var id: Int
    var line: Int
    var text: String
    var start: Double
    var end: Double
}

enum WordClock {
    /// Index of the last word whose start <= position (binary search in the
    /// decompiled WordClock.init), or -1 before the first word.
    static func currentIndex(words: [LyricWord], position: Double) -> Int {
        var lo = 0, hi = words.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if words[mid].start <= position { lo = mid + 1 } else { hi = mid }
        }
        return lo - 1
    }

    /// Visibility ramp decompiled from WordClock.shown(_:):
    /// - future word: fades in from 0.45s before its start over 0.3s
    ///   (short words with duration <= 1.8s are shown at full opacity)
    /// - current word: holds until 0.7s after its end, then fades over 0.35s
    ///   (unless the next word starts within 1.8s of this word's end)
    /// - previous word: same fade-out; older words stay at 1.0 (line-level
    ///   dimming is applied by the view)
    static func shown(_ i: Int, words: [LyricWord], position: Double) -> Double {
        guard words.indices.contains(i) else { return 0 }
        let w = words[i]
        let idx = currentIndex(words: words, position: position)
        if i == idx {
            if i + 1 < words.count, words[i + 1].start - w.end <= 1.8 { return 1 }
            let p = ((position - w.end) - 0.7) / 0.35
            return 1 - min(max(p, 0), 1)
        } else if i > idx {
            if w.end - w.start <= 1.8 { return 1 }
            return min(max(((position - w.start) + 0.45) / 0.3, 0), 1)
        } else {
            if i == idx - 1, w.end - w.start > 1.8 {
                let p = ((position - w.end) - 0.7) / 0.35
                return 1 - min(max(p, 0), 1)
            }
            return 1
        }
    }

    /// Build words from lines: enhanced-LRC <mm:ss.xx> tags are honoured when
    /// present; otherwise each line's span is distributed across its words in
    /// proportion to word length (the interpolation the original performs
    /// when building LyricWords from LyricLines).
    static func makeWords(lines: [LyricLine]) -> [LyricWord] {
        var out: [LyricWord] = []
        var id = 0
        for (li, line) in lines.enumerated() {
            let lineEnd = li + 1 < lines.count ? lines[li + 1].time : line.time + 4
            let tagged = parseWordTags(line.text)
            if tagged.count >= 2 {
                for (j, seg) in tagged.enumerated() {
                    let end = j + 1 < tagged.count ? tagged[j + 1].time : lineEnd
                    out.append(LyricWord(id: id, line: li, text: seg.text, start: seg.time, end: end))
                    id += 1
                }
                continue
            }
            let ws = line.text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard !ws.isEmpty else { continue }
            let weights = ws.map { Double($0.count + 1) }
            let total = weights.reduce(0, +)
            var t = line.time
            for (wi, w) in ws.enumerated() {
                let dur = (lineEnd - line.time) * weights[wi] / total
                out.append(LyricWord(id: id, line: li, text: w, start: t, end: t + dur))
                id += 1
                t += dur
            }
        }
        return out
    }

    private static func parseWordTags(_ text: String) -> [(time: Double, text: String)] {
        // <mm:ss.xx>word segments (enhanced LRC, as served by LRCLIB sometimes).
        guard text.contains("<") else { return [] }
        var out: [(Double, String)] = []
        var rest = Substring(text)
        while let lt = rest.firstIndex(of: "<"), let gt = rest[lt...].firstIndex(of: ">") {
            let inside = rest[rest.index(after: lt)..<gt]
            let parts = inside.split(separator: ":")
            guard parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) else { break }
            let after = rest.index(after: gt)
            let nextLt = rest[after...].firstIndex(of: "<") ?? rest.endIndex
            let word = String(rest[after..<nextLt]).trimmingCharacters(in: .whitespaces)
            if !word.isEmpty { out.append((m * 60 + s, word)) }
            rest = rest[nextLt...]
            if rest.isEmpty { break }
        }
        return out
    }
}

struct WeatherHour: Equatable {
    var time: Date
    var temperature: Double
    var symbol: String
}

struct CalendarEntry: Equatable {
    var title: String
    var start: Date
    var end: Date
    var location: String?
}

func formatClock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

func averageColor(of image: NSImage, size: Int = 24) -> Color {
    guard let data = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: data),
          rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return .gray }
    var r = 0.0, g = 0.0, b = 0.0, n = 0.0
    let stepX = max(1, rep.pixelsWide / size), stepY = max(1, rep.pixelsHigh / size)
    for y in stride(from: 0, to: rep.pixelsHigh, by: stepY) {
        for x in stride(from: 0, to: rep.pixelsWide, by: stepX) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            r += c.redComponent; g += c.greenComponent; b += c.blueComponent; n += 1
        }
    }
    guard n > 0 else { return .gray }
    return Color(red: r / n, green: g / n, blue: b / n)
}
