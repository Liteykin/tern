import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Builds Tern's macOS app icon (`.icns`) and README preview PNG from `Sources/Tern/Resources/AppIcon.png`,
/// applying Apple HIG squircle proportions, subtle glass inner rim, and Dock drop shadow.
enum AppIcon {
    private static let master = URL(filePath: "Sources/Tern/Resources/AppIcon.png")

    /// Writes a full 10-slot Retina `.icns` (`16x16` through `512x512@2x` = 1024 px) via Apple's `iconutil`.
    static func write(to file: URL) throws {
        let artwork = loadMaster()
        let tempDir = FileManager.default.temporaryDirectory.appending(path: "tern-icon-\(UUID().uuidString).iconset")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let slots: [(name: String, pixels: Int)] = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024),
        ]
        var rendered: [Int: CGImage] = [:]
        for slot in slots {
            let image: CGImage
            if let existing = rendered[slot.pixels] {
                image = existing
            } else if let created = render(slot.pixels, artwork: artwork) {
                rendered[slot.pixels] = created
                image = created
            } else {
                throw Failure("The \(slot.pixels) px icon image could not be rendered.")
            }
            try writePNG(image, to: tempDir.appending(path: slot.name))
        }

        let proc = Process()
        proc.executableURL = URL(filePath: "/usr/bin/iconutil")
        proc.arguments = ["--convert", "icns", tempDir.path, "--output", file.path]
        let err = Pipe()
        proc.standardError = err
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure("iconutil failed: \(msg)")
        }
    }

    /// Writes the masked transparent squircle PNG used in `docs/images/icon.png`.
    static func writePreview(to file: URL, size: Int = 512) throws {
        guard let image = render(size, artwork: loadMaster()) else {
            throw Failure("The icon preview could not be rendered.")
        }
        try writePNG(image, to: file)
    }

    private static func writePNG(_ image: CGImage, to file: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure("PNG destination could not be created for \(file.lastPathComponent).")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw Failure("PNG could not be written to \(file.lastPathComponent).")
        }
    }

    private static func loadMaster() -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(master as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func render(_ size: Int, artwork: CGImage?) -> CGImage? {
        let canvas = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let canvas, let context = NSGraphicsContext(bitmapImageRep: canvas) else { return nil }
        NSGraphicsContext.current = context
        let cg = context.cgContext
        cg.interpolationQuality = .high
        cg.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

        let tileRect = NSRect(x: 100, y: 100, width: 824, height: 824)
        let tile = NSBezierPath(roundedRect: tileRect, xRadius: 186, yRadius: 186)

        // Authentic macOS Dock drop shadow beneath the squircle tile (inset 2pt so anti-aliased fill never fringes edges).
        cg.saveGState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = 28
        shadow.shadowOffset = NSSize(width: 0, height: -14)
        shadow.set()
        NSColor(white: 0.1, alpha: 1).setFill()
        NSBezierPath(roundedRect: tileRect.insetBy(dx: 2, dy: 2), xRadius: 184, yRadius: 184).fill()
        cg.restoreGState()

        cg.saveGState()
        tile.addClip()
        if let artwork {
            cg.draw(artwork, in: tileRect)
        } else {
            drawFallback(in: tile)
        }
        // Subtle Apple Liquid Glass inner specular highlight along the squircle edge.
        let rim = NSBezierPath(roundedRect: tileRect.insetBy(dx: 2, dy: 2), xRadius: 184, yRadius: 184)
        rim.lineWidth = 4
        NSColor.white.withAlphaComponent(0.28).setStroke()
        rim.stroke()
        cg.restoreGState()

        return canvas.cgImage
    }

    private static func drawFallback(in tile: NSBezierPath) {
        NSGradient(colors: [NSColor(red: 0.86, green: 0.91, blue: 0.93, alpha: 1), NSColor(red: 0.11, green: 0.34, blue: 0.46, alpha: 1)])!.draw(
            in: tile, angle: -90)
        NSColor(red: 0.05, green: 0.16, blue: 0.24, alpha: 1).setFill()
        let sea = NSBezierPath()
        sea.move(to: NSPoint(x: 100, y: 330))
        sea.curve(to: NSPoint(x: 924, y: 300), controlPoint1: NSPoint(x: 380, y: 430), controlPoint2: NSPoint(x: 620, y: 200))
        sea.line(to: NSPoint(x: 924, y: 100))
        sea.line(to: NSPoint(x: 100, y: 100))
        sea.close()
        sea.fill()
        NSColor.white.setFill()
        let bird = NSBezierPath()
        bird.move(to: NSPoint(x: 210, y: 700))
        bird.curve(to: NSPoint(x: 500, y: 560), controlPoint1: NSPoint(x: 330, y: 730), controlPoint2: NSPoint(x: 440, y: 670))
        bird.curve(to: NSPoint(x: 830, y: 780), controlPoint1: NSPoint(x: 570, y: 690), controlPoint2: NSPoint(x: 690, y: 780))
        bird.curve(to: NSPoint(x: 580, y: 480), controlPoint1: NSPoint(x: 710, y: 720), controlPoint2: NSPoint(x: 630, y: 600))
        bird.curve(to: NSPoint(x: 430, y: 410), controlPoint1: NSPoint(x: 550, y: 430), controlPoint2: NSPoint(x: 490, y: 400))
        bird.curve(to: NSPoint(x: 210, y: 700), controlPoint1: NSPoint(x: 430, y: 540), controlPoint2: NSPoint(x: 340, y: 660))
        bird.close()
        bird.fill()
    }
}
