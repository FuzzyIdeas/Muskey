import UIKit

/// Covers drawn for the Top Shelf: the made-up albums of `--mock-shelf`, and an album or a playlist that the Mac has no
/// cover for, which would otherwise show as an empty tile.
enum TVShelfArt {
    /// Grooves in a muted hue that the name picks, the same for the same name.
    static func drawn(for name: String) -> Data {
        // FNV-1a, which stays the same from one launch to the next, unlike Hasher.
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in name.lowercased().utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3
        }
        let hue = Double(hash % 360) / 360
        return drawn(hues: (hue, (hue + 0.08).truncatingRemainder(dividingBy: 1)), pattern: 0)
    }

    /// Two muted hues and a pattern of rings, stripes, a sun or waves, as a JPEG.
    static func drawn(hues: (Double, Double), pattern: Int) -> Data {
        let side = 600.0
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let first = UIColor(hue: hues.0, saturation: 0.38, brightness: 0.62, alpha: 1)
        let second = UIColor(hue: hues.1, saturation: 0.3, brightness: 0.3, alpha: 1)
        let light = UIColor(hue: hues.0, saturation: 0.18, brightness: 0.9, alpha: 1)
        let data = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(withCompressionQuality: 0.9) { context in
            let cg = context.cgContext
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [first.cgColor, second.cgColor] as CFArray, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
            }
            light.withAlphaComponent(0.75).setStroke()
            light.withAlphaComponent(0.8).setFill()
            switch pattern {
            case 0:
                for ring in 0 ..< 6 {
                    let inset = 60 + Double(ring) * 34
                    cg.setLineWidth(6)
                    cg.strokeEllipse(in: CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2))
                }
            case 1:
                for stripe in 0 ..< 7 {
                    cg.fill(CGRect(x: 0, y: 90 + Double(stripe) * 64, width: side, height: 22 - Double(stripe) * 2))
                }
            case 2:
                cg.fillEllipse(in: CGRect(x: side * 0.3, y: side * 0.22, width: side * 0.4, height: side * 0.4))
                second.withAlphaComponent(0.9).setFill()
                cg.fill(CGRect(x: 0, y: side * 0.62, width: side, height: side * 0.38))
            default:
                cg.setLineWidth(8)
                for wave in 0 ..< 5 {
                    let y = 150 + Double(wave) * 70
                    cg.move(to: CGPoint(x: 0, y: y))
                    for x in stride(from: 0.0, through: side, by: 10) {
                        cg.addLine(to: CGPoint(x: x, y: y + sin(x / 48 + Double(wave)) * 22))
                    }
                    cg.strokePath()
                }
            }
        }
        return data
    }
}
