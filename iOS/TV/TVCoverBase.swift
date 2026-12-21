import CoreGraphics
import Foundation
import Metal
import simd

/// The cover under the backdrop's light: the song's cover as a small blurred picture in OKLab, which the shader
/// stretches over the screen and slowly moves, so Now Playing takes on the feeling of the cover.
///
/// The picture keeps what makes a cover recognisable from across a room: where its colours sit, how vivid they are and
/// how bright the whole cover is. The whole cover is stretched to the screen, since a crop loses the sky or the ground
/// and a stretch doesn't show in a blur. A vivid colour weighs more than a grey one while they blur together, and the
/// blur keeps some of their chroma, so a neon line or a rainbow survives. The light of the looks brings no colour of its
/// own: it lights up the cover's.
///
/// Each look blurs, moves and darkens the cover in its own way (`coverRoom` in TVBackdrop.metal), and the values here
/// scale that for all of them. `--cover-backdrop=<name>` picks one of `styles` for screenshots.
struct TVCoverBase: Sendable {
    var blur: Float = 1
    var light: Float = 1
    var movement: Float = 1
    var brightness: Float = 1
    var colour: Float = 1

    static let styles: [String: TVCoverBase] = [
        "dim": TVCoverBase(light: 0.85, brightness: 0.72, colour: 0.95),
        "balanced": TVCoverBase(),
        "bright": TVCoverBase(light: 1.1, brightness: 1.22, colour: 1.1),
    ]

    /// The style of `--cover-backdrop=<name>`, nil for none.
    static let chosen: TVCoverBase? = {
        guard let value = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--cover-backdrop=") })?
            .dropFirst("--cover-backdrop=".count) else { return nil }
        return styles[String(value)]
    }()

    /// A cover ready for the shader: its blurred picture and its main colours, each with its share of the cover.
    struct Picture: @unchecked Sendable {
        var texture: MTLTexture
        var swatches: [SIMD4<Float>]
    }

    private static let side = 96

    /// The three strengths of blur that the shader picks from, as shares of the screen's width.
    static let blurs: [Float] = [0.012, 0.035, 0.085]

    static func picture(of cover: CGImage, device: MTLDevice) -> Picture? {
        let n = side
        guard let pixels = pixels(of: cover) else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: n, height: n, mipmapped: false)
        descriptor.textureType = .type2DArray
        descriptor.arrayLength = blurs.count
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let rowBytes = n * MemoryLayout<SIMD4<Float16>>.stride
        for (slice, amount) in blurs.enumerated() {
            blur(pixels, by: amount).map { SIMD4<Float16>(Float16($0.x), Float16($0.y), Float16($0.z), 1) }.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, slice: slice, withBytes: $0.baseAddress!,
                                bytesPerRow: rowBytes, bytesPerImage: rowBytes * n)
            }
        }
        return Picture(texture: texture, swatches: TVBackdropPalette.swatches(pixels))
    }

    /// The whole cover as a square of OKLab pixels, without the thin black bars that some covers have above and below
    /// or at the sides.
    static func pixels(of cover: CGImage) -> [SIMD3<Float>]? {
        guard let whole = draw(cover) else { return nil }
        let n = side
        func dark(_ line: Int, row: Bool) -> Bool {
            (0 ..< n).allSatisfy { whole[row ? line * n + $0 : $0 * n + line].x < 0.12 }
        }
        func bars(row: Bool) -> Int {
            let first = (0 ..< n).first { !dark($0, row: row) } ?? 0
            let last = (0 ..< n).last { !dark($0, row: row) } ?? n - 1
            let bar = min(first, n - 1 - last)
            // A wide dark edge belongs to the picture, as the night around a small subject does.
            return max(first, n - 1 - last) <= n / 8 && bar > 0 ? bar + 1 : 0
        }
        let x = bars(row: false), y = bars(row: true)
        guard x > 0 || y > 0 else { return whole }
        let sx = CGFloat(cover.width) / CGFloat(n), sy = CGFloat(cover.height) / CGFloat(n)
        let inside = CGRect(x: CGFloat(x) * sx, y: CGFloat(y) * sy, width: CGFloat(n - 2 * x) * sx, height: CGFloat(n - 2 * y) * sy)
        return cover.cropping(to: inside).flatMap(draw) ?? whole
    }

    private static func draw(_ cover: CGImage) -> [SIMD3<Float>]? {
        let n = side
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        guard let context = CGContext(data: &bytes, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cover, in: CGRect(x: 0, y: 0, width: n, height: n))
        return stride(from: 0, to: bytes.count, by: 4).map {
            OKLab.from(srgb: SIMD3(Float(bytes[$0]), Float(bytes[$0 + 1]), Float(bytes[$0 + 2])) / 255)
        }
    }

    /// Blurs lightness and colour apart. Each pixel's colour weighs as much as its chroma, and the chroma is averaged
    /// beside the colour and given back to it, so two colours fade into each other without turning grey.
    static func blur(_ pixels: [SIMD3<Float>], by amount: Float) -> [SIMD3<Float>] {
        let n = side
        let sigma = max(0.5, amount * Float(n)), radius = Int((sigma * 2.6).rounded(.up))
        let kernel = (-radius ... radius).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        // Lightness, then a, b, chroma and lightness times the weight, and the weight.
        typealias Sum = SIMD8<Float>
        var field = pixels.map { p in
            let c = simd_length(SIMD2(p.y, p.z)), w = 0.012 + c
            return Sum(p.x, p.y * w, p.z * w, c * w, p.x * w, w, 1, 0)
        }
        for across in [true, false] {
            var out = field
            for y in 0 ..< n {
                for x in 0 ..< n {
                    var sum = Sum.zero
                    for (k, g) in kernel.enumerated() {
                        let d = k - radius
                        let i = across ? y * n + min(n - 1, max(0, x + d)) : min(n - 1, max(0, y + d)) * n + x
                        sum += field[i] * g
                    }
                    out[y * n + x] = sum / sum[6]
                }
            }
            field = out
        }
        return field.map { s in
            let w = s[5]
            let ab = SIMD2(s[1], s[2]) / w, length = simd_length(ab)
            let chroma = length + (s[3] / w - length) * 0.35
            let lightness = s[0] + (s[4] / w - s[0]) * 0.4
            let colour = length > 1e-4 ? ab / length * chroma : .zero
            return SIMD3(lightness, colour.x, colour.y)
        }
    }
}
