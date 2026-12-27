import CoreGraphics
import CoreText
import Foundation

/// The cover of a preset, drawn the same on every device: the grooves of a record seen from above, bent the way the preset
/// sounds. A calm one has round and even grooves, an energetic one has high and jagged ones, and more notes a second make
/// more waves around it. The ground's colour goes from cold for sad music to warm for happy music. The colours are fixed, as
/// on a printed cover, so it looks the same in light and dark mode. A preset with a painted picture (`PresetArt`) has it
/// under the grooves, and everything that is drawn over it takes its colours from it.
enum PresetCover {
    /// What the drawing depends on.
    struct Look: Codable, Equatable, Hashable, Sendable {
        /// From 0 to 1 each.
        var energy: Double
        var happiness: Double
        var pace: Double
        var acoustic: Double
        /// Tells presets that sound the same apart.
        var seed: UInt32
        /// The painted picture, once this device has its file.
        var art: String?

        init(_ preset: SongPreset) {
            func share(_ value: Double) -> Double { min(max(value, 0), 1) }
            let sounds = preset.examples.compactMap { SongSound(text: $0.sound) }
            func mean(_ value: (SongSound) -> Double, _ trait: SongTrait) -> Double {
                sounds.isEmpty ? preset.ranges[trait]?.middle ?? 0.5 : share(sounds.map(value).reduce(0, +) / Double(sounds.count))
            }
            energy = mean({ 0.6 * share(($0.loudness + 20) / 15) + 0.4 * share(($0.brightness - 1000) / 2200) }, .energy)
            pace = mean({ share(($0.onsets - 1) / 5) }, .pace)
            acoustic = mean({ ($0.level("acoustic_guitar") + $0.level("piano") + 1 - $0.level("drum_kit")) / 2.4 }, .acoustic)
            happiness = mean({ sound in SoundHeads.shared.map { share(($0.read(sound).happiness - 3.5) / 3) } ?? 0.5 }, .happiness)
            // A preset that takes sad and happy songs alike gets the colour of its energy.
            if sounds.isEmpty, preset.ranges[.happiness] == nil { happiness = 0.12 + energy * 0.6 }
            var hash: UInt32 = 2_166_136_261
            for byte in preset.id.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
            seed = hash
            art = preset.art.flatMap { PresetArt.has($0.id) ? $0.id : nil }
        }

        /// The same for the same picture, for caches.
        var key: String {
            [energy, happiness, pace, acoustic].map { "\(Int(($0 * 100).rounded()))" }.joined(separator: "-") + "-\(seed)" + (art.map { "-" + $0 } ?? "")
        }
    }

    private static func ground(_ look: Look) -> (top: CGColor, bottom: CGColor, line: CGColor) {
        let tone = tone(look)
        return (color(tone.hue, tone.saturation * 0.92, tone.brightness), color(tone.hue, tone.saturation, tone.brightness * 0.62), color(tone.hue, 0.09, 0.95))
    }

    /// Dark and earthy, from slate blue over plum and rust to ochre.
    private static func tone(_ look: Look) -> (hue: Double, saturation: Double, brightness: Double) {
        let stops: [(at: Double, hue: Double, saturation: Double, brightness: Double)] = [
            (0, 212, 0.38, 0.34), (0.25, 262, 0.24, 0.35), (0.45, 336, 0.3, 0.38), (0.65, 16, 0.42, 0.44), (0.85, 34, 0.46, 0.5), (1, 44, 0.46, 0.54),
        ]
        // A little of the energy as well, so that calm and sleepy presets don't all share one blue.
        let mood = min(max(look.happiness * 0.75 + look.energy * 0.2 + Double(look.seed % 17) / 16 * 0.1 - 0.02, 0), 1)
        let next = stops.firstIndex { $0.at >= mood } ?? stops.count - 1, low = stops[max(next - 1, 0)], high = stops[next]
        let share = high.at > low.at ? (mood - low.at) / (high.at - low.at) : 0
        // Round the circle the short way.
        var turn = high.hue - low.hue
        if turn > 180 { turn -= 360 }
        if turn < -180 { turn += 360 }
        let hue = (low.hue + turn * share + 360).truncatingRemainder(dividingBy: 360) / 360
        let saturation = low.saturation + (high.saturation - low.saturation) * share, brightness = low.brightness + (high.brightness - low.brightness) * share
        return (hue, saturation, brightness)
    }

    private static func color(_ hue: Double, _ saturation: Double, _ brightness: Double, _ alpha: Double = 1) -> CGColor {
        let h = hue * 6, i = Int(h) % 6, f = h - Double(Int(h))
        let p = brightness * (1 - saturation), q = brightness * (1 - saturation * f), t = brightness * (1 - saturation * (1 - f))
        let (r, g, b) = [(brightness, t, p), (q, brightness, p), (p, brightness, t), (p, q, brightness), (t, p, brightness), (brightness, p, q)][i]
        return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    /// How a painted picture shows through: its main colour and its shade over it, and the strength of the grooves.
    struct Blend {
        var color: CGFloat = 0.1
        var shade: CGFloat = 0.08
        /// Light that the grooves add where the picture is light, so they pass behind a dark subject.
        var lines: Double = 0.7
        /// What is left of them everywhere else.
        var trace: Double = 0.12
        /// The rings nearer to the middle than this fade out.
        var clear: Double = 0.3
    }

    /// The colours that go with a picture, all taken from it, so that no two covers share a tint.
    private struct Tones {
        let main: CGColor
        /// Behind the name, close to what is there already.
        let shade: CGColor
        let ink: CGColor
        let line: CGColor

        init?(_ picture: CGImage) {
            // The mean of each cell of a small grid, the top row first.
            let side = 12
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                                                                             space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .medium
            context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
            func mean(_ rows: Range<Int>) -> [Double] {
                (0 ..< 3).map { c in rows.reduce(0.0) { sum, y in sum + (0 ..< side).reduce(0.0) { $0 + Double(pixels[(y * side + $1) * 4 + c]) } } / Double(rows.count * side * 255) }
            }
            func light(_ c: [Double]) -> Double { 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }
            func color(_ c: [Double]) -> CGColor { CGColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1) }
            func dark(_ c: [Double], _ to: Double) -> [Double] { c.map { $0 * min(1, to / max(light(c), 0.001)) } }
            func pale(_ c: [Double], _ to: Double) -> [Double] {
                let share = max(0, (to - light(c)) / max(1 - light(c), 0.001))
                return c.map { $0 + (1 - $0) * share }
            }
            let whole = mean(0 ..< side), foot = mean(side * 3 / 4 ..< side)
            main = color(whole)
            // A light foot keeps its light and gets a dark name.
            let bright = light(foot) > 0.45
            shade = color(bright ? pale(foot, 0.66) : dark(foot, 0.16))
            ink = bright ? color(dark(foot, 0.07)) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95)
            line = light(whole) > 0.62 ? color(dark(whole, 0.12)) : color(pale(whole, 0.94))
        }
    }

    /// The cover as a square picture. `name` is printed at its foot, for the vinyl cabinet; the grid has the name under it.
    static func draw(_ look: Look, name: String?, pixels: Int, blend: Blend = Blend()) -> CGImage? {
        guard pixels > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let s = CGFloat(pixels), colors = ground(look)
        func fill(_ top: CGColor, _ bottom: CGColor, _ mode: CGBlendMode, _ alpha: CGFloat) {
            guard let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1]) else { return }
            context.saveGState()
            context.setBlendMode(mode)
            context.setAlpha(alpha)
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: CGPoint(x: s * 0.3, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            context.restoreGState()
        }
        let picture = look.art.flatMap { PresetArt.image($0, pixels: pixels) }, tones = picture.flatMap(Tones.init)
        if let picture, let tones {
            context.interpolationQuality = .high
            context.draw(picture, in: CGRect(x: 0, y: 0, width: s, height: s))
            // Its main colour over the picture pulls it together a little, as cheap ink on card does.
            fill(tones.main, tones.main, .color, blend.color)
            fill(tones.main, tones.main, .multiply, blend.shade)
        } else {
            fill(colors.top, colors.bottom, .normal, 1)
        }
        var random = look.seed
        func next() -> Double {
            random = random &* 1_664_525 &+ 1_013_904_223
            return Double(random >> 8) / Double(1 << 24)
        }
        // Three waves around the record: slow ones that bend every groove, and faster ones that grow with the energy.
        let waves = 3 + (look.pace * 9).rounded()
        let phases = (0 ..< 4).map { _ in next() * 2 * .pi }
        let height = 0.02 + look.energy * look.energy * 0.13
        let edge = look.energy > 0.55 ? (look.energy - 0.55) / 0.45 : 0
        // Off the middle, up and to one side, so the name has a quiet corner. A picture has its subject there, with or without
        // the name.
        let middle = CGPoint(x: s * (0.5 + CGFloat(next() - 0.5) * 0.22), y: s * (name == nil && picture == nil ? 0.5 : 0.58))
        let grooves = 26
        context.setLineJoin(.round)
        for groove in 0 ..< grooves {
            let share = Double(groove) / Double(grooves - 1)
            let radius = 0.075 + share * 0.62
            // The waves grow outwards and turn a little from groove to groove, which makes them run together in places.
            let reach = height * (0.25 + 0.75 * share), twist = share * (0.5 + look.acoustic * 1.6)
            let path = CGMutablePath()
            let steps = 220
            for step in 0 ..< steps {
                let angle = Double(step) / Double(steps) * 2 * .pi
                var wave = 0.55 * sin(waves * angle + phases[0] + twist * 2) + 0.3 * sin((waves + 2) * angle - phases[1] - twist * 3) + 0.25 * sin(2 * angle + phases[2])
                // Sharp edges for loud music.
                let saw = 2 / Double.pi * asin(sin((waves * 2 + 1) * angle + phases[3] + twist * 4))
                wave = wave * (1 - edge * 0.5) + saw * edge * 0.7
                let r = CGFloat(radius + reach * wave) * s
                let point = CGPoint(x: middle.x + r * cos(angle), y: middle.y + r * sin(angle))
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
            let strength = 0.2 + 0.5 * (1 - share) + (groove % 5 == 0 ? 0.12 : 0)
            let width = s * (groove % 5 == 0 ? 0.0052 : 0.0034)
            func stroke(_ alpha: Double, _ mode: CGBlendMode) {
                context.setBlendMode(mode)
                let line = tones?.line ?? colors.line
                context.setStrokeColor(line.copy(alpha: min(alpha, 1)) ?? line)
                context.setLineWidth(width)
                context.addPath(path)
                context.strokePath()
            }
            if picture == nil {
                stroke(strength, .normal)
            } else {
                // As strong at the edge as in the middle, where a picture often has its subject.
                let even = (0.55 + (groove % 5 == 0 ? 0.2 : 0)) * min(max((radius - blend.clear * 0.4) / max(blend.clear * 0.6, 0.001), 0), 1)
                stroke(even * blend.lines, .overlay)
                stroke(even * blend.trace, .normal)
            }
        }
        context.setBlendMode(.normal)
        // The label's hole, which would sit on the subject of a picture.
        if picture == nil {
            context.setFillColor(colors.line)
            context.fillEllipse(in: CGRect(x: middle.x - s * 0.013, y: middle.y - s * 0.013, width: s * 0.026, height: s * 0.026))
        }
        if let name {
            print(name, in: context, side: s, shade: tones?.shade ?? colors.bottom, strength: tones == nil ? 0.94 : 0.8, height: tones == nil ? 0.44 : 0.36,
                  ink: tones?.ink ?? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
        }
        return context.makeImage()
    }

    private static func print(_ name: String, in context: CGContext, side s: CGFloat, shade: CGColor, strength: CGFloat, height: CGFloat, ink: CGColor) {
        // Behind the name the grooves and the picture fade into one shade.
        if let space = CGColorSpace(name: CGColorSpace.sRGB), let clear = shade.copy(alpha: 0), let solid = shade.copy(alpha: strength),
           let fade = CGGradient(colorsSpace: space, colors: [solid, solid, clear] as CFArray, locations: [0, 0.45, 1]) {
            context.drawLinearGradient(fade, start: .zero, end: CGPoint(x: 0, y: s * height), options: [])
        }
        let width = s * 0.86
        // A long name gets smaller letters rather than a third line.
        for size in stride(from: 0.098, through: 0.068, by: -0.005) {
            let base = CTFontCreateUIFontForLanguage(.system, s * size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, s * size, nil)
            let heavy = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base), [
                kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.4, "NSCTFontUIFontDesignTrait": "NSCTFontUIFontDesignRounded"] as [AnyHashable: Any],
            ] as CFDictionary)
            let font = CTFontCreateWithFontDescriptor(heavy, s * size, nil)
            var spacing = s * size * 1.06
            let paragraph = withUnsafePointer(to: &spacing) { pointer in
                [CTParagraphStyleSetting(spec: .minimumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: pointer),
                 CTParagraphStyleSetting(spec: .maximumLineHeight, valueSize: MemoryLayout<CGFloat>.size, value: pointer)].withUnsafeBufferPointer {
                    CTParagraphStyleCreate($0.baseAddress, $0.count)
                }
            }
            let text = NSAttributedString(string: name, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
            ])
            let setter = CTFramesetterCreateWithAttributedString(text)
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: width, height: s), nil)
            let tall = ceil(fit.height / spacing)
            guard tall <= 2.2 || size < 0.07 else { continue }
            let rect = CGRect(x: s * 0.07, y: s * 0.055, width: width, height: min(ceil(fit.height) + 2, s * 0.4))
            CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: rect, transform: nil), nil), context)
            return
        }
    }
}
