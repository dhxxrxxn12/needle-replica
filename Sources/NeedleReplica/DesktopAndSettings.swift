import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Desktop window (turntable / aura behind other windows)

@MainActor
final class DesktopController {
    private var window: NSPanel?
    private weak var nowPlaying: NowPlayingService?

    func attach(nowPlaying: NowPlayingService) {
        self.nowPlaying = nowPlaying
        apply()
    }

    func apply() {
        let style = SettingsStore.shared.desktopStyle
        guard style != .off, let nowPlaying else {
            window?.orderOut(nil)
            window = nil
            return
        }
        if window == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 480),
                                styleMask: [.nonactivatingPanel, .borderless],
                                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
            panel.collectionBehavior = [.stationary, .canJoinAllSpaces, .fullScreenAuxiliary]
            window = panel
        }
        guard let window else { return }
        let screen = preferredScreen()
        let root = DesktopView(style: style)
            .environmentObject(nowPlaying)
            .environmentObject(SettingsStore.shared)
        let hosting = NSHostingView(rootView: root)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        if style.isLive {
            // Live wallpapers cover the whole desktop (behind other windows).
            window.setFrame(screen.frame, display: true)
        } else {
            let w: CGFloat = 480
            window.setFrame(NSRect(x: screen.frame.maxX - w - 48, y: screen.frame.minY + 48, width: w, height: w), display: true)
        }
        window.orderFrontRegardless()
    }
}

struct DesktopView: View {
    var style: DesktopStyle
    @EnvironmentObject var nowPlaying: NowPlayingService

    var body: some View {
        Group {
            switch style {
            case .turntable: TurntableView()
            case .sleeve: SleeveView()
            case .aura: AuraView()
            case .words: WordsSceneView()
            case .voxel: MetalVoxelWrapper()
            case .painting: WinterPaintingView()
            case .off: EmptyView()
            }
        }
        .padding(style.isLive ? 0 : 24)
    }
}

private struct TurntableView: View {
    @EnvironmentObject var nowPlaying: NowPlayingService

    var body: some View {
        VStack(spacing: 14) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
                let playing = nowPlaying.track?.isPlaying == true
                // 33⅓ rpm = 200°/s (standard turntable speed; the original's
                // exact fps literal is passed by its scene view).
                let angle = playing ? ctx.date.timeIntervalSinceReferenceDate * 200 : 0
                ZStack {
                    Circle()
                        .fill(Color(red: 0.06, green: 0.06, blue: 0.07))
                        .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
                    ForEach(1..<5, id: \.self) { i in
                        Circle()
                            .stroke(Color.white.opacity(0.07), lineWidth: 1)
                            .padding(CGFloat(i) * 22)
                    }
                    Group {
                        if let img = nowPlaying.artwork {
                            Image(nsImage: img).resizable().scaledToFill()
                        } else {
                            Circle().fill(nowPlaying.artworkColor)
                        }
                    }
                    .frame(width: 150, height: 150)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.25)))
                    Circle().fill(Color.black).frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.white.opacity(0.4), lineWidth: 1))
                }
                .rotationEffect(.degrees(angle))
            }
            .frame(width: 330, height: 330)

            if let t = nowPlaying.track {
                Text(t.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(t.artist).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct AuraView: View {
    @EnvironmentObject var nowPlaying: NowPlayingService

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 36)
                .fill(nowPlaying.artworkColor.opacity(0.35))
                .blur(radius: 46)
                .padding(30)
            VStack(spacing: 14) {
                Group {
                    if let img = nowPlaying.artwork {
                        Image(nsImage: img).resizable().scaledToFill()
                    } else {
                        RoundedRectangle(cornerRadius: 20).fill(nowPlaying.artworkColor)
                    }
                }
                .frame(width: 250, height: 250)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .shadow(color: nowPlaying.artworkColor.opacity(0.7), radius: 30)

                if let t = nowPlaying.track {
                    Text(t.title).font(.system(size: 18, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(t.artist).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                }
                if let cur = currentLyric {
                    Text(cur).font(.system(size: 14, weight: .medium)).foregroundStyle(.primary.opacity(0.85)).lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var currentLyric: String? {
        guard let t = nowPlaying.track, !nowPlaying.lyrics.isEmpty else { return nil }
        var line: String?
        for l in nowPlaying.lyrics where l.time <= t.elapsed { line = l.text }
        return line
    }
}

/// Sleeve scene (recovered scene type in DesktopSceneView): the record
/// slides out of its cover while playing.
private struct SleeveView: View {
    @EnvironmentObject var nowPlaying: NowPlayingService

    var body: some View {
        VStack(spacing: 16) {
            ZStack(alignment: .leading) {
                // Record sliding out from behind the sleeve.
                Circle()
                    .fill(Color(red: 0.07, green: 0.07, blue: 0.08))
                    .overlay(Circle().stroke(Color.white.opacity(0.12)))
                    .frame(width: 230, height: 230)
                    .offset(x: nowPlaying.track?.isPlaying == true ? 130 : 30)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8), value: nowPlaying.track?.isPlaying)
                Group {
                    if let img = nowPlaying.artwork {
                        Image(nsImage: img).resizable().scaledToFill()
                    } else {
                        RoundedRectangle(cornerRadius: 14).fill(nowPlaying.artworkColor)
                    }
                }
                .frame(width: 240, height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
            }
            .frame(width: 420, height: 250)

            if let t = nowPlaying.track {
                Text(t.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(t.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                if t.duration > 0 {
                    ProgressView(value: t.elapsed, total: t.duration)
                        .frame(width: 240)
                    Text("\(formatClock(t.elapsed)) / \(formatClock(t.duration))")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Words scene (recovered scene type): the current sung line large on the desktop.
private struct WordsSceneView: View {
    @EnvironmentObject var nowPlaying: NowPlayingService

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            VStack(spacing: 12) {
                if let line = currentLine {
                    Text(line)
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .shadow(color: nowPlaying.artworkColor.opacity(0.65), radius: 18)
                        .padding(.horizontal, 30)
                } else if let t = nowPlaying.track {
                    Text(t.title).font(.system(size: 30, weight: .semibold)).foregroundStyle(.primary)
                    Text(t.artist).font(.system(size: 16)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var currentLine: String? {
        guard let t = nowPlaying.track else { return nil }
        var line: String?
        for l in nowPlaying.lyrics where l.time <= t.elapsed { line = l.text }
        return line
    }
}

// MARK: - Aurora live scene (AuroraField.step decompiled; SwiftUI Canvas port)

/// Envelope/pulse state from decompiled AuroraField.step(levels:dt:):
/// per-band envelope fast-attack (dt*0.6) / slow-release (pow(0.9,dt) bass &
/// treble, pow(0.97,dt) mid), targets clamped to 1.3; a beat pulse from bass
/// excess over a slow baseline (baseline follows bass at dt*0.02,
/// excess = max(bass - baseline*1.05, 0), pulse = min(beat*0.5 +
/// pow(excess*2.4, 1.2), 1.3)), decaying pow(0.9, dt); rings spawn when the
/// pulse passes 0.3, throttled to 0.25 s (min gap 0.12 s).
@MainActor
final class AuroraModel: ObservableObject {
    @Published var bass: Float = 0
    @Published var mid: Float = 0
    @Published var treble: Float = 0
    @Published var pulse: Float = 0
    @Published var rings: [(born: Double, strength: Float)] = []

    private var baseline: Float = 0
    private var lastRing: Double = -1
    private var prevKick: Float = 0

    func step(levels: AudioLevels, dt: Float, now: Double) {
        func envelope(target: Float, current: Float, release: Float) -> Float {
            let t = min(target, 1.3)
            if t > current {
                return current + min(dt * 0.6, 1) * (t - current)
            }
            return current * pow(release, dt)
        }
        bass = envelope(target: levels.bass, current: bass, release: 0.9)
        mid = envelope(target: levels.mid, current: mid, release: 0.97)
        treble = envelope(target: levels.treble, current: treble, release: 0.9)

        baseline += min(dt * 0.02, 1) * (bass - baseline)
        let excess = max(bass - baseline * 1.05, 0)
        var pulseIn = pow(excess * 2.4, Float(1.2))
        if levels.kick > 0.3, prevKick <= 0.3 { pulseIn += levels.kick * 0.5 }
        prevKick = levels.kick
        // Stored pulse = max(new input, previous decayed by pow(0.9, dt)).
        pulse = max(min(pulseIn, 1.3), pulse * pow(0.9, dt))
        // Ring spawn: pulse over 0.3, throttled 0.25 s.
        if pulse > 0.3, now - lastRing > 0.25 {
            lastRing = now
            rings.append((born: now, strength: pulse))
        }
        rings = rings.filter { now - $0.born < 2.5 }
        objectWillChange.send()
    }
}

/// Winter painting scene (procedural approximation of the original's
/// painted NewYear backdrops): dusk sky, moon, layered ridges, lit cabin,
/// pines, falling snow reacting to the follower's pulse.
private struct WinterPaintingView: View {
    @ObservedObject var levels = LevelsFollower.shared
    @EnvironmentObject var settings: SettingsStore

    struct Variant {
        var name: String
        var skyTop: Color, skyMid: Color, skyLow: Color
        var ridgeFar: Color, ridgeNear: Color, ground: Color
        var feature: Feature
        enum Feature { case cabin, lighthouse, carousel, trees, water }
    }

    /// 25 variants named after the original's NewYear painting set.
    static let variants: [Variant] = {
        let names = ["BirchDawn", "BlackIce", "Carousel", "CityGlow", "GarlandCabin",
                     "JanuaryMorning", "LakeCabin", "LakePier", "LanternLake", "Lighthouse",
                     "LitStreet", "MidnightClouds", "MountainStation", "PaperHills", "PaperValley",
                     "PaperViaduct", "RedFarmhouse", "SleighRoad", "SpruceMist", "SunsetHouse",
                     "ValleyLights", "WindowSeat", "WinterNight", "ForestTree", "RiverVillage"]
        func featureFor(_ name: String, _ i: Int) -> Variant.Feature {
            if name.contains("Lighthouse") { return .lighthouse }
            if name.contains("Carousel") { return .carousel }
            if name.contains("Lake") || name.contains("River") { return .water }
            if name.contains("Cabin") || name.contains("Farmhouse") { return .cabin }
            let feats: [Variant.Feature] = [.cabin, .trees, .carousel, .lighthouse, .water]
            return feats[i % feats.count]
        }
        return names.enumerated().map { i, name in
            let hue = (Double(i) * 0.61803).truncatingRemainder(dividingBy: 1.0)
            return Variant(
                name: name,
                skyTop: Color(hue: hue, saturation: 0.55, brightness: 0.30),
                skyMid: Color(hue: hue + 0.06, saturation: 0.42, brightness: 0.48),
                skyLow: Color(hue: hue + 0.11, saturation: 0.55, brightness: 0.72),
                ridgeFar: Color(hue: hue, saturation: 0.28, brightness: 0.58),
                ridgeNear: Color(hue: hue, saturation: 0.34, brightness: 0.38),
                ground: Color(hue: hue, saturation: 0.14, brightness: 0.88),
                feature: featureFor(name, i))
        }
    }()

    private var variant: Variant {
        let idx = ((settings.paintingVariant % Self.variants.count) + Self.variants.count) % Self.variants.count
        return Self.variants[idx]
    }
    private var seed: Double { Double(((settings.paintingVariant % 25) + 25) % 25) * 7.3 + 3 }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
            Canvas { context, size in
                draw(context: context, size: size, now: ctx.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func ridge(_ sd: Double, _ base: Double, _ amp: Double, _ w: Double, _ h: Double) -> Path {
        var p = Path()
        let steps = 24
        for s in 0...steps {
            let fx = Double(s) / Double(steps)
            let y = base * h
                + sin(fx * 5 + sd) * amp * h * 0.4
                + sin(fx * 13 + sd * 2.7) * amp * h * 0.2
            let pt = CGPoint(x: fx * w, y: y)
            if s == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.addLine(to: CGPoint(x: w, y: h))
        p.addLine(to: CGPoint(x: 0, y: h))
        p.closeSubpath()
        return p
    }

    private func draw(context: GraphicsContext, size: CGSize, now: Double) {
        var context = context
        let w = Double(size.width), h = Double(size.height)
        let v = variant
        context.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .linearGradient(Gradient(colors: [v.skyTop, v.skyMid, v.skyLow]),
                                           startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: h * 0.75)))
        // Stars + moon/sun glow.
        for i in 0..<90 {
            let sx = fract(sin(Double(i) * 12.9898 + seed) * 43758.5453) * w
            let sy = h * (0.35 + 0.6 * fract(sin(Double(i) * 78.233 + seed) * 12543.21))
            let tw = 0.3 + 0.7 * abs(sin(now * (1 + Double(i % 5) * 0.4) + Double(i)))
            context.fill(Path(ellipseIn: CGRect(x: sx, y: sy, width: 2.4, height: 2.4)),
                         with: .color(.white.opacity(0.25 + 0.55 * tw * Double(0.4 + levels.output.treble))))
        }
        let moon = CGPoint(x: w * (0.24 + 0.05 * fmod(seed, 7.0)), y: h * 0.18)
        context.fill(Path(ellipseIn: CGRect(x: moon.x - 52, y: moon.y - 52, width: 104, height: 104)),
                     with: .color(.white.opacity(0.10 + 0.10 * Double(levels.output.treble))))
        context.fill(Path(ellipseIn: CGRect(x: moon.x - 21, y: moon.y - 21, width: 42, height: 42)),
                     with: .color(.white.opacity(0.92)))

        context.fill(ridge(seed * 0.7, 0.42, 0.10, w, h), with: .color(v.ridgeFar))
        context.fill(ridge(seed * 1.9, 0.56, 0.12, w, h), with: .color(v.ridgeNear))
        context.fill(ridge(seed * 3.1, 0.72, 0.07, w, h), with: .color(v.ground))

        // Feature scene element.
        switch v.feature {
        case .cabin:
            drawCabin(context: &context, w: w, h: h)
            drawPines(context: &context, w: w, h: h, count: 5)
        case .lighthouse:
            drawLighthouse(context: &context, w: w, h: h, now: now)
            drawPines(context: &context, w: w, h: h, count: 3)
        case .carousel:
            drawCarousel(context: &context, w: w, h: h, now: now)
        case .trees:
            drawPines(context: &context, w: w, h: h, count: 9)
        case .water:
            drawWater(context: &context, w: w, h: h, now: now, moon: moon)
        }

        // Falling snow (drift grows with mid band + pulse gust).
        let gust = Double(levels.output.mid) * 0.5 + Double(levels.output.kick) * 0.4
        for i in 0..<130 {
            let sd = Double(i)
            let speed = 0.02 + fract(sin(sd * 12.9898 + seed) * 43758.5453) * 0.05
            let fx = fract(sin(sd * 78.233 + seed) * 12543.21 + now * 0.004 * gust)
            var fy = fract(sin(sd * 3.7 + seed) * 24634.63 + now * speed)
            fy = 1 - fy
            let r = 1 + fract(sin(sd * 5.3 + seed) * 9876.5) * 2.6
            let x = fx * w + sin(now * 0.8 + sd) * (4 + gust * 22)
            let y = fy * h
            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r * 2, height: r * 2)),
                         with: .color(.white.opacity(0.5 + 0.4 * fract(sin(sd + seed) * 999.0))))
        }
    }

    private func drawCabin(context: inout GraphicsContext, w: Double, h: Double) {
        let cx = w * 0.30, cy = h * 0.80, cw = w * 0.16, chh = h * 0.11
        context.fill(Path(CGRect(x: cx - cw / 2, y: cy - chh, width: cw, height: chh)),
                     with: .color(Color(red: 0.16, green: 0.10, blue: 0.08)))
        var roof = Path()
        roof.move(to: CGPoint(x: cx - cw * 0.62, y: cy - chh))
        roof.addLine(to: CGPoint(x: cx, y: cy - chh * 1.55))
        roof.addLine(to: CGPoint(x: cx + cw * 0.62, y: cy - chh))
        roof.closeSubpath()
        context.fill(roof, with: .color(Color(red: 0.75, green: 0.78, blue: 0.88)))
        let glow = 0.75 + 0.25 * Double(levels.output.heardNorm)
        for i in 0..<3 {
            let wx = cx - cw * 0.32 + Double(i) * cw * 0.28
            context.fill(Path(CGRect(x: wx, y: cy - chh * 0.72, width: cw * 0.14, height: chh * 0.34)),
                         with: .color(Color(red: 1.0, green: 0.72, blue: 0.35).opacity(glow)))
        }
    }

    private func drawLighthouse(context: inout GraphicsContext, w: Double, h: Double, now: Double) {
        let bx = w * 0.68, baseY = h * 0.74, towerH = h * 0.30, tw = w * 0.035
        var body = Path()
        body.move(to: CGPoint(x: bx - tw, y: baseY))
        body.addLine(to: CGPoint(x: bx - tw * 0.62, y: baseY - towerH))
        body.addLine(to: CGPoint(x: bx + tw * 0.62, y: baseY - towerH))
        body.addLine(to: CGPoint(x: bx + tw, y: baseY))
        body.closeSubpath()
        context.fill(body, with: .color(Color(red: 0.82, green: 0.82, blue: 0.86)))
        // Red bands.
        for i in 0..<2 {
            let y0 = baseY - towerH * (0.30 + Double(i) * 0.32)
            context.fill(Path(CGRect(x: bx - tw * 0.86, y: y0, width: tw * 1.72, height: towerH * 0.14)),
                         with: .color(Color(red: 0.72, green: 0.18, blue: 0.16)))
        }
        // Rotating beam (speed/brightness follow pulse).
        let lampY = baseY - towerH - h * 0.015
        let beamLen = w * (0.22 + 0.12 * Double(levels.output.kick))
        let ang = now * (0.5 + Double(levels.output.bass))
        var beam = Path()
        beam.move(to: CGPoint(x: bx, y: lampY))
        beam.addLine(to: CGPoint(x: bx + cos(ang) * beamLen, y: lampY + sin(ang) * beamLen * 0.18))
        beam.addLine(to: CGPoint(x: bx + cos(ang) * beamLen, y: lampY + sin(ang) * beamLen * 0.18 + h * 0.03))
        beam.closeSubpath()
        context.fill(beam, with: .color(Color(red: 1.0, green: 0.9, blue: 0.6).opacity(0.20 + 0.25 * Double(levels.output.heardNorm))))
        context.fill(Path(ellipseIn: CGRect(x: bx - 7, y: lampY - 7, width: 14, height: 14)),
                     with: .color(Color(red: 1.0, green: 0.85, blue: 0.45)))
    }

    private func drawCarousel(context: inout GraphicsContext, w: Double, h: Double, now: Double) {
        let cx = w * 0.5, cy = h * 0.58, R = h * 0.17
        // Canopy + rim.
        context.fill(Path(ellipseIn: CGRect(x: cx - R, y: cy - R, width: R * 2, height: R * 2)),
                     with: .color(Color(red: 0.55, green: 0.16, blue: 0.28).opacity(0.9)))
        context.stroke(Path(ellipseIn: CGRect(x: cx - R, y: cy - R, width: R * 2, height: R * 2)),
                       with: .color(Color(red: 1.0, green: 0.85, blue: 0.5)), lineWidth: 3)
        // Spokes + bulbs rotating slowly (faster with bass).
        let rot = now * (0.25 + Double(levels.output.bass) * 0.5)
        for i in 0..<8 {
            let a = rot + Double(i) * Double.pi / 4
            let x = cx + cos(a) * R, y = cy + sin(a) * R
            context.stroke(Path { p in p.move(to: CGPoint(x: cx, y: cy)); p.addLine(to: CGPoint(x: x, y: y)) },
                           with: .color(Color.white.opacity(0.5)), lineWidth: 2)
            let tw = 0.5 + 0.5 * sin(now * 4 + Double(i) * 1.7)
            context.fill(Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10)),
                         with: .color(Color(red: 1.0, green: 0.8, blue: 0.4).opacity(0.35 + 0.65 * tw * Double(0.4 + levels.output.treble))))
        }
        context.fill(Path(ellipseIn: CGRect(x: cx - 8, y: cy - 8, width: 16, height: 16)),
                     with: .color(Color(red: 1.0, green: 0.85, blue: 0.5)))
        // Pole.
        context.fill(Path(CGRect(x: cx - 3, y: cy, width: 6, height: h * 0.22)),
                     with: .color(Color(red: 0.3, green: 0.24, blue: 0.2)))
    }

    private func drawWater(context: inout GraphicsContext, w: Double, h: Double, now: Double, moon: CGPoint) {
        // Moonlight reflection path shimmering with treble/pulse.
        for row in 0..<14 {
            let fy = 0.74 + Double(row) * 0.018
            let segW = w * (0.05 + 0.16 * Double(row) / 14.0)
            let off = sin(now * (1.5 + Double(row) * 0.2) + Double(row) * 1.7) * w * 0.02
            let alpha = (0.5 + 0.5 * sin(now * 3 + Double(row) * 2.3)) * (0.25 + 0.5 * Double(levels.output.treble + levels.output.kick))
            context.fill(Path(CGRect(x: moon.x - segW / 2 + off, y: h * fy, width: segW, height: 2.5)),
                         with: .color(.white.opacity(alpha)))
        }
    }

    private func drawPines(context: inout GraphicsContext, w: Double, h: Double, count: Int) {
        for i in 0..<count {
            let fx = 0.06 + (0.88 / Double(max(count - 1, 1))) * Double(i) + 0.02 * sin(Double(i) * 7.3 + seed)
            let baseY = h * (0.74 + 0.02 * Double(i % 3))
            let th = h * (0.16 + 0.03 * Double(i % 3))
            drawPine(context: &context, x: w * fx, baseY: baseY, height: th)
        }
    }

    private func drawPine(context: inout GraphicsContext, x: Double, baseY: Double, height: Double) {
        let tiers = 3
        for t in 0..<tiers {
            let tw = height * 0.42 * (1 - Double(t) * 0.22)
            let ty = baseY - height * (0.35 + Double(t) * 0.28)
            var p = Path()
            p.move(to: CGPoint(x: x, y: ty - height * 0.3))
            p.addLine(to: CGPoint(x: x - tw / 2, y: ty))
            p.addLine(to: CGPoint(x: x + tw / 2, y: ty))
            p.closeSubpath()
            context.fill(p, with: .color(Color(red: 0.08, green: 0.16, blue: 0.13)))
        }
    }

    private func fract(_ x: Double) -> Double { x - floor(x) }
}

// MARK: - Voxel scene
//
// All LiveScene.step decompiles share AuroraField's envelope pattern
// (attack dt*0.6, release pow(0.9..0.97, dt), clamp 1.3, beat pulse from
// bass excess over a slow baseline) with scene-specific constants:
// Silk (512-wide folds, 6.0), Tide (80/40 wave scales, 0.22/0.24/0.15),
// InkBloom (4096-buffer blobs, 2.6 pulse gain), Voxel (0.55/0.025).
// Renderers below are Canvas approximations driven by that shared envelope.

enum LiveKind { case voxel }

private struct LiveSceneView: View {
    var kind: LiveKind
    @ObservedObject var levels = LevelsFollower.shared
    @ObservedObject var model = AuroraModel()
    @EnvironmentObject var nowPlaying: NowPlayingService

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
            Canvas { context, size in draw(context: context, size: size, now: ctx.date.timeIntervalSinceReferenceDate) }
        }
        .task {
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 33_000_000)
                let nowDate = Date()
                let dt = Float(min(max(nowDate.timeIntervalSince(last), 0.001), 0.1))
                last = nowDate
                var lv = levels.output
                if nowPlaying.track?.isPlaying != true {
                    lv = AudioLevels(bass: max(lv.bass, 0.35), mid: max(lv.mid, 0.3),
                                     treble: max(lv.treble, 0.25), kick: lv.kick, heard: lv.heard)
                }
                model.step(levels: lv, dt: dt, now: nowDate.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func draw(context: GraphicsContext, size: CGSize, now: Double) {
        switch kind {
        case .voxel: var c = context; drawVoxel(context: &c, size: size, now: now)
        }
    }

    private func drawVoxel(context: inout GraphicsContext, size: CGSize, now: Double) {
        context.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .linearGradient(Gradient(colors: [Color(red: 0.03, green: 0.03, blue: 0.10), Color.black]),
                                           startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
        // Isometric voxel columns; heights from a pseudo-random field
        // modulated by bass/pulse (VoxelField.step pattern).
        let cols = 16, rows = 10
        let cw = size.width / CGFloat(cols)
        let ch = cw * 0.5
        for r in 0..<rows {
            for c in 0..<cols {
                let seed = Double(c * 31 + r * 57)
                let field = fract(sin(seed) * 43758.5453)
                let centreBoost = exp(-pow(Double(c - cols / 2) / 5.0, 2)) * Double(model.pulse)
                let hgt = (0.15 + field * 0.5) * (0.6 + Double(model.bass)) + centreBoost * 1.6
                    + 0.08 * sin(now * 2 + Double(c) * 0.7 + Double(r) * 0.4)
                let ox = CGFloat(c) * cw + (r % 2 == 0 ? 0 : cw * 0.5)
                let oy = size.height * 0.32 + CGFloat(r) * ch * 0.62
                let topY = oy - CGFloat(max(hgt, 0.05)) * ch * 2.2
                let accent = nowPlaying.artworkColor
                drawCube(context: &context, x: ox, topY: topY, w: cw * 0.92, h: ch,
                         top: accent.opacity(0.35 + 0.4 * Double(model.treble)),
                         left: accent.opacity(0.18 + 0.3 * Double(model.mid)),
                         right: accent.opacity(0.1 + 0.2 * Double(model.bass)))
            }
        }
    }

    private func drawCube(context: inout GraphicsContext, x: CGFloat, topY: CGFloat, w: CGFloat, h: CGFloat,
                          top: Color, left: Color, right: Color) {
        let hw = w / 2
        var topP = Path()
        topP.move(to: CGPoint(x: x + hw, y: topY))
        topP.addLine(to: CGPoint(x: x + w, y: topY + h / 2))
        topP.addLine(to: CGPoint(x: x + hw, y: topY + h))
        topP.addLine(to: CGPoint(x: x, y: topY + h / 2))
        topP.closeSubpath()
        context.fill(topP, with: .color(top))
        var lp = Path()
        lp.move(to: CGPoint(x: x, y: topY + h / 2))
        lp.addLine(to: CGPoint(x: x + hw, y: topY + h))
        lp.addLine(to: CGPoint(x: x + hw, y: topY + h + h * 1.4))
        lp.addLine(to: CGPoint(x: x, y: topY + h / 2 + h * 1.4))
        lp.closeSubpath()
        context.fill(lp, with: .color(left))
        var rp = Path()
        rp.move(to: CGPoint(x: x + hw, y: topY + h))
        rp.addLine(to: CGPoint(x: x + w, y: topY + h / 2))
        rp.addLine(to: CGPoint(x: x + w, y: topY + h / 2 + h * 1.4))
        rp.addLine(to: CGPoint(x: x + hw, y: topY + h + h * 1.4))
        rp.closeSubpath()
        context.fill(rp, with: .color(right))
    }

    private func highlight(context: GraphicsContext, size: CGSize, now: Double) {
        // Beat rings shared pattern (pulse > 0.3 spawns, in AuroraField terms).
        for ring in model.rings {
            let age = now - ring.born
            guard age >= 0, age < 2.5 else { continue }
            let radius = age * 160
            let alpha = max(0, 1 - age / 2.5) * Double(ring.strength)
            context.stroke(Path(ellipseIn: CGRect(x: size.width / 2 - radius, y: size.height * 0.45 - radius,
                                                  width: radius * 2, height: radius * 2)),
                           with: .color(nowPlaying.artworkColor.opacity(alpha * 0.5)), lineWidth: 2.5)
        }
    }

    private func fract(_ x: Double) -> Double { x - floor(x) }
}

// MARK: - Beat glow rim (toggle window; pulses while playing)

@MainActor
final class GlowController {
    private var window: NSPanel?
    weak var nowPlaying: NowPlayingService?

    func attach(nowPlaying: NowPlayingService) {
        self.nowPlaying = nowPlaying
        apply()
    }

    func apply() {
        guard SettingsStore.shared.beatGlow, let nowPlaying else {
            window?.orderOut(nil); window = nil; return
        }
        let screen = preferredScreen()
        if window == nil {
            let panel = NSPanel(contentRect: screen.frame,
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
        let hosting = NSHostingView(rootView: GlowView().environmentObject(nowPlaying))
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.orderFrontRegardless()
    }
}

private struct GlowView: View {
    @EnvironmentObject var nowPlaying: NowPlayingService
    @ObservedObject var levels = LevelsFollower.shared

    var body: some View {
        // Intensity from the decompiled follower's heard normalisation
        // (clamp((maxBand - 0.03) / 0.15)) plus the smoothed kick transient.
        let playing = nowPlaying.track?.isPlaying == true
        let intensity = playing ? Double(0.15 + 0.55 * levels.output.heardNorm + 0.25 * levels.output.kick) : 0.12
        Rectangle()
            .stroke(nowPlaying.artworkColor.opacity(min(intensity, 0.9)), lineWidth: 7)
            .padding(3)
            .shadow(color: nowPlaying.artworkColor.opacity(min(intensity, 0.9)), radius: 16)
    }
}

// MARK: - Lock-screen preview (preview only; cannot replace the real login screen)

@MainActor
final class LockPreviewController {
    private var window: NSPanel?
    weak var nowPlaying: NowPlayingService?

    func attach(nowPlaying: NowPlayingService) { self.nowPlaying = nowPlaying }

    func show() {
        guard let nowPlaying else { return }
        let screen = preferredScreen()
        if window == nil {
            let panel = NSPanel(contentRect: screen.frame,
                                styleMask: [.nonactivatingPanel, .borderless],
                                backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
            window = panel
        }
        guard let window else { return }
        let view = LockPreviewView { [weak self] in self?.window?.orderOut(nil) }
            .environmentObject(nowPlaying)
        let hosting = NSHostingView(rootView: view)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.orderFrontRegardless()
        window.makeKey()
    }
}

private struct LockPreviewView: View {
    var onClose: () -> Void
    @EnvironmentObject var nowPlaying: NowPlayingService

    var body: some View {
        ZStack {
            (nowPlaying.artworkColor).opacity(0.55)
            Rectangle().fill(.ultraThinMaterial)
            VStack(spacing: 18) {
                TimelineView(.periodic(from: .now, by: 20)) { _ in
                    Text(Date(), format: .dateTime.hour().minute())
                        .font(.system(size: 92, weight: .thin))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 12)
                }
                Text(Date(), format: .dateTime.weekday(.wide).month().day())
                    .font(.system(size: 17)).foregroundStyle(.white.opacity(0.85))

                if let t = nowPlaying.track {
                    HStack(spacing: 14) {
                        Group {
                            if let img = nowPlaying.artwork {
                                Image(nsImage: img).resizable().scaledToFill()
                            } else {
                                RoundedRectangle(cornerRadius: 12).fill(nowPlaying.artworkColor)
                            }
                        }
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 12))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                            Text(t.artist).font(.system(size: 13)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                        }
                        Spacer()
                        Button { nowPlaying.togglePlayPause() } label: {
                            Image(systemName: t.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 20))
                        }.buttonStyle(.plain).foregroundStyle(.white)
                        Button { nowPlaying.next() } label: {
                            Image(systemName: "forward.fill").font(.system(size: 15))
                        }.buttonStyle(.plain).foregroundStyle(.white)
                    }
                    .padding(16)
                    .liquidGlass(enabled: true, shape: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .frame(width: 420)
                }

                Button("Done (preview only — this does not replace the real lock screen)") { onClose() }
                    .buttonStyle(.bordered)
                    .padding(.top, 6)
            }
        }
        .onTapGesture { onClose() }
    }
}

// MARK: - Settings

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    weak var lockPreview: LockPreviewController?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "Needle Replica — Settings"
            w.isReleasedWhenClosed = false
            window = w
        }
        guard let window else { return }
        window.contentView = NSHostingView(rootView: SettingsView(lockPreview: lockPreview))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Stand-in for @State (SwiftUIMacros plugin is unavailable without full Xcode).
final class LaunchAtLoginModel: ObservableObject {
    @Published var value = SMAppService.mainApp.status == .enabled {
        didSet {
            guard !reverting else { return }
            do {
                if value { try SMAppService.mainApp.register() }
                else { try SMAppService.mainApp.unregister() }
            } catch {
                reverting = true
                value = SMAppService.mainApp.status == .enabled
                reverting = false
            }
        }
    }
    private var reverting = false
}

struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @ObservedObject var calendar = CalendarService()
    @ObservedObject var launchModel = LaunchAtLoginModel()
    @ObservedObject var tap = AudioTapService.shared
    @ObservedObject var buddy = KeyBuddyService.shared
    @ObservedObject var wallpapers = WallpaperStore.shared
    @ObservedObject var perms = PermissionsModel()
    var lockPreview: LockPreviewController?

    var body: some View {
        Form {
            Section("Island") {
                Picker("Shape", selection: $settings.islandMode) {
                    ForEach(IslandMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Screen", selection: $settings.screenChoice) {
                    Text("Automatic (notch screen)").tag("automatic")
                    ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { i, s in
                        Text(s.localizedName).tag(String(i))
                    }
                }
                Toggle("Expand on hover", isOn: $settings.expandOnHover)
                Toggle("Liquid Glass surfaces (macOS 26+)", isOn: $settings.liquidGlass)
                Toggle("Collapse to bare notch when paused", isOn: $settings.collapseWhenPaused)
            }
            Section("Pages") {
                Toggle("Lyrics page", isOn: $settings.showLyrics)
                Picker("Lyrics style", selection: $settings.lyricsStyle) {
                    ForEach(LyricsStyleSetting.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("Weather page", isOn: $settings.showWeather)
                Toggle("Calendar page", isOn: $settings.showCalendar)
            }
            Section("Playback") {
                Toggle("Demo track when nothing is playing", isOn: $settings.demoFallback)
                Toggle("Real audio levels (Screen Recording)", isOn: $settings.realAudio)
                    .onChange(of: settings.realAudio) { on in
                        if on { tap.resetAfterToggle() }
                    }
                Text(tap.state.label)
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                Button("Allow Calendar Access") { calendar.requestAccess() }
            }
            Section("Desktop & screen") {
                Picker("Desktop artwork", selection: $settings.desktopStyle) {
                    ForEach(DesktopStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Painting variant", selection: $settings.paintingVariant) {
                    ForEach(Array(WinterPaintingView.variants.enumerated()), id: \.offset) { i, v in
                        Text(v.name).tag(i)
                    }
                }
                Toggle("Beat glow rim (pulses while playing)", isOn: $settings.beatGlow)
                Button("Preview lock screen") { lockPreview?.show() }
            }
            Section("Michael the keycap") {
                Toggle("Key sounds + buddy", isOn: $settings.keySoundsEnabled)
                    .onChange(of: settings.keySoundsEnabled) { on in
                        buddy.profile = KeySoundProfile(rawValue: settings.keySoundProfile) ?? .office
                        buddy.setEnabled(on)
                    }
                Picker("Sound", selection: $settings.keySoundProfile) {
                    ForEach(KeySoundProfile.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                }
                .onChange(of: settings.keySoundProfile) { raw in
                    buddy.reloadProfile(KeySoundProfile(rawValue: raw) ?? .office)
                }
                Text(buddy.statusText).font(.system(size: 10)).foregroundStyle(.secondary)
                Text("Sounds are synthesized on-device. The key listener needs Accessibility permission (Privacy & Security → Accessibility).")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Section("Wallpapers (generated locally)") {
                if wallpapers.generating {
                    ProgressView("Generating wallpapers…")
                } else if wallpapers.wallpapers.isEmpty {
                    Button("Generate wallpaper pack") { wallpapers.loadOrGenerate() }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], spacing: 10) {
                        ForEach(wallpapers.wallpapers, id: \.self) { url in
                            VStack(spacing: 4) {
                                if let thumb = wallpapers.thumbnailsByName[url.lastPathComponent] {
                                    Image(nsImage: thumb)
                                        .resizable().scaledToFill()
                                        .frame(width: 130, height: 73)
                                        .clipped().cornerRadius(6)
                                }
                                Button(url.deletingPathExtension().lastPathComponent) {
                                    wallpapers.apply(url)
                                }
                                .buttonStyle(.link).controlSize(.small)
                            }
                        }
                    }
                    if let applied = wallpapers.appliedName {
                        Text("Applied: \(applied)").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }
            .onAppear { wallpapers.loadOrGenerate() }
            Section("Display & shortcuts") {
                Toggle("Keep screen awake (while enabled)", isOn: $settings.screenKeeper)
                    .onChange(of: settings.screenKeeper) { on in ScreenKeeper.shared.set(on) }
                Toggle("Option+Command+Space toggles island", isOn: $settings.hotkeyEnabled)
                    .onChange(of: settings.hotkeyEnabled) { on in HotkeyService.shared.setEnabled(on) }
                    .help("Needs Accessibility permission")
            }
            Section("Permissions") {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                    GridRow { Text("Location"); Text(perms.location).foregroundStyle(.secondary) }
                    GridRow { Text("Camera"); Text(perms.camera).foregroundStyle(.secondary) }
                    GridRow { Text("Calendar"); Text(perms.calendar).foregroundStyle(.secondary) }
                    GridRow { Text("Bluetooth"); Text(perms.bluetooth).foregroundStyle(.secondary) }
                    GridRow { Text("Screen Recording"); Text(perms.screenRecording).foregroundStyle(.secondary) }
                    GridRow { Text("Accessibility"); Text(perms.accessibility).foregroundStyle(.secondary) }
                    GridRow { Text("Notifications"); Text(perms.notifications).foregroundStyle(.secondary) }
                }
                HStack {
                    Button("Refresh") { perms.refresh() }
                    Button("Open Privacy & Security") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
                    }
                }
                .font(.system(size: 11))
            }
            .onAppear { perms.refresh() }
            Section("General") {
                Toggle("Launch at login", isOn: $launchModel.value)
            }
            Section {
                Text("Clean-room clone built from REA-static analysis of the shipped app. Not affiliated with Needle. Permissions: macOS asks once per app (Spotify/Music automation, Calendar, Location).")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 460)
    }
}
