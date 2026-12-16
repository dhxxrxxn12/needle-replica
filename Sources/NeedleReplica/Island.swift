import SwiftUI
import AppKit
import Combine

/// Apple Liquid Glass (macOS 26+) with graceful pre-26 fallback used by the
/// island surface and lock-preview card. The original ships GlassView /
/// AppleGlass / LiquidKnob surfaces; this recreates that material language.
struct LiquidGlassModifier: ViewModifier {
    var enabled: Bool
    var shape: RoundedRectangle

    func body(content: Content) -> some View {
        if enabled, #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(Color.black)
        }
    }
}

extension View {
    func liquidGlass(enabled: Bool, shape: RoundedRectangle) -> some View {
        modifier(LiquidGlassModifier(enabled: enabled, shape: shape))
    }
}

enum IslandPage: CaseIterable {
    case player, lyrics, weather, calendar, timer, tasks, notes, diary, camera, device
    var icon: String {
        switch self {
        case .player: return "music.note"
        case .lyrics: return "quote.bubble"
        case .weather: return "cloud.sun"
        case .calendar: return "calendar"
        case .timer: return "timer"
        case .tasks: return "checklist"
        case .notes: return "note.text"
        case .diary: return "book.closed"
        case .camera: return "video"
        case .device: return "speaker.wave.3"
        }
    }
}

/// Animation curves recovered by decompiling Needle's Island animation statics
/// (Ghidra via REA): open spring(0.4, 0.66), peek spring(0.3, 0.68),
/// close spring(0.3, 0.95), songGrow spring(0.32, 0.72).
enum IslandAnimation {
    static let open = Animation.spring(response: 0.4, dampingFraction: 0.66)
    static let peek = Animation.spring(response: 0.3, dampingFraction: 0.68)
    static let close = Animation.spring(response: 0.3, dampingFraction: 0.95)
    static let songGrow = Animation.spring(response: 0.32, dampingFraction: 0.72)
}

@MainActor
final class IslandState: ObservableObject {
    @Published var expanded = false
    @Published var hovered = false
    @Published var page: IslandPage = .player
    @Published var dropHighlight = false
    @Published var dropMessage: String?
    var peekedByHover = false
    var pinned = false   // --expanded test launch: never auto-collapse

    func setExpanded(_ value: Bool, kind: Animation) {
        withAnimation(kind) { expanded = value }
    }
}

// MARK: - Panel controller (notch-aware positioning)

/// Hosting view with an AppKit tracking area. SwiftUI's .onHover re-fires
/// exit/enter churn while the panel frame animates on resize, which made
/// hover-peek flicker open/closed; AppKit tracking + debounce (in the
/// controller) is stable under frame changes.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    var onHoverChange: ((Bool) -> Void)?

    private var hoverArea: NSTrackingArea?

    required override init(rootView: Content) {
        super.init(rootView: rootView)
        // One stable tracking area for the view's lifetime. .inVisibleRect
        // makes AppKit resize it with the view (no manual churn), and we
        // filter events to this area only — SwiftUI installs its own
        // tracking areas on this view whose enter/exit pairs are spurious
        // for our purposes.
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        hoverArea = area
        addTrackingArea(area)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func mouseEntered(with event: NSEvent) {
        guard event.trackingArea === hoverArea else { return }
        onHoverChange?(true)
    }
    override func mouseExited(with event: NSEvent) {
        guard event.trackingArea === hoverArea else { return }
        onHoverChange?(false)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Panel that accepts file drops (original: DropCatcher over the notch).
final class IslandPanel: NSPanel, NSDraggingDestination {
    var onDropFiles: (([URL]) -> Void)?
    var onDragHover: ((Bool) -> Void)?

    override var canBecomeKey: Bool { true }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDragHover?(true)
        return .copy
    }

    func draggingExited(_ sender: NSDraggingInfo?) {
        onDragHover?(false)
    }

    func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDragHover?(false)
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }
}

@MainActor
final class IslandController {
    let panel: IslandPanel
    let state = IslandState()
    private var cancellables = Set<AnyCancellable>()
    weak var nowPlaying: NowPlayingService?
    private var hoverWork: DispatchWorkItem?

    // Collapsed geometries decompiled from NotchGeometry.of (Ghidra via REA):
    // floating pill 68x24, simulated/compact notch 140 wide (midX-70) with
    // height max(menuBarHeight, 24). Real-notch mode uses the actual notch rect.
    private let collapsedSize = NSSize(width: 68, height: 24)
    private let expandedSize = NSSize(width: 384, height: 216)

    init(nowPlaying: NowPlayingService, weather: WeatherService, calendar: CalendarService, volume: VolumeService) {
        self.nowPlaying = nowPlaying
        panel = IslandPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 34),
                            styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.registerForDraggedTypes([.fileURL])
        panel.onDragHover = { [weak self] inside in
            self?.state.dropHighlight = inside
        }
        panel.onDropFiles = { [weak self] urls in
            self?.handleDroppedFiles(urls)
        }
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false

        let root = IslandView(state: state)
            .environmentObject(nowPlaying)
            .environmentObject(weather)
            .environmentObject(calendar)
            .environmentObject(volume)
            .environmentObject(SettingsStore.shared)
        let hosting = IslandHostingView(rootView: root)
        hosting.autoresizingMask = [.width, .height]
        hosting.sizingOptions = []
        hosting.onHoverChange = { [weak self] inside in
            self?.hoverChanged(inside)
        }
        panel.contentView = hosting
        panel.contentMinSize = NSSize(width: 0, height: 0)
        panel.contentMaxSize = NSSize(width: 10000, height: 10000)

        state.$expanded.dropFirst().sink { [weak self] v in
            // @Published fires in willSet: state.expanded still holds the old
            // value here, so pass the new value explicitly.
            self?.layout(expanded: v, animate: true)
        }.store(in: &cancellables)

        // Collapse back to the bare notch when playback pauses (if enabled) —
        // unless the cursor is currently hovering (peek), otherwise the
        // 1.5s poll fights hover-expand in a flicker loop.
        nowPlaying.$track.dropFirst().sink { [weak self] track in
            guard let self, let track else { return }
            if !self.state.pinned && !self.state.hovered && SettingsStore.shared.collapseWhenPaused && !track.isPlaying && self.state.expanded {
                self.state.peekedByHover = false
                self.state.setExpanded(false, kind: IslandAnimation.close)
            }
        }.store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.layout(animate: false) }
            .store(in: &cancellables)
        SettingsStore.shared.$islandMode.sink { [weak self] _ in self?.layout(animate: true) }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .screenChoiceChanged)
            .sink { [weak self] _ in self?.layout(animate: true) }
            .store(in: &cancellables)
    }

    func show() {
        layout(animate: false)
        panel.orderFrontRegardless()
    }

    /// True only when the target screen has a physical notch and the mode allows it.
    private func useNotch(screen: NSScreen) -> Bool {
        let hasNotch = screen.auxiliaryTopLeftArea != nil || screen.auxiliaryTopRightArea != nil
        guard hasNotch else { return false }
        switch SettingsStore.shared.islandMode {
        case .notch, .automatic: return true
        case .floating: return false
        }
    }

    private func targetScreen() -> NSScreen {
        preferredScreen()
    }

    func layout(expanded override: Bool? = nil, animate: Bool) {
        let isExpanded = override ?? state.expanded
        let screen = targetScreen()
        let f = screen.frame
        let notch = useNotch(screen: screen)
        var size: NSSize
        var origin: NSPoint

        if isExpanded {
            size = expandedSize
            origin = NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height)
        } else if notch, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let w = f.width - left.width - right.width
            let h = max(left.height, right.height)
            size = NSSize(width: max(w, 64), height: min(max(h, 28), 40))
            origin = NSPoint(x: f.minX + left.width, y: f.maxY - size.height)
        } else if SettingsStore.shared.islandMode == .notch {
            // Compact mode on a screen without a notch: 140 wide, height = menu bar height (min 24).
            let menuBarHeight = max(f.maxY - screen.visibleFrame.maxY, 24)
            size = NSSize(width: 140, height: menuBarHeight)
            origin = NSPoint(x: f.midX - size.width / 2, y: f.maxY - size.height)
        } else {
            // Floating: 68x24 pill hanging 6pt below the menu bar
            // (decompiled: top at screenMaxY - floatBase - 24, gap = base-6,
            // where floatBase clamps to the menu-bar height).
            size = collapsedSize
            origin = NSPoint(x: f.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 6)
        }

        let frame = NSRect(origin: origin, size: size)
        panel.setFrame(frame, display: true, animate: animate)
    }

    func toggle() {
        state.expanded.toggle()
    }

    private var dropMessageWork: DispatchWorkItem?

    /// Copies dropped files into ~/Documents/NeedleReplica Drops (keeps the
    /// gesture honest: files land in a known folder, nothing is uploaded).
    private func handleDroppedFiles(_ urls: [URL]) {
        let fm = FileManager.default
        let dir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NeedleReplica Drops", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var saved = 0
        for url in urls {
            var dest = dir.appendingPathComponent(url.lastPathComponent)
            var n = 1
            while fm.fileExists(atPath: dest.path) {
                let ext = url.pathExtension
                let base = url.deletingPathExtension().lastPathComponent
                dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                n += 1
            }
            if (try? fm.copyItem(at: url, to: dest)) != nil { saved += 1 }
        }
        state.dropMessage = saved > 0 ? "Saved \(saved) file\(saved == 1 ? "" : "s") to Documents/NeedleReplica Drops" : "Could not save dropped files"
        dropMessageWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.state.dropMessage = nil }
        dropMessageWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    /// Debounced hover handling: entering schedules a peek-expand after
    /// 120 ms; leaving schedules collapse after 250 ms. Frame-change churn
    /// (exit+enter pairs within milliseconds while the panel animates)
    /// cancels the pending opposite action, so it cannot flicker.
    private func hoverChanged(_ inside: Bool) {
        hoverWork?.cancel()
        hoverWork = nil
        state.hovered = inside
        guard SettingsStore.shared.expandOnHover else { return }
        if inside {
            guard !state.expanded else { return }
            let work = DispatchWorkItem { [weak self] in
                // Verify against the live cursor position, not just the last
                // tracking event (events can be processed out of order with
                // the cursor's actual position after panel moves).
                guard let self, self.state.hovered, !self.state.expanded,
                      self.panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.state.peekedByHover = true
                self.state.setExpanded(true, kind: IslandAnimation.peek)
            }
            hoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        } else {
            guard state.peekedByHover else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.state.hovered, self.state.peekedByHover else { return }
                self.state.peekedByHover = false
                self.state.setExpanded(false, kind: IslandAnimation.close)
            }
            hoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
    }
}

// MARK: - Island view

struct IslandView: View {
    @ObservedObject var state: IslandState
    @EnvironmentObject var nowPlaying: NowPlayingService
    @EnvironmentObject var weather: WeatherService
    @EnvironmentObject var calendar: CalendarService
    @EnvironmentObject var volume: VolumeService
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        Group {
            if state.expanded {
                expandedBody
            } else {
                collapsedBody
            }
        }
        .liquidGlass(enabled: settings.liquidGlass, shape: islandShape)
        .clipShape(islandShape)
        .contentShape(islandShape)
        .overlay {
            if state.dropHighlight {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.orange, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Color.orange.opacity(0.12))
                    .overlay(Text("Drop files to keep them here")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange))
                    .padding(3)
            }
        }
        .overlay(alignment: .bottom) {
            if let msg = state.dropMessage {
                Text(msg).font(.system(size: 10, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.white.opacity(0.16)).cornerRadius(10)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: state.dropHighlight)
        // Hover peek is handled by IslandController via AppKit tracking
        // (see IslandHostingView) to avoid resize-induced hover flicker.
        .onTapGesture {
            if state.peekedByHover { state.peekedByHover = false }
            state.setExpanded(!state.expanded, kind: state.expanded ? IslandAnimation.close : IslandAnimation.open)
        }
    }

    /// Notch mode: square top corners (it merges into the notch), rounded bottom.
    /// Expanded/floating: rounded rectangle everywhere.
    private var islandShape: RoundedRectangle {
        if !state.expanded {
            // floating pill / notch: fully rounded ends
            return RoundedRectangle(cornerRadius: 18, style: .continuous)
        }
        // Decompiled NotchView.plateCorner == inset == 20.
        return RoundedRectangle(cornerRadius: 20, style: .continuous)
    }

    // MARK: collapsed

    private var collapsedBody: some View {
        GeometryReader { geo in
            HStack(spacing: 6) {
                if let track = nowPlaying.track, track.isPlaying || state.hovered {
                    // songGrow spring (0.32/0.72) on the cover when the song changes.
                    artworkThumb(size: 18)
                        .id(track.artworkKey)
                        .transition(.scale(scale: 0.6))
                        .animation(IslandAnimation.songGrow, value: track.artworkKey)
                    if geo.size.width > 110 {
                        Text(track.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    waveformBars(playing: track.isPlaying)
                } else {
                    waveformBars(playing: false)
                }
                Spacer(minLength: 2)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func artworkThumb(size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(nowPlaying.artworkColor.opacity(0.7))
            if let img = nowPlaying.artwork {
                Image(nsImage: img).resizable().scaledToFill()
            } else if nowPlaying.track?.source == "Demo" {
                Image(systemName: "music.note").font(.system(size: size * 0.5)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private func waveformBars(playing: Bool) -> some View {
        TimelineView(.animation(minimumInterval: 0.12)) { ctx in
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let phase = ctx.date.timeIntervalSinceReferenceDate * 3 + Double(i) * 1.3
                    let h = playing ? (6 + 7 * abs(sin(phase))) : 5.0
                    Capsule().fill(Color.white.opacity(0.85)).frame(width: 2.5, height: h)
                }
            }
        }
    }

    // MARK: expanded

    private var expandedBody: some View {
        VStack(spacing: 0) {
            pageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(Color.white.opacity(0.12))
            HStack(spacing: 4) {
                ForEach(visiblePages, id: \.self) { page in
                    Button {
                        state.page = page
                    } label: {
                        Image(systemName: page.icon)
                            .font(.system(size: 13))
                            .foregroundStyle(state.page == page ? Color.white : Color.white.opacity(0.45))
                            .frame(width: 30, height: 24)
                            .background(state.page == page ? Color.white.opacity(0.14) : Color.clear)
                            .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button { state.setExpanded(false, kind: IslandAnimation.close) } label: {
                    Image(systemName: "chevron.up").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    private var visiblePages: [IslandPage] {
        var pages: [IslandPage] = [.player]
        if settings.showLyrics { pages.append(.lyrics) }
        if settings.showWeather { pages.append(.weather) }
        if settings.showCalendar { pages.append(.calendar) }
        pages += [.timer, .tasks, .notes, .diary, .camera, .device]
        return pages
    }

    @ViewBuilder
    private var pageContent: some View {
        switch state.page {
        case .player: PlayerPage()
        case .lyrics: LyricsPage()
        case .weather: WeatherPage()
        case .calendar: CalendarPage()
        case .timer: TimerPage()
        case .tasks: TasksPage()
        case .notes: NotesPage()
        case .diary: DiaryPage()
        case .camera: CameraPage()
        case .device: DevicePage()
        }
    }
}

// MARK: - Pages

struct PlayerPage: View {
    @EnvironmentObject var nowPlaying: NowPlayingService
    @ObservedObject var airpods = AirPodsService.shared

    var body: some View {
        Group {
            if let track = nowPlaying.track {
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(nowPlaying.artworkColor.opacity(0.8))
                        if let img = nowPlaying.artwork {
                            DraggableArtworkView(image: img, suggestedName: "\(track.title.replacingOccurrences(of: "/", with: "-")).png")
                        } else {
                            Image(systemName: "music.note").font(.system(size: 34)).foregroundStyle(.white.opacity(0.9))
                        }
                    }
                    .frame(width: 92, height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                        Text(track.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                        Text("\(track.album.isEmpty ? "Unknown album" : track.album) · \(track.source)")
                            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
                        Spacer(minLength: 2)
                        if let pod = airpods.devices.first(where: \.connected) {
                            HStack(spacing: 5) {
                                Image(systemName: "airpods").font(.system(size: 10)).foregroundStyle(.white.opacity(0.75))
                                Text(pod.name).font(.system(size: 10)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                                if let b = pod.battery {
                                    Text("\(b)%").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                                }
                            }
                        }
                        progress(track: track)
                        controls(track: track)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "music.note").font(.system(size: 26)).foregroundStyle(.white.opacity(0.5))
                    Text("Nothing playing").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    Text("Play a song in Spotify or Music, or enable the demo track in Settings.")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func progress(track: Track) -> some View {
        // Re-render every second so elapsed interpolates between polls.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 2) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18)).frame(height: 4)
                        Capsule().fill(nowPlaying.artworkColor == .gray ? Color.white : nowPlaying.artworkColor)
                            .frame(width: geo.size.width * fraction(track), height: 4)
                    }
                }
                .frame(height: 4)
                HStack {
                    Text(formatClock(track.elapsed)).font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    Text(track.duration > 0 ? formatClock(track.duration) : "--:--")
                        .font(.system(size: 9)).foregroundStyle(.white.opacity(0.55))
                }
            }
        }
    }

    private func fraction(_ t: Track) -> CGFloat {
        guard t.duration > 0 else { return 0 }
        return CGFloat(min(max(t.elapsed / t.duration, 0), 1))
    }

    private func controls(track: Track) -> some View {
        HStack(spacing: 16) {
            Button { nowPlaying.previous() } label: {
                Image(systemName: "backward.fill").font(.system(size: 15))
            }.buttonStyle(.plain).foregroundStyle(.white)

            Button { nowPlaying.togglePlayPause() } label: {
                Image(systemName: track.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22))
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.16))
                    .clipShape(Circle())
            }.buttonStyle(.plain).foregroundStyle(.white)

            Button { nowPlaying.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 15))
            }.buttonStyle(.plain).foregroundStyle(.white)

            if track.source == "Spotify" || track.mrBundleID != nil {
                Button { nowPlaying.toggleShuffle() } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 12))
                        .foregroundStyle(track.isShuffled ? Color.green : Color.white.opacity(0.5))
                }.buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.top, 2)
    }
}

struct LyricsPage: View {
    @EnvironmentObject var nowPlaying: NowPlayingService
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { _ in
            ZStack {
                if settings.lyricsStyle == .blurred, let img = nowPlaying.artwork {
                    Image(nsImage: img)
                        .resizable().scaledToFill()
                        .blur(radius: 18)
                        .opacity(0.85)
                        .clipped()
                    Color.black.opacity(0.55)
                }
                lyricsContent
            }
        }
    }

    private var lyricsContent: some View {
            VStack(alignment: .leading, spacing: 8) {
                if nowPlaying.words.isEmpty {
                    Text(nowPlaying.lyricsState.isEmpty ? "No synced lyrics." : nowPlaying.lyricsState)
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                } else {
                    let pos = nowPlaying.track?.elapsed ?? 0
                    let curWord = WordClock.currentIndex(words: nowPlaying.words, position: pos)
                    let curLine = curWord >= 0 ? nowPlaying.words[curWord].line : 0

                    if curLine > 0 {
                        Text(lineText(curLine - 1))
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.35)).lineLimit(1)
                    }

                    // Current line, word by word with WordClock.shown() ramps.
                    // Style variants mirror the original's scene types
                    // (classic words / Lens focus / Terminal typed lines).
                    if settings.lyricsStyle == .bigWords {
                        BigWordLyrics(words: nowPlaying.words,
                                      currentWordID: curWord >= 0 ? nowPlaying.words[curWord].id : -1,
                                      accent: nowPlaying.artworkColor)
                    } else if settings.lyricsStyle == .terminal {
                        TerminalLyrics(words: nowPlaying.words, currentLine: curLine,
                                       currentWordID: curWord >= 0 ? nowPlaying.words[curWord].id : -1,
                                       position: pos)
                    } else {
                        FlowWords(words: nowPlaying.words.filter { $0.line == curLine },
                                  currentWordID: curWord >= 0 ? nowPlaying.words[curWord].id : -1,
                                  position: pos,
                                  allWords: nowPlaying.words,
                                  accent: nowPlaying.artworkColor,
                                  lens: settings.lyricsStyle == .lens,
                                  style: settings.lyricsStyle)
                    }

                    if curLine + 1 < nowPlaying.lyrics.count {
                        Text(nowPlaying.lyrics[curLine + 1].text)
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                    }
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(16)
    }

    private func lineText(_ line: Int) -> String {
        nowPlaying.words.filter { $0.line == line }.map(\.text).joined(separator: " ")
    }
}

/// Terminal style: recent lines typed out in monospaced code lines;
/// words appear (full opacity) once sung, future words stay dim.
private struct TerminalLyrics: View {
    var words: [LyricWord]
    var currentLine: Int
    var currentWordID: Int
    var position: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(linesToShow, id: \.self) { line in
                HStack(spacing: 5) {
                    Text(">").foregroundStyle(Color.green.opacity(0.8))
                    ForEach(words.filter { $0.line == line }, id: \.id) { w in
                        let sung = w.id <= currentWordID
                        Text(w.text)
                            .foregroundStyle(Color.white.opacity(sung ? 0.95 : 0.3))
                    }
                }
                .font(.system(size: 13, design: .monospaced))
                .lineLimit(1)
            }
        }
    }

    private var linesToShow: [Int] {
        let first = max(0, currentLine - 2)
        return Array(first...currentLine)
    }
}

/// Big Words style: only the sung word, huge and centred, with neighbours small.
private struct BigWordLyrics: View {
    var words: [LyricWord]
    var currentWordID: Int
    var accent: Color

    var body: some View {
        let idx = words.firstIndex { $0.id == currentWordID } ?? 0
        VStack(spacing: 4) {
            if idx > 0 {
                Text(words[idx - 1].text)
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.35)).lineLimit(1)
            }
            Text(words.isEmpty ? "" : words[min(idx, words.count - 1)].text)
                .font(.system(size: 36, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: accent, radius: 10)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .id(currentWordID)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
                .animation(.spring(response: 0.32, dampingFraction: 0.72), value: currentWordID)
            if idx + 1 < words.count {
                Text(words[idx + 1].text)
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Word-by-word line: each word's opacity comes from WordClock.shown()
/// (decompiled ramps), the sung word is bold with an accent shadow.
/// Lens style additionally blurs/dims non-sung words and scales the sung word.
private struct FlowWords: View {
    var words: [LyricWord]
    var currentWordID: Int
    var position: Double
    var allWords: [LyricWord]
    var accent: Color
    var lens: Bool = false
    var style: LyricsStyleSetting = .classic

    var body: some View {
        flow
    }

    private var flow: some View {
        // Greedy wrap: pack words into rows of ~34 characters.
        let rows = packWords()
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ForEach(row, id: \.id) { w in
                        let shown = WordClock.shown(w.id, words: allWords, position: position)
                        let isCurrent = w.id == currentWordID
                        Text(w.text)
                            .font(.system(size: 19, weight: isCurrent ? .bold : .semibold))
                            .foregroundStyle(Color.white.opacity(lens && !isCurrent ? 0.15 + 0.35 * shown : 0.3 + 0.7 * shown))
                            .blur(radius: lens && !isCurrent ? 1.6 : 0)
                            .scaleEffect(lens && isCurrent ? 1.12 : 1.0)
                            .offset(y: style == .wave ? sin(Double(w.id) * 0.9 + position * 2.2) * 4 : 0)
                            .shadow(color: isCurrent ? accent : .clear, radius: isCurrent ? 8 : 0)
                            .overlay(alignment: .topTrailing) {
                                if style == .stars {
                                    Text("✦")
                                        .font(.system(size: 10))
                                        .foregroundStyle(Color.white.opacity(shown * (0.4 + 0.6 * abs(sin(position * 3 + Double(w.id))))))
                                        .offset(x: 7, y: -7)
                                }
                            }
                    }
                }
            }
        }
    }

    private func packWords() -> [[LyricWord]] {
        var rows: [[LyricWord]] = [[]]
        var count = 0
        for w in words {
            let len = w.text.count + 1
            if count + len > 34, !rows[rows.count - 1].isEmpty {
                rows.append([])
                count = 0
            }
            rows[rows.count - 1].append(w)
            count += len
        }
        return rows.filter { !$0.isEmpty }
    }
}

@MainActor
final class ForecastModeModel: ObservableObject {
    @Published var showingDays = false
}

struct WeatherPage: View {
    @EnvironmentObject var weather: WeatherService
    @EnvironmentObject var settings: SettingsStore
    @ObservedObject var mode = ForecastModeModel()
    private var showingDays: Bool { mode.showingDays }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if let cur = weather.current {
                    Image(systemName: WeatherSymbol.of(symbol: cur.symbol)).font(.system(size: 26)).foregroundStyle(.yellow)
                    Text("\(Int(cur.temperature.rounded()))°")
                        .font(.system(size: 32, weight: .light)).foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(weather.placeName).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                        Text(showingDays ? "10 days · MET Norway" : "next 24 hours · MET Norway").font(.system(size: 9)).foregroundStyle(.white.opacity(0.4))
                    }
                } else {
                    Text("Loading weather…").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                Picker("", selection: $mode.showingDays) {
                    Text("Hours").tag(false)
                    Text("Days").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
                .labelsHidden()
            }
            if showingDays {
                daysView
            } else {
                hoursView
            }
            Spacer()
        }
        .padding(16)
        .onAppear { weather.start() }
    }

    /// Hour strip with temperature labels positioned by value within the
    /// strip's range (the original's IslandForecast.degrees placement).
    private var hoursView: some View {
        let hs = Array(weather.hours.dropFirst().prefix(6))
        let temps = hs.map(\.temperature)
        let lo = temps.min() ?? 0, hi = temps.max() ?? 1
        let range = max(hi - lo, 1)
        return HStack(alignment: .bottom, spacing: 14) {
            ForEach(Array(hs.enumerated()), id: \.offset) { _, h in
                VStack(spacing: 2) {
                    Text(h.time, format: .dateTime.hour()).font(.system(size: 9)).foregroundStyle(.white.opacity(0.6))
                    Image(systemName: WeatherSymbol.of(symbol: h.symbol)).font(.system(size: 13)).foregroundStyle(.white)
                    // Vertical offset by temperature position in range.
                    Text("\(Int(h.temperature.rounded()))°").font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                        .offset(y: -CGFloat((h.temperature - lo) / range) * 8)
                }
            }
        }
    }

    private var daysView: some View {
        VStack(spacing: 4) {
            ForEach(Array(weather.days.prefix(5).enumerated()), id: \.offset) { _, d in
                HStack(spacing: 10) {
                    Text(d.date, format: .dateTime.weekday(.abbreviated))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: 36, alignment: .leading)
                    Image(systemName: d.symbol).font(.system(size: 13)).foregroundStyle(.white)
                    Text("\(Int(d.minTemp.rounded()))°").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                    // Range bar: lo..hi positioned within the week's span.
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.15)).frame(width: 90, height: 4)
                        Capsule().fill(Color.orange)
                            .frame(width: barWidth(d), height: 4)
                            .offset(x: barOffset(d))
                    }
                    Text("\(Int(d.maxTemp.rounded()))°").font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                    Spacer()
                }
            }
        }
    }

    private func weekRange() -> (lo: Double, hi: Double) {
        let lo = weather.days.map(\.minTemp).min() ?? 0
        let hi = weather.days.map(\.maxTemp).max() ?? 1
        return (lo, max(hi - lo, 1))
    }
    private func barOffset(_ d: ForecastDay) -> CGFloat {
        let r = weekRange()
        return CGFloat((d.minTemp - r.lo) / r.hi) * 90
    }
    private func barWidth(_ d: ForecastDay) -> CGFloat {
        let r = weekRange()
        return max(CGFloat((d.maxTemp - d.minTemp) / r.hi) * 90, 4)
    }
}

struct CalendarPage: View {
    @EnvironmentObject var calendar: CalendarService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !calendar.authorized {
                Text("Calendar is off").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text("Allow calendar access to see today's events here.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                Button("Allow Calendar Access") { calendar.requestAccess() }
                    .buttonStyle(.bordered).controlSize(.small)
            } else if calendar.events.isEmpty {
                Text("Nothing scheduled today").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
            } else {
                ForEach(Array(calendar.events.prefix(4).enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .top, spacing: 10) {
                        Text(e.start, format: .dateTime.hour().minute())
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
                            .frame(width: 44, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(e.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                            if let loc = e.location, !loc.isEmpty {
                                Text(loc).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                            }
                        }
                        Spacer()
                    }
                }
            }
            Spacer()
        }
        .padding(16)
        .onAppear { calendar.refresh() }
    }
}

struct DevicePage: View {
    @EnvironmentObject var volume: VolumeService
    @ObservedObject var levels = LevelsFollower.shared
    @ObservedObject var brightness = BrightnessService.shared
    @ObservedObject var audioDevices = AudioDeviceService.shared
    @ObservedObject var audioProcesses = AudioProcessService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Volume", systemImage: "speaker.wave.3").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                Slider(value: $volume.volume, in: 0...1)
                    .tint(.white)
                    .onAppear { volume.refresh() }
            }
            // Band levels from the decompiled LyricsLevelsFollower springs
            // (bass/mid/treble). Simulated in the clone (no audio tap).
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .bottom, spacing: 10) {
                    eqBar("Bass", value: levels.output.bass, maxValue: 1.4, color: .orange)
                    eqBar("Mid", value: levels.output.mid, maxValue: 1.4, color: .yellow)
                    eqBar("Treble", value: levels.output.treble, maxValue: 1.4, color: .teal)
                    eqBar("Kick", value: levels.output.kick, maxValue: 1.0, color: .pink)
                    Spacer()
                    Text("simulated\n(no audio tap)")
                        .font(.system(size: 8)).foregroundStyle(.white.opacity(0.4))
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("Brightness", systemImage: "sun.max").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                if BrightnessService.shared.available {
                    Slider(value: Binding(
                        get: { brightness.brightness },
                        set: { brightness.set($0) }
                    ), in: 0...1).tint(.white)
                } else {
                    Text("Brightness unavailable via DisplayServices on this display. Use system keys.")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Label("Output device", systemImage: "hifispeaker.2").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                Picker("", selection: Binding(
                    get: { audioDevices.currentID },
                    set: { audioDevices.setDefault(id: $0) }
                )) {
                    ForEach(audioDevices.devices) { d in
                        Text(d.name).tag(d.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 220, alignment: .leading)
                .onAppear { audioDevices.refresh() }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Label("App volumes", systemImage: "apps.iphone")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                    Spacer()
                    Button { audioProcesses.refresh() } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 9))
                    }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.6))
                }
                if audioProcesses.processes.isEmpty {
                    Text("No audio apps detected right now (play something first).")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                } else {
                    ScrollView {
                        VStack(spacing: 5) {
                            ForEach(audioProcesses.processes) { proc in
                                HStack(spacing: 8) {
                                    Text(proc.name).font(.system(size: 11)).foregroundStyle(.white)
                                        .frame(width: 110, alignment: .leading).lineLimit(1)
                                    Slider(value: Binding(
                                        get: { proc.volume },
                                        set: { audioProcesses.setVolume(proc, $0) }
                                    ), in: 0...1).tint(.white)
                                }
                            }
                        }
                    }
                    .frame(height: 74)
                }
            }
            .onAppear { audioProcesses.refresh() }
            Spacer()
        }
        .padding(14)
    }

    private func eqBar(_ label: String, value: Float, maxValue: Float, color: Color) -> some View {
        VStack(spacing: 3) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.12))
                    .frame(width: 16, height: 34)
                RoundedRectangle(cornerRadius: 3).fill(color)
                    .frame(width: 16, height: CGFloat(min(max(value / maxValue, 0), 1)) * 34)
            }
            Text(label).font(.system(size: 8)).foregroundStyle(.white.opacity(0.55))
        }
    }
}

// MARK: - Timer page (countdown ring)

struct TimerPage: View {
    @ObservedObject var timerStore = TimerStore.shared
    @ObservedObject var draft = TimerDraft()

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.15), lineWidth: 7)
                Circle()
                    .trim(from: 0, to: ringFraction)
                    .stroke(Color.orange, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 1) {
                    Text(formatClock(timerStore.remaining))
                        .font(.system(size: 22, weight: .light)).foregroundStyle(.white)
                    Text(timerStore.running ? "running" : (timerStore.remaining > 0 ? "paused" : "ready"))
                        .font(.system(size: 9)).foregroundStyle(.white.opacity(0.5))
                }
            }
            .frame(width: 86, height: 86)

            HStack(spacing: 8) {
                ForEach([1.0, 5.0, 10.0, 25.0], id: \.self) { m in
                    Button("\(Int(m))m") { draft.minutes = m }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(draft.minutes == m ? .orange : .gray)
                }
            }
            HStack(spacing: 10) {
                if timerStore.running {
                    Button("Pause") { timerStore.pause() }.buttonStyle(.bordered).controlSize(.small)
                    Button("Cancel", role: .destructive) { timerStore.cancel() }.buttonStyle(.bordered).controlSize(.small)
                } else {
                    Button(timerStore.remaining > 0 ? "Resume" : "Start") {
                        if timerStore.remaining > 0 {
                            timerStore.start(minutes: timerStore.remaining / 60)
                        } else {
                            timerStore.start(minutes: draft.minutes)
                        }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small).tint(.orange)
                    if timerStore.remaining > 0 {
                        Button("Cancel", role: .destructive) { timerStore.cancel() }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            Spacer()
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var ringFraction: Double {
        let total = Double(draft.minutes * 60)
        guard total > 0 else { return 0 }
        let elapsed = total - timerStore.remaining
        return min(max(elapsed / total, 0), 1)
    }
}

/// Avoids @State (macro plugin unavailable without full Xcode).
final class TimerDraft: ObservableObject {
    @Published var minutes: Double = 5
}

// MARK: - Tasks page

struct TasksPage: View {
    @ObservedObject var store = TasksStore.shared
    @ObservedObject var draft = TaskDraft()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("New task…", text: $draft.text)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit {
                        store.add(draft.text)
                        draft.text = ""
                    }
                Button { store.add(draft.text); draft.text = "" } label: {
                    Image(systemName: "plus")
                }.buttonStyle(.bordered).controlSize(.small)
            }
            if store.tasks.isEmpty {
                Text("No tasks yet — add one above. Stored on this Mac only.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(store.tasks) { task in
                            HStack(spacing: 8) {
                                Button { store.toggle(task) } label: {
                                    Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(task.done ? Color.green : Color.white.opacity(0.6))
                                }.buttonStyle(.plain)
                                Text(task.title)
                                    .font(.system(size: 12))
                                    .foregroundStyle(task.done ? Color.white.opacity(0.4) : Color.white)
                                    .strikethrough(task.done)
                                    .lineLimit(1)
                                Spacer()
                                Button(role: .destructive) { store.remove(task) } label: {
                                    Image(systemName: "trash").font(.system(size: 10))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            Spacer()
        }
        .padding(14)
    }
}

final class TaskDraft: ObservableObject {
    @Published var text = ""
}

// MARK: - Diary page (listening history, on-device)

struct DiaryPage: View {
    @ObservedObject var diary = DiaryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Today: \(formatClock(diary.todaySeconds)) listened")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                Spacer()
                Text("\(diary.entries.count) plays recorded")
                    .font(.system(size: 9)).foregroundStyle(.white.opacity(0.45))
            }
            if diary.entries.isEmpty {
                Text("Play something for 10+ seconds and it will appear here. History never leaves this Mac.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(diary.entries.prefix(12)) { e in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(e.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                                    Text("\(e.artist) · \(e.source)").font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                                }
                                Spacer()
                                Text(e.date, format: .dateTime.hour().minute())
                                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                                Text(formatClock(e.seconds))
                                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.7))
                            }
                        }
                    }
                }
            }
            Spacer()
        }
        .padding(14)
    }
}

// MARK: - Camera mirror page

struct CameraPage: View {
    var body: some View {
        MirrorView()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(10)
            .overlay(Text("Mirror").font(.system(size: 9)).foregroundStyle(.white.opacity(0.8))
                .padding(6).background(Color.black.opacity(0.45)).cornerRadius(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(16))
    }
}

// MARK: - Draggable artwork (AppKit drag session; SwiftUI .draggable needs
// UniformTypeKit which the CLT-only SDK lacks)

struct DraggableArtworkView: NSViewRepresentable {
    var image: NSImage
    var suggestedName: String

    func makeNSView(context: Context) -> DragImageView {
        let view = DragImageView(frame: NSRect(x: 0, y: 0, width: 92, height: 92))
        view.image = image
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        view.toolTip = "Drag to copy artwork as PNG"
        return view
    }

    /// NSImageView's fitting size is the image's natural size (e.g. 1200pt),
    /// which made SwiftUI centre-crop it into the 92pt frame. Always fit
    /// the proposal instead so the whole cover shows.
    func sizeThatFits(_ proposal: ProposedViewSize, context: Context) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 92, height: 92))
    }

    func updateNSView(_ nsView: DragImageView, context: Context) {
        nsView.image = image
        nsView.imageScaling = .scaleProportionallyUpOrDown
        nsView.suggestedName = suggestedName
    }
}

final class DragImageView: NSImageView, NSDraggingSource {
    var suggestedName = "artwork.png"

    override func mouseDown(with event: NSEvent) {
        guard let image, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            super.mouseDown(with: event)
            return
        }
        // Drag out as a real file (Finder/desktop accept file-URL items).
        let safe = suggestedName.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("NeedleReplicaArtwork").appendingPathComponent(safe)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? png.write(to: url)) != nil else { super.mouseDown(with: event); return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

// MARK: - Notes page (persisted free text)

final class NotesDraft: ObservableObject {
    @Published var text: String = UserDefaults.standard.string(forKey: "islandNote") ?? "" {
        didSet { UserDefaults.standard.set(text, forKey: "islandNote") }
    }
}

struct NotesPage: View {
    @ObservedObject var draft = NotesDraft()

    var body: some View {
        TextEditor(text: $draft.text)
            .font(.system(size: 12))
            .scrollContentBackground(.hidden)
            .foregroundStyle(.white)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text("Notes for you…\nStored on this Mac only.")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.35))
                        .padding(16)
                        .allowsHitTesting(false)
                }
            }
    }
}
