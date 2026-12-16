import Foundation
import AppKit
import Combine

/// Any-app Now Playing via the vendored MediaRemoteAdapter (BSD-3,
/// github.com/ungive/mediaremote-adapter): drives the private MediaRemote
/// framework inside the entitled system perl binary, exactly like the
/// original app does. Falls back silently when unavailable — Spotify/Music
/// AppleScript remains as the secondary source in NowPlayingService.
@MainActor
final class MediaRemoteService: ObservableObject {
    static let shared = MediaRemoteService()

    @Published var available = false
    @Published var latest: Track?
    @Published var artworkData: Data?
    /// artworkKey that artworkData belongs to (guards against stale art).
    private(set) var artworkForKey = ""
    private(set) var fetchedAt: Date = .distantPast
    private var timer: Timer?
    private var streamProcess: Process?
    private var streamBuffer = Data()
    private var restartAttempts = 0
    private var restartWork: DispatchWorkItem?

    var isFresh: Bool { Date().timeIntervalSince(fetchedAt) < 5 }

    private var scriptPath: String? {
        Bundle.main.path(forResource: "mediaremote-adapter", ofType: "pl")
    }
    private var frameworkPath: String? {
        guard let res = Bundle.main.resourcePath else { return nil }
        let p = res + "/MediaRemoteAdapter.framework"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }
    private var testClientPath: String? {
        Bundle.main.path(forResource: "MediaRemoteAdapterTestClient", ofType: nil)
    }

    func start() {
        guard timer == nil, streamProcess == nil else { return }
        let testClient = testClientPath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let ok = Self.runAdapter(args: ["test"], includeTestClient: testClient) == 0
            Task { @MainActor [weak self] in
                self?.available = ok
                if ok { self?.startStream() }
            }
        }
    }

    /// Persistent `stream --no-diff` process (one perl process for the whole
    /// session instead of spawning one every 2 s for `get`).
    private func startStream() {
        guard let scriptPath, let frameworkPath else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = Self.adapterArgs(script: scriptPath, framework: frameworkPath,
                                       testClient: testClientPath,
                                       command: ["stream", "--no-diff", "--debounce=100"])
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let data = fh.availableData
            if data.isEmpty {
                fh.readabilityHandler = nil
                Task { @MainActor [weak self] in self?.streamEnded() }
                return
            }
            Task { @MainActor [weak self] in self?.ingestStreamData(data) }
        }
        do {
            try p.run()
            streamProcess = p
            restartAttempts = 0
        } catch {
            startPollFallback()
        }
    }

    private func streamEnded() {
        streamProcess = nil
        guard available else { return }
        restartAttempts += 1
        if restartAttempts <= 3 {
            let work = DispatchWorkItem { [weak self] in self?.startStream() }
            restartWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
        } else {
            startPollFallback()
        }
    }

    private func startPollFallback() {
        guard timer == nil else { return }
        available = true
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    private func ingestStreamData(_ chunk: Data) {
        streamBuffer.append(chunk)
        while let nl = streamBuffer.firstIndex(of: 0x0A) {
            let line = streamBuffer.subdata(in: 0..<nl)
            streamBuffer.removeSubrange(0...nl)
            if let text = String(data: line, encoding: .utf8) {
                ingest(jsonLine: text)
            }
        }
    }

    private func poll() {
        guard available, let scriptPath, let frameworkPath else { return }
        let testClient = testClientPath
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let out = Self.runAdapterCapture(args: ["get", "--now"], includeTestClient: testClient) ?? ""
            Task { @MainActor [weak self] in self?.ingest(jsonLine: out) }
        }
    }

    private func ingest(jsonLine: String) {
        let trimmed = jsonLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "null",
              let data = trimmed.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            latest = nil
            fetchedAt = Date()
            return
        }
        // Stream envelopes wrap metadata in "payload" (null = nothing playing).
        let dict: [String: Any]
        if let payload = raw["payload"] {
            if payload is NSNull {
                latest = nil
                fetchedAt = Date()
                return
            }
            guard let p = payload as? [String: Any] else { latest = nil; fetchedAt = Date(); return }
            dict = p
        } else {
            dict = raw
        }
        let title = dict["title"] as? String ?? ""
        guard !title.isEmpty else { latest = nil; fetchedAt = Date(); return }
        let artist = dict["artist"] as? String ?? "Unknown artist"
        let album = dict["album"] as? String ?? ""
        let bundle = dict["parentApplicationBundleIdentifier"] as? String
            ?? dict["bundleIdentifier"] as? String ?? "unknown"
        let appName = Self.appName(forBundleID: bundle)
        let playing: Bool
        if let p = dict["playing"] as? Bool { playing = p }
        else { playing = ((dict["playbackRate"] as? Double) ?? 0) > 0 }
        let duration = dict["duration"] as? Double ?? 0
        var elapsed = dict["elapsedTimeNow"] as? Double ?? dict["elapsedTime"] as? Double ?? 0
        if dict["elapsedTimeNow"] == nil, playing,
           let ts = dict["timestamp"] as? String,
           let when = ISO8601DateFormatter().date(from: ts) {
            elapsed += max(0, Date().timeIntervalSince(when))
        }
        let shuffleMode = dict["shuffleMode"] as? Int ?? 0
        let track = Track(title: title, artist: artist, album: album, source: appName,
                          isPlaying: playing, duration: duration,
                          baseElapsed: elapsed, baseDate: Date(),
                          isShuffled: shuffleMode != 0, mrBundleID: bundle)
        latest = track
        fetchedAt = Date()
        if let b64 = dict["artworkData"] as? String,
           let imgData = Data(base64Encoded: b64), !imgData.isEmpty {
            if track.artworkKey != artworkForKey {
                artworkForKey = track.artworkKey
                artworkData = imgData
            }
        } else if track.artworkKey != artworkForKey {
            // New track without artwork: drop the previous track's art so it
            // can never be shown against the wrong song.
            artworkForKey = track.artworkKey
            artworkData = nil
        }
        objectWillChange.send()
    }

    // MRCommand IDs (MediaRemote): Play=0 Pause=1 TogglePlayPause=2 Next=4 Previous=5
    func sendTogglePlayPause() { send(2) }
    func sendNext() { send(4) }
    func sendPrevious() { send(5) }
    func setShuffle(_ on: Bool) {
        runAsync(args: ["shuffle", on ? "1" : "0"])
    }

    private func send(_ id: Int) { runAsync(args: ["send", "\(id)"]) }

    private func runAsync(args: [String]) {
        guard let testClient = testClientPath else { return }
        DispatchQueue.global(qos: .utility).async {
            _ = Self.runAdapter(args: args, includeTestClient: testClient)
        }
    }

    nonisolated private static func adapterArgs(script: String, framework: String, testClient: String?, command: [String]) -> [String] {
        var a = [script, framework]
        if let testClient { a.append(testClient) }
        a += command
        return a
    }

    nonisolated private static func runAdapter(args: [String], includeTestClient: String?) -> Int32 {
        guard let script = Bundle.main.path(forResource: "mediaremote-adapter", ofType: "pl"),
              let res = Bundle.main.resourcePath else { return -1 }
        let framework = res + "/MediaRemoteAdapter.framework"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = adapterArgs(script: script, framework: framework,
                                  testClient: includeTestClient, command: args)
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }

    nonisolated private static func runAdapterCapture(args: [String], includeTestClient: String?) -> String? {
        guard let script = Bundle.main.path(forResource: "mediaremote-adapter", ofType: "pl"),
              let res = Bundle.main.resourcePath else { return nil }
        let framework = res + "/MediaRemoteAdapter.framework"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = adapterArgs(script: script, framework: framework,
                                  testClient: includeTestClient, command: args)
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }

    nonisolated private static func appName(forBundleID bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: url.path)
            return (name as NSString).deletingPathExtension
        }
        return bundleID
    }
}
