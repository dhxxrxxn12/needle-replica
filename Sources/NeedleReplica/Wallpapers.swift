import SwiftUI
import AppKit
import Combine

/// Locally generated wallpaper pack (12 procedural landscapes in the spirit
/// of the original's painted-wallpaper feature; generated on-device with
/// CoreGraphics, no third-party images bundled or downloaded).
@MainActor
final class WallpaperStore: ObservableObject {
    static let shared = WallpaperStore()
    @Published var wallpapers: [URL] = []
    @Published var thumbnails: [UUID: NSImage] = [:]
    @Published var generating = false
    @Published var appliedName: String?

    struct Palette {
        var name: String
        var skyTop: NSColor, skyMid: NSColor, skyLow: NSColor
        var ridgeFar: NSColor, ridgeNear: NSColor, ground: NSColor
        var celestial: String   // "moon" | "sun"
    }

    static let palettes: [Palette] = [
        Palette(name: "Dusk Ridge", skyTop: NSColor(red: 0.10, green: 0.14, blue: 0.34, alpha: 1), skyMid: NSColor(red: 0.36, green: 0.30, blue: 0.47, alpha: 1), skyLow: NSColor(red: 0.88, green: 0.56, blue: 0.36, alpha: 1), ridgeFar: NSColor(red: 0.46, green: 0.50, blue: 0.68, alpha: 1), ridgeNear: NSColor(red: 0.29, green: 0.33, blue: 0.53, alpha: 1), ground: NSColor(red: 0.83, green: 0.87, blue: 0.95, alpha: 1), celestial: "moon"),
        Palette(name: "Rose Dawn", skyTop: NSColor(red: 0.20, green: 0.16, blue: 0.38, alpha: 1), skyMid: NSColor(red: 0.62, green: 0.34, blue: 0.42, alpha: 1), skyLow: NSColor(red: 0.98, green: 0.62, blue: 0.42, alpha: 1), ridgeFar: NSColor(red: 0.55, green: 0.36, blue: 0.48, alpha: 1), ridgeNear: NSColor(red: 0.33, green: 0.24, blue: 0.40, alpha: 1), ground: NSColor(red: 0.78, green: 0.66, blue: 0.66, alpha: 1), celestial: "sun"),
        Palette(name: "Teal Night", skyTop: NSColor(red: 0.02, green: 0.10, blue: 0.18, alpha: 1), skyMid: NSColor(red: 0.05, green: 0.24, blue: 0.32, alpha: 1), skyLow: NSColor(red: 0.12, green: 0.38, blue: 0.42, alpha: 1), ridgeFar: NSColor(red: 0.10, green: 0.30, blue: 0.38, alpha: 1), ridgeNear: NSColor(red: 0.06, green: 0.20, blue: 0.28, alpha: 1), ground: NSColor(red: 0.55, green: 0.72, blue: 0.76, alpha: 1), celestial: "moon"),
        Palette(name: "Amber Field", skyTop: NSColor(red: 0.16, green: 0.20, blue: 0.42, alpha: 1), skyMid: NSColor(red: 0.72, green: 0.45, blue: 0.35, alpha: 1), skyLow: NSColor(red: 0.98, green: 0.72, blue: 0.38, alpha: 1), ridgeFar: NSColor(red: 0.62, green: 0.42, blue: 0.34, alpha: 1), ridgeNear: NSColor(red: 0.40, green: 0.28, blue: 0.28, alpha: 1), ground: NSColor(red: 0.92, green: 0.78, blue: 0.55, alpha: 1), celestial: "sun"),
        Palette(name: "Violet Peaks", skyTop: NSColor(red: 0.12, green: 0.08, blue: 0.28, alpha: 1), skyMid: NSColor(red: 0.32, green: 0.22, blue: 0.50, alpha: 1), skyLow: NSColor(red: 0.58, green: 0.42, blue: 0.62, alpha: 1), ridgeFar: NSColor(red: 0.44, green: 0.34, blue: 0.60, alpha: 1), ridgeNear: NSColor(red: 0.26, green: 0.20, blue: 0.42, alpha: 1), ground: NSColor(red: 0.72, green: 0.68, blue: 0.82, alpha: 1), celestial: "moon")
    ]

    private var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NeedleReplica/Wallpapers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func loadOrGenerate() {
        let existing = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        if existing.count >= 5 {
            wallpapers = existing
            loadThumbnails()
            return
        }
        guard !generating else { return }
        generating = true
        let targetDir = dir
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var urls: [URL] = []
            for (i, pal) in Self.palettes.enumerated() {
                let url = targetDir.appendingPathComponent("wp-\(i)-\(pal.name.replacingOccurrences(of: " ", with: "-")).png")
                if !FileManager.default.fileExists(atPath: url.path) {
                    if let img = Self.render(palette: pal, seed: Double(i + 1), size: NSSize(width: 1920, height: 1080)),
                       let data = img.tiffRepresentation,
                       let rep = NSBitmapImageRep(data: data),
                       let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: url)
                    }
                }
                urls.append(url)
            }
            // Second set of seeds for variety (12 total).
            for (i, pal) in Self.palettes.enumerated() {
                let url = targetDir.appendingPathComponent("wp-\(i + 5)-\(pal.name.replacingOccurrences(of: " ", with: "-"))-II.png")
                if !FileManager.default.fileExists(atPath: url.path) {
                    if let img = Self.render(palette: pal, seed: Double(i + 11), size: NSSize(width: 1920, height: 1080)),
                       let data = img.tiffRepresentation,
                       let rep = NSBitmapImageRep(data: data),
                       let png = rep.representation(using: .png, properties: [:]) {
                        try? png.write(to: url)
                    }
                }
                urls.append(url)
            }
            Task { @MainActor in
                self?.wallpapers = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
                self?.generating = false
                self?.loadThumbnails()
            }
        }
    }

    private func loadThumbnails() {
        for url in wallpapers {
            if let img = NSImage(contentsOf: url) {
                let thumb = NSImage(size: NSSize(width: 160, height: 90))
                thumb.lockFocus()
                img.draw(in: NSRect(x: 0, y: 0, width: 160, height: 90),
                         from: NSRect(origin: .zero, size: img.size), operation: .copy, fraction: 1)
                thumb.unlockFocus()
                thumbnails[UUID(uuidString: url.lastPathComponent) ?? UUID()] = thumb
                // Key by file URL via a stable mapping below instead:
                thumbnailsByName[url.lastPathComponent] = thumb
            }
        }
    }

    @Published var thumbnailsByName: [String: NSImage] = [:]

    func apply(_ url: URL) {
        guard let screen = NSScreen.main else { return }
        try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
        appliedName = url.deletingPathExtension().lastPathComponent
    }

    nonisolated private static func render(palette: Palette, seed: Double, size: NSSize) -> NSImage? {
        let img = NSImage(size: size)
        img.lockFocus()
        guard let ctx = NSGraphicsContext.current?.cgContext else { img.unlockFocus(); return nil }
        let w = Double(size.width), h = Double(size.height)
        // Sky gradient.
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [palette.skyTop.cgColor, palette.skyMid.cgColor, palette.skyLow.cgColor] as CFArray,
                              locations: [0, 0.55, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.25), options: [])
        // Celestial body.
        let cx = w * (0.22 + 0.13 * fmod(seed * 0.37, 0.6))
        let cy = h * (0.62 + 0.1 * fmod(seed * 0.53, 0.4))
        let r = h * 0.045
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - r * 2.4, y: cy - r * 2.4, width: r * 4.8, height: r * 4.8))
        ctx.setFillColor((palette.celestial == "sun" ? NSColor(red: 1, green: 0.85, blue: 0.6, alpha: 1) : NSColor.white).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
        // Stars (night palettes).
        if palette.celestial == "moon" {
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.7).cgColor)
            for i in 0..<140 {
                let sx = fract(sin(Double(i) * 12.9898 + seed) * 43758.5453) * w
                let sy = h * (0.45 + 0.55 * fract(sin(Double(i) * 78.233 + seed) * 12543.21))
                ctx.fillEllipse(in: CGRect(x: sx, y: sy, width: 2, height: 2))
            }
        }
        // Ridges.
        func ridgePath(_ base: Double, _ amp: Double, _ sd: Double) -> CGPath {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 0, y: 0))
            let steps = 28
            for s in 0...steps {
                let fx = Double(s) / Double(steps)
                let y = base + sin(fx * 5 + sd) * amp + sin(fx * 13 + sd * 2.7) * amp * 0.4
                p.addLine(to: CGPoint(x: fx * w, y: y * h))
            }
            p.addLine(to: CGPoint(x: w, y: 0))
            p.closeSubpath()
            return p
        }
        ctx.setFillColor(palette.ridgeFar.cgColor); ctx.addPath(ridgePath(0.34, 0.07, seed)); ctx.fillPath()
        ctx.setFillColor(palette.ridgeNear.cgColor); ctx.addPath(ridgePath(0.22, 0.08, seed * 2.3)); ctx.fillPath()
        ctx.setFillColor(palette.ground.cgColor); ctx.addPath(ridgePath(0.10, 0.04, seed * 4.1)); ctx.fillPath()
        img.unlockFocus()
        return img
    }

    nonisolated private static func fract(_ x: Double) -> Double { x - floor(x) }
}
