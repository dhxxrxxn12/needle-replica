import AppKit
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let nowPlaying = NowPlayingService()
    private let weather = WeatherService()
    private let calendar = CalendarService()
    private let volume = VolumeService.shared

    private var island: IslandController?
    private let desktop = DesktopController()
    private let glow = GlowController()
    private let lockPreview = LockPreviewController()
    private let settingsWindow = SettingsWindowController()
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        let island = IslandController(nowPlaying: nowPlaying, weather: weather,
                                       calendar: calendar, volume: volume)
        self.island = island
        desktop.attach(nowPlaying: nowPlaying)
        glow.attach(nowPlaying: nowPlaying)
        lockPreview.attach(nowPlaying: nowPlaying)
        settingsWindow.lockPreview = lockPreview

        settingsWindowCalendarFix()

        NotificationCenter.default.publisher(for: .desktopStyleChanged)
            .sink { [weak self] _ in self?.desktop.apply() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .beatGlowChanged)
            .sink { [weak self] _ in self?.glow.apply() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .screenChoiceChanged)
            .sink { [weak self] _ in
                self?.desktop.apply()
                self?.glow.apply()
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: Notification.Name("needleReplica.toggleIsland"))
            .sink { [weak self] _ in
                guard let self, let island = self.island else { return }
                island.state.setExpanded(!island.state.expanded,
                                          kind: island.state.expanded ? IslandAnimation.close : IslandAnimation.open)
            }
            .store(in: &cancellables)

        AudioDeviceService.shared.refresh()
        AudioDeviceService.shared.installVolumeListener()
        AirPodsService.shared.start()
        PowerService.shared.start()
        if SettingsStore.shared.screenKeeper { ScreenKeeper.shared.set(true) }
        if SettingsStore.shared.hotkeyEnabled { HotkeyService.shared.setEnabled(true) }
        if CommandLine.arguments.contains("--generate-wallpapers") {
            WallpaperStore.shared.loadOrGenerate()
        }
        if SettingsStore.shared.keySoundsEnabled {
            KeyBuddyService.shared.reloadProfile(KeySoundProfile(rawValue: SettingsStore.shared.keySoundProfile) ?? .office)
            KeyBuddyService.shared.setEnabled(true)
        }
        BrightnessService.shared.refresh()
        DiaryStore.shared.load()
        makeStatusItem()
        island.show()
        if CommandLine.arguments.contains("--expanded") {
            island.state.page = .player
            island.state.pinned = true
            island.state.expanded = true
        }
        for arg in CommandLine.arguments where arg.hasPrefix("--page=") {
            switch String(arg.dropFirst("--page=".count)) {
            case "lyrics": island.state.page = .lyrics
            case "weather": island.state.page = .weather
            case "calendar": island.state.page = .calendar
            case "timer": island.state.page = .timer
            case "tasks": island.state.page = .tasks
            case "notes": island.state.page = .notes
            case "diary": island.state.page = .diary
            case "camera": island.state.page = .camera
            case "device": island.state.page = .device
            default: break
            }
            island.state.pinned = true
            island.state.expanded = true
        }
        nowPlaying.start()
        // Weather/location starts lazily from WeatherPage.onAppear so the
        // Location prompt only appears when the user opens Weather.
    }

    /// SettingsView owns its own CalendarService for the permission button; nothing
    /// else is required here (kept to avoid a duplicate prompt at launch).
    private func settingsWindowCalendarFix() {}

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "Needle Replica")
        item.button?.image?.isTemplate = true

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Open Island", action: #selector(openIsland), keyEquivalent: ""))
        menu.addItem(.separator())
        let desktopItem = NSMenuItem(title: "Desktop Artwork", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for style in DesktopStyle.allCases {
            let mi = NSMenuItem(title: style.rawValue, action: #selector(setDesktop(_:)), keyEquivalent: "")
            mi.representedObject = style.rawValue
            mi.target = self
            sub.addItem(mi)
        }
        desktopItem.submenu = sub
        menu.addItem(desktopItem)
        menu.addItem(NSMenuItem(title: "Preview Lock Screen", action: #selector(previewLock), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Quit Needle Replica", action: #selector(quit), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    @objc private func openIsland() {
        island?.state.setExpanded(true, kind: IslandAnimation.open)
    }

    @objc private func setDesktop(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let style = DesktopStyle(rawValue: raw) else { return }
        SettingsStore.shared.desktopStyle = style
    }

    @objc private func previewLock() { lockPreview.show() }
    @objc private func openSettings() { settingsWindow.show() }
    @objc private func quit() { NSApp.terminate(nil) }
}

// Entry point (top-level in main.swift).
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    // Keep the delegate alive for the life of the process.
    withExtendedLifetime(delegate) {
        app.delegate = delegate
        app.run()
    }
}
