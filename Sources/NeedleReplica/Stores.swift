import SwiftUI
import AppKit
import AVFoundation
import UserNotifications
import CoreBluetooth
import CoreLocation
import EventKit
import IOKit
import Combine

// MARK: - Countdown timer (island ring)

@MainActor
final class TimerStore: ObservableObject {
    static let shared = TimerStore()
    @Published var endDate: Date?
    @Published var remaining: Double = 0
    @Published var running = false
    private var timer: Timer?

    func start(minutes: Double) {
        endDate = Date().addingTimeInterval(minutes * 60)
        running = true
        ensureTimer()
        requestNotificationAuth()
    }

    func pause() {
        if let endDate { remaining = max(0, endDate.timeIntervalSinceNow) }
        running = false
        endDate = nil
    }

    func cancel() {
        running = false
        endDate = nil
        remaining = 0
    }

    var isActive: Bool { running || remaining > 0 }

    private func ensureTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard running, let endDate else { return }
        remaining = max(0, endDate.timeIntervalSinceNow)
        if remaining <= 0 {
            running = false
            self.endDate = nil
            finishNotify()
            objectWillChange.send()
        }
    }

    private func requestNotificationAuth() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func finishNotify() {
        NSSound.beep()
        let content = UNMutableNotificationContent()
        content.title = "Timer done"
        content.body = "Your Needle Replica timer finished."
        content.sound = .default
        let req = UNNotificationRequest(identifier: "needle-timer", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}

// MARK: - Island tasks (checklist persisted in UserDefaults)

struct IslandTask: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var done: Bool = false
}

@MainActor
final class TasksStore: ObservableObject {
    static let shared = TasksStore()
    @Published var tasks: [IslandTask] = [] { didSet { save() } }

    private let key = "islandTasks.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([IslandTask].self, from: data) {
            tasks = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(tasks) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func add(_ title: String) {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        tasks.append(IslandTask(title: t))
    }

    func toggle(_ task: IslandTask) {
        if let i = tasks.firstIndex(where: { $0.id == task.id }) {
            tasks[i].done.toggle()
        }
    }

    func remove(_ task: IslandTask) {
        tasks.removeAll { $0.id == task.id }
    }
}

// MARK: - Listening diary (on-device JSON history)

struct DiaryEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    var title: String
    var artist: String
    var source: String
    var date: Date
    var seconds: Double
}

@MainActor
final class DiaryStore: ObservableObject {
    static let shared = DiaryStore()
    @Published var entries: [DiaryEntry] = []

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NeedleReplica", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("diary.json")
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([DiaryEntry].self, from: data) else { return }
        entries = decoded
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func record(title: String, artist: String, source: String, seconds: Double) {
        guard seconds >= 10, title != "Midnight City (Demo)" else { return }
        entries.insert(DiaryEntry(title: title, artist: artist, source: source,
                                  date: Date(), seconds: seconds), at: 0)
        if entries.count > 300 { entries = Array(entries.prefix(300)) }
        save()
    }

    var todaySeconds: Double {
        let cal = Calendar.current
        return entries.filter { cal.isDateInToday($0.date) }.reduce(0) { $0 + $1.seconds }
    }
}

// MARK: - Camera mirror (AVFoundation preview)

struct MirrorView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        let previewLayer = context.coordinator.previewLayer
        previewLayer.frame = container.bounds
        previewLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        container.layer?.addSublayer(previewLayer)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.previewLayer.frame = nsView.bounds
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        let session = AVCaptureSession()
        let previewLayer: AVCaptureVideoPreviewLayer
        private var configured = false

        override init() {
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            if let conn = layer.connection, conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = true
            }
            previewLayer = layer
            super.init()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.configure()
            }
        }

        private func configure() {
            guard !configured else { return }
            configured = true
            session.beginConfiguration()
            session.sessionPreset = .medium
            guard let camera = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input) else { session.commitConfiguration(); return }
            session.addInput(input)
            session.commitConfiguration()
            session.startRunning()
        }

        func stop() {
            if session.isRunning { session.stopRunning() }
        }
    }
}

// MARK: - Screen keeper (prevent idle display sleep while lyrics are up)

final class ScreenKeeper {
    static let shared = ScreenKeeper()
    private var assertionID: UInt32 = 0

    // IOPM symbols are not in the CLT Swift overlay: resolve dynamically.
    private func lib() -> UnsafeMutableRawPointer? {
        dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    }

    func set(_ on: Bool) {
        guard let h = lib() else { return }
        if on {
            guard assertionID == 0,
                  let sym = dlsym(h, "IOPMAssertionCreateWithName") else { return }
            typealias CreateFn = @convention(c) (CFString, UInt32, CFString, UnsafeMutablePointer<UInt32>) -> Int32
            let fn = unsafeBitCast(sym, to: CreateFn.self)
            var id: UInt32 = 0
            if fn("PreventUserIdleDisplaySleep" as CFString, 255,
                  "NeedleReplica keep screen awake" as CFString, &id) == 0 {
                assertionID = id
            }
        } else if assertionID != 0 {
            if let sym = dlsym(h, "IOPMAssertionRelease") {
                typealias ReleaseFn = @convention(c) (UInt32) -> Int32
                _ = unsafeBitCast(sym, to: ReleaseFn.self)(assertionID)
            }
            assertionID = 0
        }
    }
}

// MARK: - Global hotkey (Option+Command+Space toggles the island)

@MainActor
final class HotkeyService {
    static let shared = HotkeyService()
    private var tapPort: CFMachPort?
    private(set) var active = false

    func setEnabled(_ on: Bool) {
        if on { start() } else { stop() }
    }

    private func start() {
        guard tapPort == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard type == .keyDown, let refcon else { return Unmanaged.passUnretained(event) }
            let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags
            let isOptCmd = flags.contains(.maskAlternate) && flags.contains(.maskCommand)
            if code == 49, isOptCmd {   // Space
                let svc = Unmanaged<HotkeyService>.fromOpaque(refcon).takeUnretainedValue()
                DispatchQueue.main.async { svc.toggleIsland() }
                return nil   // swallow the keypress
            }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .listenOnly, eventsOfInterest: mask,
                                           callback: cb, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            return   // no Accessibility yet; fails silently like the key tap
        }
        tapPort = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        active = true
    }

    private func stop() {
        if let port = tapPort { CGEvent.tapEnable(tap: port, enable: false) }
        tapPort = nil
        active = false
    }

    private func toggleIsland() {
        NotificationCenter.default.post(name: Notification.Name("needleReplica.toggleIsland"), object: nil)
    }
}

// MARK: - Permissions dashboard model

@MainActor
final class PermissionsModel: ObservableObject {
    @Published var location = "Not checked"
    @Published var camera = "Not checked"
    @Published var calendar = "Not checked"
    @Published var bluetooth = "Not checked"
    @Published var screenRecording = "Not checked"
    @Published var accessibility = "Not checked"
    @Published var notifications = "Not checked"

    func refresh() {
        location = Self.describe(CLLocationManager().authorizationStatus)
        camera = Self.describe(AVCaptureDevice.authorizationStatus(for: .video))
        #if compiler(>=5.10)
        calendar = Self.describe(EKEventStore.authorizationStatus(for: .event))
        #endif
        bluetooth = Self.describeBluetooth()
        screenRecording = CGPreflightScreenCaptureAccess() ? "Granted" : "Not granted"
        accessibility = AXIsProcessTrusted() ? "Granted" : "Not granted"
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let s = Self.describe(settings.authorizationStatus)
            Task { @MainActor in self.notifications = s }
        }
    }

    private static func describe(_ s: CLAuthorizationStatus) -> String {
        switch s {
        case .authorizedAlways, .authorizedWhenInUse: return "Granted"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    private static func describe(_ s: AVAuthorizationStatus) -> String {
        switch s {
        case .authorized: return "Granted"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    private static func describe(_ s: EKAuthorizationStatus) -> String {
        switch s {
        case .fullAccess, .authorized: return "Granted"
        case .writeOnly: return "Write only"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    private static func describe(_ s: UNAuthorizationStatus) -> String {
        switch s {
        case .authorized, .provisional, .ephemeral: return "Granted"
        case .denied: return "Denied"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }

    private static func describeBluetooth() -> String {
        switch CBManager.authorization {
        case .allowedAlways: return "Granted"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }
}
