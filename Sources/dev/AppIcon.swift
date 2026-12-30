import AppKit
import UniformTypeIdentifiers

/// Draws Tern's icon: a bird over water.
enum AppIcon {
    static func write(to file: URL) throws {
        let sizes = [16, 32, 64, 128, 256, 512, 1024]
        guard let icon = CGImageDestinationCreateWithURL(file as CFURL, UTType.icns.identifier as CFString, sizes.count, nil) else {
            throw Failure("The icon could not be written.")
        }
        for size in sizes { if let picture = draw(size) { CGImageDestinationAddImage(icon, picture, nil) } }
        guard CGImageDestinationFinalize(icon) else { throw Failure("The icon could not be written.") }
    }

    private static func draw(_ size: Int) -> CGImage? {
        let canvas = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let canvas, let context = NSGraphicsContext(bitmapImageRep: canvas) else { return nil }
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

        let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
        tile.addClip()
        NSGradient(colors: [NSColor(red: 0.98, green: 0.80, blue: 0.62, alpha: 1), NSColor(red: 0.36, green: 0.62, blue: 0.68, alpha: 1)])!.draw(
            in: tile, angle: -90)
        NSColor(red: 0.11, green: 0.29, blue: 0.36, alpha: 1).setFill()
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
        return canvas.cgImage
    }
}
