import SwiftUI
import AppKit
import Combine
import CoreLocation
import EventKit
import CoreAudio

// MARK: - Now playing (AppleScript for Spotify/Music + labelled demo fallback)

@MainActor
final class NowPlayingService: ObservableObject {
    @Published var track: Track?
    @Published var artwork: NSImage?
    @Published var artworkColor: Color = .gray
    @Published var lyrics: [LyricLine] = [] {
        didSet { words = WordClock.makeWords(lines: lyrics) }
    }
    @Published var words: [LyricWord] = []
    @Published var lyricsState: String = ""

    private var artworkTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var lastArtworkKey = ""
    private var listenSeconds: Double = 0
    private var listenLastTick: Date?
    private var listenTrackKey = ""
    private let demoLines: [LyricLine] = [
        LyricLine(time: 0, text: "This is a demo track — play something in Spotify or Music"),
        LyricLine(time: 6, text: "…and the island will show the real song, with real lyrics"),
        LyricLine(time: 12, text: "Synced lyrics, word by word, right here")
    ]

    private var lastLevelTick = Date()

    func start() {
        MediaRemoteService.shared.start()
        poll()
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // Drive the decompiled spring level follower at ~30 Hz with simulated
        // band levels (clone has no system-audio tap like the original's
        // 48 kHz BeatListener).
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickLevels() }
        }
    }

    private func tickLevels() {
        let now = Date()
        let dt = now.timeIntervalSince(lastLevelTick)
        lastLevelTick = now
        // Real tap lifecycle: run only while enabled and music plays
        // (mirrors BeatGlowController.update starting its listener).
        AudioTapService.shared.update(enabled: SettingsStore.shared.realAudio,
                                      playing: track?.isPlaying == true)
        if AudioTapService.shared.state == .running { return }  // tap drives the follower
        let levels = LevelsFollower.shared.simulatedLevels(
            playing: track?.isPlaying == true,
            position: track?.elapsed ?? 0)
        LevelsFollower.shared.follow(levels, seconds: min(max(dt, 0.001), 0.1))
    }

    private func poll() {
        // Precedence: MediaRemote (any app) -> AppleScript (Spotify/Music) -> demo.
        if MediaRemoteService.shared.available, MediaRemoteService.shared.isFresh,
           let mr = MediaRemoteService.shared.latest {
            apply(mr)
            return
        }
        let real = Self.readRealTrack()
        if let real {
            apply(real)
        } else if SettingsStore.shared.demoFallback {
            apply(Self.demoTrack())
        } else {
            track = nil
            lyrics = []
        }
    }

    /// Accumulate listened seconds for the diary; record on track change.
    private func diaryTick(_ t: Track) {
        let now = Date()
        if t.artworkKey != listenTrackKey {
            if let prev = track, listenSeconds >= 10 {
                DiaryStore.shared.record(title: prev.title, artist: prev.artist,
                                         source: prev.source, seconds: listenSeconds)
            }
            listenTrackKey = t.artworkKey
            listenSeconds = 0
        } else if t.isPlaying, let last = listenLastTick {
            listenSeconds += min(now.timeIntervalSince(last), 5)
            // Flush long listens periodically (not only on track change).
            if listenSeconds >= 60 {
                DiaryStore.shared.record(title: t.title, artist: t.artist,
                                         source: t.source, seconds: listenSeconds)
                listenSeconds = 0
            }
        }
        listenLastTick = now
    }

    private func apply(_ t: Track) {
        diaryTick(t)
        // Keep the original base date when the same track keeps playing so the
        // progress bar interpolates smoothly between polls.
        if var cur = track, cur.artworkKey == t.artworkKey, cur.source == t.source {
            cur.isPlaying = t.isPlaying
            cur.duration = t.duration
            if !t.isPlaying || abs(cur.elapsed - t.baseElapsed) > 2 {
                cur.baseElapsed = t.baseElapsed
                cur.baseDate = t.baseDate
            }
            cur.isShuffled = t.isShuffled
            track = cur
        } else {
            track = t
        }
        let key = t.artworkKey
        if key != lastArtworkKey {
            lastArtworkKey = key
            artwork = nil
            lyrics = (t.source == "Demo") ? demoLines : []
            lyricsState = t.source == "Demo" ? "Demo lyrics" : "Finding lyrics…"
            // Exact artwork sources first (in order): Music raw data,
            // MediaRemote data for THIS track key, Spotify artwork URL.
            // Only then fall back to scored iTunes search.
            if let data = t.artworkData, let img = NSImage(data: data) {
                artwork = img
                artworkColor = averageColor(of: img)
            } else if t.mrBundleID != nil,
                      MediaRemoteService.shared.artworkForKey == t.artworkKey,
                      let data = MediaRemoteService.shared.artworkData,
                      let img = NSImage(data: data) {
                artwork = img
                artworkColor = averageColor(of: img)
            } else if let urlString = t.artworkURL, let artURL = URL(string: urlString) {
                fetchArtwork(from: artURL, forKey: key)
            } else {
                fetchArtwork(for: t)
            }
            if t.source != "Demo" { fetchLyrics(for: t) }
        }
        objectWillChange.send()
    }

    // MARK: controls

    func togglePlayPause() {
        guard let t = track else { return }
        if t.mrBundleID != nil {
            MediaRemoteService.shared.sendTogglePlayPause()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll() }
            return
        }
        if t.source == "Demo" {
            applyDemoPlaying(!t.isPlaying)
            return
        }
        Self.runScript("tell application \"\(t.source)\" to playpause")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll() }
    }

    func next() {
        guard let t = track else { return }
        if t.mrBundleID != nil {
            MediaRemoteService.shared.sendNext()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll() }
            return
        }
        if t.source == "Demo" { applyDemoPlaying(true); return }
        Self.runScript("tell application \"\(t.source)\" to next track")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll() }
    }

    func previous() {
        guard let t = track else { return }
        if t.mrBundleID != nil {
            MediaRemoteService.shared.sendPrevious()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll() }
            return
        }
        if t.source == "Demo" { applyDemoPlaying(true); return }
        Self.runScript("tell application \"\(t.source)\" to previous track")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll() }
    }

    func toggleShuffle() {
        guard let t = track else { return }
        if t.mrBundleID != nil {
            MediaRemoteService.shared.setShuffle(!t.isShuffled)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll() }
            return
        }
        guard t.source == "Spotify" else { return }
        let target = t.isShuffled ? "false" : "true"
        Self.runScript("tell application \"Spotify\" to set shuffling to \(target)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.poll() }
    }

    private func applyDemoPlaying(_ playing: Bool) {
        Self.demoPlaying = playing
        if !playing, let cur = track { Self.demoBase = Date().addingTimeInterval(-cur.baseElapsed) }
        track = Self.demoTrack()
        objectWillChange.send()
    }

    // MARK: demo track

    private static var demoBase = Date().addingTimeInterval(-42)
    private static var demoPlaying = true

    private static func demoTrack() -> Track {
        let elapsed = demoPlaying ? Date().timeIntervalSince(demoBase) : 42
        let dur = 214.0
        let pos = elapsed.truncatingRemainder(dividingBy: dur)
        return Track(title: "Midnight City (Demo)", artist: "Neon Coast", album: "Replica Sessions",
                     source: "Demo", isPlaying: demoPlaying, duration: dur,
                     baseElapsed: pos, baseDate: Date())
    }

    // MARK: AppleScript reading (only when the app is already running)

    nonisolated private static func isRunning(_ bundleID: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }

    nonisolated private static func runScript(_ source: String) -> [String]? {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let desc = script.executeAndReturnError(&error)
        guard error == nil else { return nil }
        guard desc.numberOfItems > 1 else { return desc.stringValue.map { [$0] } }
        var out: [String] = []
        for i in 1...desc.numberOfItems {
            out.append(desc.atIndex(i)?.stringValue ?? "")
        }
        return out
    }

    nonisolated(unsafe) private static var cachedMusicArtworkKey = ""
    nonisolated(unsafe) private static var cachedMusicArtwork: Data?

    /// Exact artwork bytes from Music.app (`raw data of artwork 1`).
    /// Returns nil on any hiccup (caller then uses scored iTunes search).
    nonisolated private static func musicArtworkData() -> Data? {
        guard let script = NSAppleScript(source: """
            tell application "Music"
              if player state is stopped then return missing value
              return raw data of artwork 1 of current track
            end tell
            """) else { return nil }
        var error: NSDictionary?
        let desc = script.executeAndReturnError(&error)
        guard error == nil else { return nil }
        let data = desc.data
        // Raw artwork data may be JPEG/PNG/TIFF; all decode via NSImage.
        return data.isEmpty ? nil : data
    }

    nonisolated private static func readRealTrack() -> Track? {
        // Spotify first (cleaner state readings), then Music.
        if isRunning("com.spotify.client"),
           let v = runScript("""
           tell application "Spotify"
             if player state is stopped then return ""
             set t to current track
             return {name of t, artist of t, album of t, player position, (duration of t) / 1000, (player state as string), (shuffling as string), artwork url of t}
           end tell
           """), v.count >= 7, !v[0].isEmpty {
            return Track(title: v[0], artist: v[1], album: v[2], source: "Spotify",
                         isPlaying: v[5] == "playing",
                         duration: Double(v[4]) ?? 0,
                         baseElapsed: Double(v[3]) ?? 0, baseDate: Date(),
                         isShuffled: v[6] == "true",
                         artworkURL: v.count >= 8 && !v[7].isEmpty ? v[7] : nil)
        }
        if isRunning("com.apple.Music"),
           let v = runScript("""
           tell application "Music"
             if player state is stopped then return ""
             set t to current track
             return {name of t, artist of t, album of t, player position, duration of t, (player state as string)}
           end tell
           """), v.count >= 6, !v[0].isEmpty {
            let key = "\(v[0])|\(v[1])|\(v[2])"
            if key != cachedMusicArtworkKey {
                cachedMusicArtworkKey = key
                cachedMusicArtwork = musicArtworkData()
            }
            return Track(title: v[0], artist: v[1], album: v[2], source: "Music",
                         isPlaying: v[5] == "playing",
                         duration: Double(v[4]) ?? 0,
                         baseElapsed: Double(v[3]) ?? 0, baseDate: Date(),
                         artworkData: cachedMusicArtwork)
        }
        return nil
    }

    // MARK: artwork (iTunes Search) + lyrics (LRCLIB)

    private func fetchArtwork(from artURL: URL, forKey key: String) {
        artworkTask?.cancel()
        artworkTask = Task { [weak self] in
            guard let imgData = try? await URLSession.shared.data(from: artURL).0,
                  let img = NSImage(data: imgData) else { return }
            await MainActor.run { [weak self] in
                guard let self, self.lastArtworkKey == key else { return }
                self.artwork = img
                self.artworkColor = averageColor(of: img)
            }
        }
    }

    /// Scored iTunes lookup: the first loose text match is often the wrong
    /// song (especially non-English catalogues), so rank candidates by
    /// title/artist/album agreement and reject weak matches entirely —
    /// a placeholder is better than another song's cover.
    private func fetchArtwork(for t: Track) {
        artworkTask?.cancel()
        guard t.source != "Demo" else { return }
        artworkTask = Task { [weak self] in
            let term = "\(t.artist) \(t.title)"
            guard let url = URL(string: "https://itunes.apple.com/search?term=\(term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")&entity=song&limit=25"),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else { return }
            guard let best = Self.bestArtworkMatch(results: results, track: t),
                  let artURL = URL(string: best.replacingOccurrences(of: "100x100bb.jpg", with: "600x600bb.jpg")),
                  let imgData = try? await URLSession.shared.data(from: artURL).0,
                  let img = NSImage(data: imgData) else { return }
            await MainActor.run { [weak self] in
                guard let self, self.lastArtworkKey == t.artworkKey else { return }
                self.artwork = img
                self.artworkColor = averageColor(of: img)
            }
        }
    }

    nonisolated private static func normalized(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        return folded.components(separatedBy: allowed.inverted)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    nonisolated private static func bestArtworkMatch(results: [[String: Any]], track: Track) -> String? {
        // Music titles often carry a '(From "...")' suffix that iTunes lacks.
        let bareTitle = track.title.components(separatedBy: " (").first ?? track.title
        let wantTitle = normalized(bareTitle)
        let wantTitleFull = normalized(track.title)
        let wantArtist = normalized(track.artist)
        let wantAlbum = normalized(track.album)
        var best: (score: Int, url: String)?
        for r in results {
            guard let art = r["artworkUrl100"] as? String else { continue }
            let name = normalized(r["trackName"] as? String ?? "")
            let artist = normalized(r["artistName"] as? String ?? "")
            let album = normalized(r["collectionName"] as? String ?? "")
            var score = 0
            if name == wantTitle || name == wantTitleFull { score += 50 }
            else if !name.isEmpty, (wantTitle.contains(name) || name.contains(wantTitle)) { score += 25 }
            if !wantArtist.isEmpty, !artist.isEmpty {
                if artist == wantArtist { score += 40 }
                else {
                    // Any significant artist token overlap (handles
                    // "A, B & C" vs "A" credit differences).
                    let wantTokens = Set(wantArtist.split(separator: " ").filter { $0.count > 2 })
                    let gotTokens = Set(artist.split(separator: " ").filter { $0.count > 2 })
                    if !wantTokens.intersection(gotTokens).isEmpty { score += 20 }
                }
            }
            if !wantAlbum.isEmpty, !album.isEmpty {
                if album == wantAlbum { score += 30 }
                else if albumContains(album, wantAlbum) { score += 15 }
            }
            if best == nil || score > best!.score { best = (score, art) }
        }
        // Require agreement: exact title, or title+artist/album corroboration.
        guard let best, best.score >= 50 else { return nil }
        return best.url
    }

    nonisolated private static func albumContains(_ a: String, _ b: String) -> Bool {
        a.contains(b) || b.contains(a)
    }

    private func fetchLyrics(for t: Track) {
        lyricsTask?.cancel()
        lyricsTask = Task { [weak self] in
            var comps = URLComponents(string: "https://lrclib.net/api/get")
            comps?.queryItems = [
                URLQueryItem(name: "track_name", value: t.title),
                URLQueryItem(name: "artist_name", value: t.artist),
                URLQueryItem(name: "duration", value: "\(Int(t.duration))")
            ]
            guard let url = comps?.url else { return }
            var req = URLRequest(url: url)
            req.setValue("NeedleReplica/1.0 (local clone; +https://lrclib.net)", forHTTPHeaderField: "X-User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let synced = json["syncedLyrics"] as? String, !synced.isEmpty else {
                await MainActor.run { [weak self] in
                    guard let self, self.lastArtworkKey == t.artworkKey else { return }
                    self.lyricsState = "No synced lyrics found"
                }
                return
            }
            let lines = Self.parseLRC(synced)
            await MainActor.run { [weak self] in
                guard let self, self.lastArtworkKey == t.artworkKey else { return }
                self.lyrics = lines
                self.lyricsState = lines.isEmpty ? "No synced lyrics found" : ""
            }
        }
    }

    nonisolated static func parseLRC(_ lrc: String) -> [LyricLine] {
        var out: [LyricLine] = []
        let regex = try! NSRegularExpression(pattern: "\\[(\\d+):(\\d+(?:\\.\\d+)?)\\](.*)")
        for line in lrc.components(separatedBy: .newlines) {
            let range = NSRange(line.startIndex..., in: line)
            guard let m = regex.firstMatch(in: line, range: range),
                  let minS = Range(m.range(at: 1), in: line),
                  let secS = Range(m.range(at: 2), in: line),
                  let txtR = Range(m.range(at: 3), in: line),
                  let mins = Double(line[minS]), let secs = Double(line[secS]) else { continue }
            out.append(LyricLine(time: mins * 60 + secs, text: String(line[txtR]).trimmingCharacters(in: .whitespaces)))
        }
        return out.sorted { $0.time < $1.time }
    }
}

// MARK: - Weather (MET Norway) + location

/// MET Norway symbol -> SF Symbol, decompiled from
/// Needle.WeatherSymbol.of + IslandForecast.sky (evidence/ghidra/weather-symbol.c):
/// night detected by _night/_polartwilight suffix; checks in order
/// thunder > sleet > snow > showers > heavyrain > rain > clearsky(fair/partlycloudy/fog/default).
/// sky() then replaces "sun.min.fill" with "sun.max.fill".
enum WeatherSymbol {
    static func of(symbol: String) -> String {
        let night = symbol.hasSuffix("_night") || symbol.hasSuffix("_polartwilight")
        let base = symbol.components(separatedBy: "_").first ?? symbol
        let icon: String
        if base.contains("thunder") {
            icon = "cloud.bolt.rain.fill"
        } else if base.contains("sleet") {
            icon = "cloud.sleet.fill"
        } else if base.contains("snow") {
            icon = "cloud.snow.fill"
        } else if base.contains("heavyrain") {
            icon = night ? "cloud.moon.rain.fill" : "cloud.heavyrain.fill"
        } else if base.contains("rain") || base.contains("showers") {
            icon = night ? "cloud.moon.rain.fill" : "cloud.rain.fill"
        } else if base.contains("drizzle") {
            icon = night ? "cloud.moon.rain.fill" : "cloud.drizzle.fill"
        } else if base == "clearsky" {
            if symbol.contains("fair") {
                icon = night ? "moon.fill" : "sun.min.fill"   // sky() converts to sun.max.fill
            } else if symbol.contains("partlycloudy") {
                icon = night ? "cloud.moon.fill" : "cloud.sun.fill"
            } else if symbol.contains("fog") {
                icon = "cloud.fog.fill"
            } else {
                icon = night ? "moon.stars.fill" : "sun.max.fill"
            }
        } else if base == "fog" || symbol.contains("fog") {
            icon = "cloud.fog.fill"
        } else if base == "fair" {
            icon = night ? "moon.fill" : "sun.min.fill"
        } else if base == "partlycloudy" {
            icon = night ? "cloud.moon.fill" : "cloud.sun.fill"
        } else {
            icon = night ? "cloud.moon.fill" : "cloud.fill"
        }
        return icon == "sun.min.fill" ? "sun.max.fill" : icon
    }
}

struct ForecastDay: Equatable {
    var date: Date
    var minTemp: Double
    var maxTemp: Double
    var symbol: String   // SF Symbol name (already mapped)
    var rawSymbol: String
}

@MainActor
final class WeatherService: ObservableObject {
    @Published var hours: [WeatherHour] = []
    @Published var days: [ForecastDay] = []
    @Published var placeName = "Getting location…"
    private let loc = CLLocationManager()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        loc.delegate = LocationDelegate { [weak self] coord in
            Task { @MainActor in await self?.fetch(lat: coord.latitude, lon: coord.longitude) }
        }
        loc.requestWhenInUseAuthorization()
        loc.startUpdatingLocation()
        // Fallback so the page is never empty (Cupertino) if permission is denied.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.hours.isEmpty, self.placeName == "Getting location…" else { return }
            self.placeName = "Near Cupertino (demo location)"
            Task { await self.fetch(lat: 37.323, lon: -122.032) }
        }
    }

    var current: WeatherHour? { hours.first }

    private func fetch(lat: Double, lon: Double) async {
        guard let url = URL(string: "https://api.met.no/weatherapi/locationforecast/2.0/compact?lat=\(lat)&lon=\(lon)") else { return }
        var req = URLRequest(url: url)
        req.setValue("NeedleReplica/1.0 (local clone)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let props = json["properties"] as? [String: Any],
              let series = props["timeseries"] as? [[String: Any]] else { return }
        var out: [WeatherHour] = []
        let fmt = ISO8601DateFormatter()
        var all: [(time: Date, temp: Double, symbol: String)] = []
        for item in series.prefix(240) {
            guard let timeStr = item["time"] as? String, let time = fmt.date(from: timeStr),
                  let dataObj = item["data"] as? [String: Any],
                  let instant = dataObj["instant"] as? [String: Any],
                  let details = instant["details"] as? [String: Any],
                  let temp = details["air_temperature"] as? Double else { continue }
            let symbol = ((dataObj["next_1_hours"] as? [String: Any])?["summary"] as? [String: Any])?["symbol_code"] as? String ?? "clearsky_day"
            out.append(WeatherHour(time: time, temperature: temp, symbol: symbol))
            all.append((time, temp, symbol))
        }
        if !out.isEmpty {
            if placeName.hasPrefix("Getting") { placeName = "Current location" }
            hours = Array(out.prefix(24))
            // Aggregate 10 days (min/max + midday symbol).
            let cal = Calendar.current
            var byDay: [Date: [(Double, String)]] = [:]
            for e in all { byDay[cal.startOfDay(for: e.time), default: []].append((e.temp, e.symbol)) }
            days = byDay.keys.sorted().prefix(10).map { day in
                let es = byDay[day]!
                let midday = es[min(es.count / 2, es.count - 1)].1
                return ForecastDay(date: day,
                                   minTemp: es.map(\.0).min() ?? 0,
                                   maxTemp: es.map(\.0).max() ?? 0,
                                   symbol: WeatherSymbol.of(symbol: midday),
                                   rawSymbol: midday)
            }
        }
    }
}

final class LocationDelegate: NSObject, CLLocationManagerDelegate {
    let onLocation: (CLLocationCoordinate2D) -> Void
    private var fired = false
    init(onLocation: @escaping (CLLocationCoordinate2D) -> Void) { self.onLocation = onLocation }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !fired, let c = locations.last?.coordinate else { return }
        fired = true
        manager.stopUpdatingLocation()
        onLocation(c)
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways:
            manager.startUpdatingLocation()
        default:
            break
        }
    }
}

// MARK: - Calendar (EventKit)

@MainActor
final class CalendarService: ObservableObject {
    @Published var events: [CalendarEntry] = []
    @Published var authorized = false
    private let store = EKEventStore()

    func refresh() {
        let status = EKEventStore.authorizationStatus(for: .event)
        if status != .notDetermined {
            authorized = (status == .fullAccess)
            if authorized { load() }
            return
        }
        store.requestFullAccessToEvents { [weak self] granted, _ in
            Task { @MainActor in
                self?.authorized = granted
                if granted { self?.load() }
            }
        }
    }

    func requestAccess() { refresh() }

    private func load() {
        let cal = Calendar.current
        let start = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        events = store.events(matching: pred)
            .sorted { $0.startDate < $1.startDate }
            .map { CalendarEntry(title: $0.title ?? "(No title)", start: $0.startDate, end: $0.endDate, location: $0.location) }
    }
}

// MARK: - System volume (CoreAudio default output)

final class VolumeService: ObservableObject {
    static let shared = VolumeService()
    @Published var volume: Float = 0.5 {
        didSet {
            if !applying {
                Self.set(volume)
                HudService.showFromAnywhere(kind: .volume, fraction: volume)
            }
        }
    }
    private var applying = false

    init() { volume = Self.get() ?? 0.5 }

    func refresh() {
        applying = true
        volume = Self.get() ?? volume
        applying = false
    }

    /// External change (media keys): re-read hardware value and show HUD.
    func refreshExternal() {
        refresh()
        HudService.showFromAnywhere(kind: .volume, fraction: volume)
    }

    private static func deviceID() -> AudioDeviceID? {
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

    private static func get() -> Float? {
        guard let dev = deviceID() else { return nil }
        var v: Float = 0
        var size = UInt32(MemoryLayout<Float>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput, mElement: 0)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return v
    }

    private static func set(_ value: Float) {
        guard let dev = deviceID() else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput, mElement: 0)
        var v = value
        AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float>.size), &v)
    }
}
