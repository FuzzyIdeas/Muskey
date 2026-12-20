import CoreGraphics
import Foundation
import simd

/// The colours of a cover for the TV's backdrop: a main hue, a neighbouring hue, a deeper shade of the main one and
/// a faint accent, over a dark base tinted by the main hue.
///
/// A song's light stays in two or three hues that sit close together, the way a lamp-lit room or a sunset does. Four
/// unrelated hues from a cover, brightened and cycled evenly, read as a toy rainbow behind the record. So the hues are
/// pulled toward six moods that suit music in a dark room (pink, sunset red, warm amber, forest green, dark blue, dark
/// violet), the colour is kept soft, and a contrasting colour from the cover only shows as a tint halfway to the main
/// one. Clustering and mixing happen in OKLab, where equal steps look equal, so a mix never turns muddy or neon.
struct TVBackdropPalette {
    /// Main, neighbour, deeper main and accent, in the order that the shader cycles through them.
    var colours: [SIMD4<Float>]
    var base: SIMD4<Float>

    init(colours: [SIMD4<Float>], base: SIMD4<Float>) {
        self.colours = colours
        self.base = base
    }

    /// Warm amber leaning to sunset red, for a song with no cover.
    static let fallback = TVBackdropPalette(
        main: LCh(l: 0.68, c: 0.115, h: 62), neighbour: LCh(l: 0.63, c: 0.12, h: 38),
        accent: LCh(l: 0.6, c: 0.06, h: 20)
    )

    init?(cover: CGImage) {
        let n = 40
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        guard let context = CGContext(data: &bytes, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cover, in: CGRect(x: 0, y: 0, width: n, height: n))
        var pixels: [SIMD3<Float>] = []
        pixels.reserveCapacity(n * n)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            pixels.append(OKLab.from(srgb: SIMD3(Float(bytes[i]), Float(bytes[i + 1]), Float(bytes[i + 2])) / 255))
        }
        let clusters = Self.clusters(pixels)
        guard !clusters.isEmpty else { return nil }
        self.init(clusters: clusters)
    }

    // MARK: Picking the hues

    private struct Cluster {
        var lab: SIMD3<Float>
        var count: Float
        var lch: LCh { LCh(lab: lab) }
        /// Big clusters count, but a small bright one (a lamp, a sunset) can beat a big dull one. Near black and near
        /// white say little about the cover's colour.
        var score: Float {
            let l = lab.x
            return count.squareRoot() * (lch.c + 0.03) * (l < 0.18 ? 0.3 : l > 0.94 ? 0.5 : 1)
        }
    }

    /// Plain k-means over the cover's pixels, with the a and b axes weighed twice so that hue counts as much as
    /// lightness when pixels are grouped.
    private static func clusters(_ pixels: [SIMD3<Float>]) -> [Cluster] {
        let weight = SIMD3<Float>(1, 2, 2)
        var centres = [0.02, 0.16, 0.3, 0.44, 0.58, 0.72, 0.86, 0.98].map { pixels[Int($0 * Double(pixels.count - 1))] }
        var counts = [Int](repeating: 0, count: centres.count)
        for _ in 0 ..< 10 {
            var sums = [SIMD3<Float>](repeating: .zero, count: centres.count)
            counts = [Int](repeating: 0, count: centres.count)
            for p in pixels {
                var best = 0, bestDistance = Float.infinity
                for (j, c) in centres.enumerated() {
                    let d = (p - c) * weight, distance = (d * d).sum()
                    if distance < bestDistance { bestDistance = distance; best = j }
                }
                sums[best] += p
                counts[best] += 1
            }
            for j in centres.indices where counts[j] > 0 { centres[j] = sums[j] / Float(counts[j]) }
        }
        return centres.indices.filter { counts[$0] > 0 }.map { Cluster(lab: centres[$0], count: Float(counts[$0])) }
    }

    private init(clusters: [Cluster]) {
        let ranked = clusters.sorted { $0.score > $1.score }
        let main = ranked[0].lch

        // A grey cover, or a black and white photo, keeps a muted tint of whatever warmth or coolness it has.
        guard main.c >= 0.035 else {
            let total = clusters.reduce(Float(0)) { $0 + $1.count }
            let tint = clusters.reduce(SIMD2<Float>.zero) { $0 + SIMD2($1.lab.y, $1.lab.z) * $1.count } / total
            let h = simd_length(tint) > 0.006 ? LCh.degrees(atan2(tint.y, tint.x)) : 250
            let mood = Mood.nearest(h)
            let hue = LCh.turn(h, toward: mood.h, by: 0.6)
            self.init(
                main: LCh(l: 0.62, c: 0.045, h: hue), neighbour: LCh(l: 0.66, c: 0.04, h: hue + 14),
                accent: LCh(l: 0.72, c: 0.025, h: hue)
            )
            return
        }

        let mood = Mood.nearest(main.h)
        let mainHue = LCh.turn(main.h, toward: mood.h, by: 0.6)
        // A muted cover still gets more than half of its mood's colour, so beige glows warm instead of brown.
        let shaped = LCh(
            l: 0.4 * min(0.76, max(0.5, main.l)) + 0.6 * mood.l,
            c: min(mood.c, max(main.c * 1.3, mood.c * 0.7)),
            h: mainHue
        )

        // The neighbour is the cover's next colour within 50° of the main one, kept between 12° and 35° from it so
        // that it reads as a second shade of the same light. A cover with nothing close gets a neighbour turned 18°
        // toward its next colour.
        let rest = ranked.dropFirst().map(\.lch).filter { $0.c >= max(0.03, main.c * 0.35) }
        let close = rest.first { abs(LCh.difference(main.h, $0.h)) <= 50 }
        let toward = close ?? rest.first
        var offset = toward.map { LCh.difference(main.h, $0.h) * 0.7 } ?? 18
        if abs(offset) < 12 { offset = offset < 0 ? -12 : 12 }
        offset = min(35, max(-35, offset))
        let neighbour = LCh(l: min(0.78, shaped.l + 0.04), c: shaped.c * 0.9, h: mainHue + offset)

        // The accent is the strongest colour far from the main one, mixed halfway to the main colour, so a red
        // sign on a blue cover only warms the blue a little.
        let far = rest.first { abs(LCh.difference(main.h, $0.h)) > 50 }
        let accent: LCh = if let far {
            LCh(lab: (shaped.lab + LCh(l: shaped.l, c: min(far.c, mood.c), h: far.h).lab) / 2)
        } else {
            LCh(l: min(0.78, shaped.l + 0.1), c: shaped.c * 0.7, h: mainHue)
        }
        self.init(main: shaped, neighbour: neighbour, accent: accent)
    }

    private init(main: LCh, neighbour: LCh, accent: LCh) {
        // Deeper means richer as well as darker: a darker colour with the same chroma turns an amber brown.
        let deeper = LCh(l: max(0.42, main.l - 0.07), c: main.c * 1.15, h: main.h)
        colours = [main, neighbour, deeper, LCh(l: accent.l, c: min(accent.c, 0.1), h: accent.h)].map { SIMD4($0.srgb, 1) }
        base = SIMD4(LCh(l: 0.15, c: min(0.025, main.c * 0.3), h: main.h).srgb, 1)
    }
}

/// The six moods that a song's light leans to, with the lightness and the most colour that each one gets.
private struct Mood {
    var h, l, c: Float

    static let all = [
        Mood(h: 355, l: 0.7, c: 0.13),    // pink
        Mood(h: 30, l: 0.62, c: 0.16),    // sunset red
        Mood(h: 58, l: 0.74, c: 0.16),    // warm amber
        Mood(h: 150, l: 0.6, c: 0.1),     // forest green
        Mood(h: 255, l: 0.56, c: 0.14),   // dark blue
        Mood(h: 305, l: 0.55, c: 0.14),   // dark violet
    ]

    static func nearest(_ h: Float) -> Mood {
        all.min { abs(LCh.difference(h, $0.h)) < abs(LCh.difference(h, $1.h)) }!
    }
}

/// A colour as lightness, chroma and hue in degrees, in OKLab.
struct LCh {
    var l, c, h: Float

    init(l: Float, c: Float, h: Float) {
        self.l = l
        self.c = c
        self.h = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    init(lab: SIMD3<Float>) {
        self.init(l: lab.x, c: simd_length(SIMD2(lab.y, lab.z)), h: Self.degrees(atan2(lab.z, lab.y)))
    }

    var lab: SIMD3<Float> {
        let r = h * .pi / 180
        return SIMD3(l, c * cos(r), c * sin(r))
    }

    /// The colour in sRGB, with its chroma lowered until it fits.
    var srgb: SIMD3<Float> {
        var c = self.c
        while c > 0 {
            let rgb = OKLab.linear(LCh(l: l, c: c, h: h).lab)
            if rgb.min() >= -0.001, rgb.max() <= 1.001 { return OKLab.encode(rgb) }
            c -= 0.005
        }
        return OKLab.encode(OKLab.linear(SIMD3(l, 0, 0)))
    }

    static func degrees(_ radians: Float) -> Float { radians * 180 / .pi }

    /// The signed turn from hue `a` to hue `b`, between -180 and 180 degrees.
    static func difference(_ a: Float, _ b: Float) -> Float {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }

    static func turn(_ h: Float, toward target: Float, by amount: Float) -> Float {
        h + difference(h, target) * amount
    }
}

/// OKLab conversions from Björn Ottosson's reference.
enum OKLab {
    static func from(srgb c: SIMD3<Float>) -> SIMD3<Float> {
        func linear(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        let r = linear(c.x), g = linear(c.y), b = linear(c.z)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return SIMD3(
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }

    /// OKLab to linear sRGB, which can fall outside 0...1 for colours that sRGB can't show.
    static func linear(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        func cube(_ x: Float) -> Float { x * x * x }
        let l = cube(lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z)
        let m = cube(lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z)
        let s = cube(lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z)
        return SIMD3(
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    static func encode(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func encode(_ x: Float) -> Float {
            let x = min(1, max(0, x))
            return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
        }
        return SIMD3(encode(c.x), encode(c.y), encode(c.z))
    }
}
