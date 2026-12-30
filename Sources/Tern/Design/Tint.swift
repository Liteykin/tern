import SwiftUI
import TernCore

/// Tern's own palette: two shades per Space, named after shorelines.
struct Tint: Identifiable {
    let id: Int
    let name: String
    let top: Color
    let bottom: Color
    var grain = 0.0
    /// Pale colours need dark text on top.
    var isPale = false
    static let all: [Tint] = [
        ("Harbour", 0x2F6F7E, 0x1D4A5C), ("Kelp", 0x4B7A55, 0x2C5240), ("Dune", 0xB08A54, 0x7E5E3C),
        ("Driftwood", 0x7B6A5E, 0x51463F), ("Heather", 0x7D6595, 0x52446E), ("Samphire", 0x8A9345, 0x5B6732),
        ("Buoy", 0xBF5B45, 0x86392F), ("Slate", 0x5B6B7C, 0x384553), ("Thrift", 0xB5647F, 0x7C4059),
        ("Midnight", 0x34406F, 0x1F2749),
    ].enumerated().map { Tint(id: $0.offset, name: $0.element.0, top: Color(hex: $0.element.1), bottom: Color(hex: $0.element.2)) }
    static func at(_ i: Int) -> Tint { all[((i % all.count) + all.count) % all.count] }

    static func custom(_ t: Theme) -> Tint {
        func light(_ h: Int) -> Double { (0.299 * Double(h >> 16 & 255) + 0.587 * Double(h >> 8 & 255) + 0.114 * Double(h & 255)) / 255 }
        return Tint(
            id: -1, name: "Custom", top: Color(hex: t.top), bottom: Color(hex: t.bottom), grain: t.grain,
            isPale: (light(t.top) + light(t.bottom)) / 2 > 0.62)
    }

    /// The same colours as light instead of paint, for the glow around the search bar. A grey Space glows white.
    var glow: [Color] {
        func lit(_ c: Color, _ turn: CGFloat) -> Color {
            guard let c = NSColor(c).usingColorSpace(.sRGB) else { return .white }
            let s = c.saturationComponent
            return Color(hue: (c.hueComponent + turn + 1).truncatingRemainder(dividingBy: 1), saturation: s < 0.08 ? 0 : min(max(s, 0.5), 0.75), brightness: 1)
        }
        return [lit(top, 0), lit(top, 0.09), lit(bottom, -0.07), lit(bottom, 0.03)]
    }

    /// A small tile of noise, drawn once.
    static let noise: NSImage = {
        let n = 96
        var seed: UInt32 = 7
        let dots = (0..<n * n).flatMap { _ -> [UInt8] in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let v = UInt8(seed >> 24)
            return [v, v, v, 255]
        }
        let image = CGDataProvider(data: Data(dots) as CFData).flatMap {
            CGImage(
                width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent)
        }
        return image.map { NSImage(cgImage: $0, size: NSSize(width: n / 2, height: n / 2)) } ?? NSImage()
    }()
}

extension Space {
    var palette: Tint { custom.map(Tint.custom) ?? Tint.at(tint) }
}

extension Color {
    init(hex: Int) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    var hex: Int {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return 0 }
        return [c.redComponent, c.greenComponent, c.blueComponent].reduce(0) { $0 << 8 | Int((min(max($1, 0), 1) * 255).rounded()) }
    }
}
