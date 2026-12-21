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
///
/// The main colour is the one that the eye reads as the cover's light: a neon sign, a lamp or a sunset beats a big sky,
/// a muted field or a near black background, even when it covers a tenth of the cover.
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
        self.init(clusters: clusters, pixels: Float(pixels.count))
    }

    // MARK: Picking the hues

    private struct Cluster {
        var lab: SIMD3<Float>
        var count: Float
        var lch: LCh { LCh(lab: lab) }

        /// How much the cluster's colour shines, whatever its size: its chroma times its saturation (chroma for its
        /// lightness). A vivid colour beats a muted one by far, and a pale tint close to white counts less than a
        /// deeper colour of the same chroma, so cream clouds don't outshine a blue sea. Near black counts little.
        var glow: Float {
            let c = lch.c
            return c * c / max(lab.x, 0.2) * Self.brightness(lab.x)
        }

        /// How much a colour of lightness `l` counts as light: a little near black, all of it from mid grey up.
        static func brightness(_ l: Float) -> Float {
            min(1, max(0.15, (l - 0.1) / 0.4))
        }

        /// Whether `other` is a lighter or darker shade of this colour: about the same hue, with at least half the
        /// chroma.
        func shares(_ other: Cluster) -> Bool {
            abs(LCh.difference(lch.h, other.lch.h)) <= 15 && other.lch.c >= lch.c * 0.5
        }

        /// The cluster's weight as the main colour, from its glow and the area of its colour (`area` pixels of the
        /// cover's `pixels`). The area counts by its square root, so a glowing colour on a tenth of the cover beats a
        /// muted one on most of it. A colour on less than 4% of the cover counts less still, so a small logo or
        /// sticker doesn't colour the room.
        func score(area: Float, of pixels: Float) -> Float {
            area.squareRoot() * min(1, area / pixels / 0.04) * glow
        }
    }

    /// k-means over the cover's pixels, with the a and b axes weighed twice so that hue counts as much as lightness
    /// when pixels are grouped. Most centres start at pixels spread over the cover, and two start at its most glowing
    /// pixels of two different hues, so a thin neon line or a small lamp keeps a cluster of its own instead of fading
    /// into the colours around it.
    private static func clusters(_ pixels: [SIMD3<Float>]) -> [Cluster] {
        let weight = SIMD3<Float>(1, 2, 2)
        var centres = [0.02, 0.16, 0.3, 0.44, 0.58, 0.72, 0.86, 0.98].map { pixels[Int($0 * Double(pixels.count - 1))] }
        let glowing = pixels.map { Cluster(lab: $0, count: 1) }.enumerated()
            .filter { $0.element.glow > 0.0004 }
            .sorted { $0.element.glow > $1.element.glow }
        if let first = glowing.first {
            centres.append(pixels[first.offset])
            if let second = glowing.first(where: { abs(LCh.difference(first.element.lch.h, $0.element.lch.h)) > 60 }) {
                centres.append(pixels[second.offset])
            }
        }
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

    /// The colours of a look's light over the cover: the cover's three most telling colours that shine, brought up to the
    /// lightness of a lamp, and its main one again. A black and white cover gives greys.
    static func light(of swatches: [SIMD4<Float>]) -> [SIMD4<Float>] {
        var picked: [LCh] = []
        for swatch in swatches where swatch.x > 0.25 || picked.isEmpty {
            let colour = LCh(lab: SIMD3(swatch.x, swatch.y, swatch.z))
            let shown = LCh(l: min(0.86, max(0.62, colour.l)), c: colour.c, h: colour.h)
            if !picked.contains(where: { simd_length($0.lab - shown.lab) < 0.06 }) { picked.append(shown) }
        }
        return [0, 1, 2, 0].map { SIMD4(picked[$0 % picked.count].srgb, 1) }
    }

    /// The six colours that a cover is remembered by, as OKLab with each one's share of the cover, the most telling
    /// first. A vivid colour counts more than its area, and close shades count as one colour.
    static func swatches(_ pixels: [SIMD3<Float>]) -> [SIMD4<Float>] {
        var merged: [Cluster] = []
        for cluster in clusters(pixels).sorted(by: { $0.count > $1.count }) {
            if let i = merged.firstIndex(where: { simd_length(($0.lab - cluster.lab) * SIMD3(1, 2, 2)) < 0.13 }) {
                let count = merged[i].count + cluster.count
                merged[i].lab = (merged[i].lab * merged[i].count + cluster.lab * cluster.count) / count
                merged[i].count = count
            } else {
                merged.append(cluster)
            }
        }
        let total = Float(pixels.count)
        func weight(_ c: Cluster) -> Float { (c.count / total).squareRoot() * (0.35 + 5 * c.lch.c) }
        let best = merged.sorted { weight($0) > weight($1) }.prefix(6).map { SIMD4($0.lab, $0.count / total) }
        return (0 ..< 6).map { best[$0 % best.count] }
    }

    private init(clusters: [Cluster], pixels: Float) {
        // A colour's area takes in its lighter and darker shades, since k-means splits a big field of one colour into
        // several clusters, and each part alone would count as a smaller area than the field is.
        let scores = clusters.map { cluster in
            let area = clusters.filter { cluster.shares($0) }.reduce(Float(0)) { $0 + $1.count }
            return cluster.score(area: area, of: pixels)
        }
        let ranked = clusters.indices.sorted { scores[$0] > scores[$1] }.map { clusters[$0] }
        let main = ranked[0].lch

        // A grey cover, or a black and white photo, keeps a muted tint of whatever warmth or coolness it has.
        guard main.c >= 0.035 else {
            let tint = clusters.reduce(SIMD2<Float>.zero) { $0 + SIMD2($1.lab.y, $1.lab.z) * $1.count } / pixels
            let h = simd_length(tint) > 0.006 ? LCh.degrees(atan2(tint.y, tint.x)) : 250
            let hue = Mood.nearest(h).pull(h)
            self.init(
                main: LCh(l: 0.62, c: 0.045, h: hue), neighbour: LCh(l: 0.66, c: 0.04, h: hue + 14),
                accent: LCh(l: 0.72, c: 0.025, h: hue)
            )
            return
        }

        let mood = Mood.nearest(main.h)
        let mainHue = mood.pull(main.h)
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
        var offset = close.map { LCh.difference(main.h, $0.h) * 0.7 }
            ?? rest.first.map { LCh.difference(main.h, $0.h) < 0 ? -18 : 18 } ?? 18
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

    /// A cover's `hue` brought into this mood. A hue within 12° of the mood stays as it is, so a pinkish red stays
    /// pinkish instead of turning to the mood's orange red. A hue further away is brought to 12° from the mood, so the
    /// light stays in the mood's family.
    func pull(_ hue: Float) -> Float {
        let d = LCh.difference(h, hue)
        return h + min(abs(d), 12) * (d < 0 ? -1 : 1)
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
