import SwiftUI
import UIKit

/// The sleeve of an album made of a long recording, drawn from what was heard: the parts as bands, the loudness as dots
/// or lines, the date, a record whose grooves take the colour of each kind, soft fields of the kinds, or a photo of the
/// session. Each style has three versions, which Shuffle steps through. The same drawing makes the sleeve on screen and
/// the cover written into the tracks.
struct SessionSleeveArt: View {
    let source: SessionSleeveSource
    let sleeve: SessionSleeve
    let name: String
    var photo: UIImage?

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            SessionSleevePainter(source: source, sleeve: sleeve, name: name, photo: photo).draw(&context, side: min(size.width, size.height))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    /// The sleeve as a square JPEG for the tracks' cover, nil when it can't be drawn.
    @MainActor
    static func cover(source: SessionSleeveSource, sleeve: SessionSleeve, name: String, photo: UIImage?) -> Data? {
        let renderer = ImageRenderer(content: SessionSleeveArt(source: source, sleeve: sleeve, name: name, photo: photo).frame(width: 400, height: 400))
        renderer.scale = 3
        renderer.isOpaque = true
        guard let image = renderer.uiImage, let jpeg = image.jpegData(compressionQuality: 0.9) else { return nil }
        return TagEdit.cover(from: jpeg)
    }
}

/// The colours of the sleeves: fixed, so a sleeve looks the same in light and dark mode and in the file.
private enum SleevePaint {
    static let paper = Color(red: 0.98, green: 0.957, blue: 0.94)
    static let ink = Color(red: 0.13, green: 0.078, blue: 0.1)
    static let cream = Color(red: 1, green: 0.969, blue: 0.96)
    static let vinyl = Color(red: 0.067, green: 0.059, blue: 0.063)
    static let honey = Color(Theme.honey)
    static let honeyShades = [Color(red: 0.94, green: 0.706, blue: 0.298), Color(red: 0.914, green: 0.635, blue: 0.227), Color(red: 0.961, green: 0.773, blue: 0.427)]
    static let jam = Color(red: 0.886, green: 0.341, blue: 0.29)

    static func kind(_ kind: SoundKind) -> Color {
        switch kind {
        case .music: honey
        case .speech: Color(red: 0.45, green: 0.72, blue: 0.12)
        case .noise: Color(red: 0.9, green: 0.27, blue: 0.24)
        case .silence: Color(red: 0.35, green: 0.56, blue: 0.82)
        }
    }
}

/// SplitMix64, so a style draws the same version for the same seed.
private struct SleeveRandom {
    var state: UInt64

    init(_ seed: Int, _ salt: UInt64) { state = UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15 &+ salt }

    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}

private struct SessionSleevePainter {
    let source: SessionSleeveSource
    let sleeve: SessionSleeve
    let name: String
    let photo: UIImage?

    var version: Int { ((sleeve.seed % 3) + 3) % 3 }
    var date: String { SessionExport.longDate(source.date) }

    func draw(_ context: inout GraphicsContext, side s: CGFloat) {
        let rect = CGRect(x: 0, y: 0, width: s, height: s)
        context.clip(to: Path(rect))
        switch sleeve.style {
        case .stripes: stripes(&context, s)
        case .dots: dots(&context, s)
        case .photo: photoSleeve(&context, s)
        case .date: dateSleeve(&context, s)
        case .lines: lines(&context, s)
        case .record: record(&context, s)
        case .field: field(&context, s)
        }
    }

    // MARK: Text

    /// Text that starts at `point` (its baseline's left end, or its right end with `trailing`), made smaller to fit in
    /// `width`.
    func text(_ context: inout GraphicsContext, _ string: String, _ point: CGPoint, size: CGFloat, weight: Font.Weight, color: Color,
              trailing: Bool = false, width: CGFloat? = nil, shadow: Bool = false) {
        var size = size
        var resolved = context.resolve(Text(string).font(.system(size: size, weight: weight, design: .rounded)).foregroundStyle(color))
        if let width {
            let measured = resolved.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity)).width
            if measured > width, measured > 0 {
                size *= width / measured
                resolved = context.resolve(Text(string).font(.system(size: size, weight: weight, design: .rounded)).foregroundStyle(color))
            }
        }
        var layer = context
        if shadow { layer.addFilter(.shadow(color: .black.opacity(0.55), radius: size * 0.12)) }
        layer.draw(resolved, at: point, anchor: trailing ? .bottomTrailing : .bottomLeading)
    }

    // MARK: Styles

    /// Kind stripes: one band for every part, as long as the part and in the colour of its kind, across, down or on the
    /// diagonal.
    func stripes(_ context: inout GraphicsContext, _ s: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(SleevePaint.paper))
        let area = s * 0.8
        let parts = source.parts.isEmpty ? [SessionSleeveSource.Part(range: 0 ... max(1, source.duration), kind: .music)] : source.parts
        let total = max(1e-6, parts.reduce(0) { $0 + $1.range.upperBound - $1.range.lowerBound })
        var band = context
        band.clip(to: Path(CGRect(x: 0, y: 0, width: s, height: area)))
        if version == 2 {
            band.translateBy(x: s / 2, y: area / 2)
            band.rotate(by: .degrees(-45))
            band.translateBy(x: -s, y: -s)
        }
        let length = version == 2 ? s * 2 : version == 1 ? s : area
        var at: CGFloat = 0
        for (i, part) in parts.enumerated() {
            let size = CGFloat((part.range.upperBound - part.range.lowerBound) / total) * length
            let color = part.kind == .music ? SleevePaint.honeyShades[i % 3] : SleevePaint.kind(part.kind)
            let gap = min(2, size * 0.3)
            let rect = switch version {
            case 1: CGRect(x: at, y: 0, width: max(1, size - gap), height: area)
            case 2: CGRect(x: 0, y: at, width: s * 2, height: max(1, size - gap))
            default: CGRect(x: 0, y: at, width: s, height: max(1, size - gap))
            }
            band.fill(Path(rect), with: .color(color))
            at += size
        }
        text(&context, name, CGPoint(x: s * 0.06, y: s * 0.905), size: s * 0.07, weight: .heavy, color: SleevePaint.ink, width: s * 0.88)
        text(&context, date, CGPoint(x: s * 0.06, y: s * 0.965), size: s * 0.038, weight: .bold, color: SleevePaint.ink.opacity(0.62))
    }

    /// Dot field: the loudness of the whole session in the dots of the recording screen, with the jams in red.
    func dots(_ context: inout GraphicsContext, _ s: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(SleevePaint.vinyl))
        let columns = [22, 28, 34][version], pitch = s / CGFloat(columns), rows = Int(Double(columns) * 0.84)
        for c in 0 ..< columns {
            let (kind, level) = source.at((Double(c) + 0.5) / Double(columns))
            let lit = CGFloat(level) * CGFloat(rows) * 0.85
            for r in 0 ..< rows {
                let on = abs(CGFloat(r) - CGFloat(rows - 1) / 2) <= max(0.5, lit / 2)
                let color = on ? (kind == .music ? SleevePaint.jam : SleevePaint.cream.opacity(0.5)) : SleevePaint.cream.opacity(0.08)
                let center = CGPoint(x: (CGFloat(c) + 0.5) * pitch, y: s * 0.06 + (CGFloat(r) + 0.5) * pitch)
                context.fill(Path(ellipseIn: CGRect(x: center.x - pitch * 0.32, y: center.y - pitch * 0.32, width: pitch * 0.64, height: pitch * 0.64)),
                             with: .color(color))
            }
        }
        text(&context, name, CGPoint(x: s * 0.06, y: s * 0.95), size: s * 0.065, weight: .heavy, color: SleevePaint.cream, width: s * 0.6)
        text(&context, shortDate, CGPoint(x: s * 0.94, y: s * 0.95), size: s * 0.042, weight: .bold, color: SleevePaint.cream.opacity(0.6), trailing: true)
    }

    /// Photo: a photo taken during the session, with the date stamped in the corner as a film camera stamps it.
    func photoSleeve(_ context: inout GraphicsContext, _ s: CGFloat) {
        guard let photo else {
            // A photo that couldn't be loaded draws as the Date style, so the sleeve is never empty.
            dateSleeve(&context, s)
            return
        }
        let w = photo.size.width, h = photo.size.height, scale = max(s / max(1, w), s / max(1, h))
        let drawn = CGRect(x: (s - w * scale) / 2, y: (s - h * scale) / 2, width: w * scale, height: h * scale)
        context.draw(Image(uiImage: photo), in: drawn)
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s * 0.3)),
                     with: .linearGradient(Gradient(colors: [.black.opacity(0.35), .clear]), startPoint: .zero, endPoint: CGPoint(x: 0, y: s * 0.3)))
        text(&context, name, CGPoint(x: s * 0.06, y: s * 0.13), size: s * 0.07, weight: .heavy, color: SleevePaint.cream, width: s * 0.88, shadow: true)
        text(&context, stampDate, CGPoint(x: s * 0.94, y: s * 0.95), size: s * 0.045, weight: .semibold,
             color: Color(red: 1, green: 0.62, blue: 0.2).opacity(0.92), trailing: true, shadow: true)
    }

    /// Date: the date set large, with the parts as a thin strip along the bottom.
    func dateSleeve(_ context: inout GraphicsContext, _ s: CGFloat) {
        let palette = [(SleevePaint.paper, SleevePaint.ink), (SleevePaint.honey, SleevePaint.ink), (SleevePaint.ink, SleevePaint.cream)][version]
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(palette.0))
        let calendar = Calendar(identifier: .gregorian)
        let day = String(calendar.component(.day, from: source.date))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "MMMM"
        text(&context, day, CGPoint(x: s * 0.04, y: s * 0.56), size: s * 0.56, weight: .heavy, color: palette.1)
        text(&context, formatter.string(from: source.date), CGPoint(x: s * 0.07, y: s * 0.68), size: s * 0.1, weight: .heavy, color: palette.1)
        text(&context, String(calendar.component(.year, from: source.date)), CGPoint(x: s * 0.07, y: s * 0.79), size: s * 0.1, weight: .medium, color: palette.1)
        text(&context, name, CGPoint(x: s * 0.07, y: s * 0.88), size: s * 0.05, weight: .bold, color: palette.1, width: s * 0.86)
        let total = max(1e-6, source.duration), width = s * 0.86
        var x = s * 0.07
        for part in source.parts {
            let size = CGFloat((part.range.upperBound - part.range.lowerBound) / total) * width
            let color = part.kind == .music ? (version == 1 ? Color(red: 0.48, green: 0.31, blue: 0.07) : SleevePaint.honey) : SleevePaint.kind(part.kind)
            context.fill(Path(CGRect(x: x, y: s * 0.92, width: max(1, size - 1.5), height: s * 0.03)), with: .color(color))
            x += size
        }
    }

    /// Lines: the session as lines of waveform, the way the session view shows it, with the jams in honey.
    func lines(_ context: inout GraphicsContext, _ s: CGFloat) {
        let dark = version == 1
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(dark ? SleevePaint.ink : SleevePaint.paper))
        let count = version == 2 ? 26 : 13, pad = s * 0.07, width = s - pad * 2, top = s * 0.07, height = s * 0.72
        let lineHeight = height / CGFloat(count), bars = max(1, Int(width / max(1, s * 0.0075)))
        let quiet = dark ? SleevePaint.cream.opacity(0.3) : SleevePaint.ink.opacity(0.28)
        for line in 0 ..< count {
            let mid = top + CGFloat(line) * lineHeight + lineHeight / 2
            for b in 0 ..< bars {
                let fraction = (Double(line) + Double(b) / Double(bars)) / Double(count)
                let (kind, level) = source.at(fraction)
                let barHeight = max(0.6, CGFloat(level) * lineHeight * 0.8)
                let x = pad + CGFloat(b) * width / CGFloat(bars)
                context.fill(Path(CGRect(x: x, y: mid - barHeight / 2, width: max(0.6, width / CGFloat(bars) * 0.6), height: barHeight)),
                             with: .color(kind == .music ? SleevePaint.honey : quiet))
            }
        }
        text(&context, name, CGPoint(x: pad, y: s * 0.915), size: s * 0.07, weight: .heavy, color: dark ? SleevePaint.cream : SleevePaint.ink, width: s * 0.86)
        let jams = source.tracks == 1 ? "1 track" : "\(source.tracks) tracks"
        text(&context, "\(jams) · \(date)", CGPoint(x: pad, y: s * 0.965), size: s * 0.038, weight: .bold,
             color: (dark ? SleevePaint.cream : SleevePaint.ink).opacity(0.6))
    }

    /// Record: a record half out of a plain sleeve, its grooves coloured by kind.
    func record(_ context: inout GraphicsContext, _ s: CGFloat) {
        let grounds = [Color(red: 0.184, green: 0.239, blue: 0.29), Color(red: 0.49, green: 0.294, blue: 0.227), Color(red: 0.294, green: 0.353, blue: 0.235)]
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(SleevePaint.paper))
        let radius = s * 0.4, center = CGPoint(x: s * (0.56 + CGFloat(version) * 0.04), y: s * 0.5)
        context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)), with: .color(SleevePaint.vinyl))
        // The grooves from the edge in, as a record plays: the start of the session on the outside.
        let inner = radius * 0.34, step = max(1.2, s * 0.006)
        var r = radius - step
        while r > inner {
            let fraction = Double((radius - r) / (radius - inner))
            let (kind, level) = source.at(fraction)
            let color = SleevePaint.kind(kind).opacity(0.35 + 0.5 * Double(level))
            context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(color), lineWidth: step * 0.45)
            r -= step
        }
        let label = radius * 0.3
        context.fill(Path(ellipseIn: CGRect(x: center.x - label, y: center.y - label, width: label * 2, height: label * 2)), with: .color(SleevePaint.honey))
        context.fill(Path(ellipseIn: CGRect(x: center.x - s * 0.012, y: center.y - s * 0.012, width: s * 0.024, height: s * 0.024)), with: .color(SleevePaint.vinyl))
        let cover = CGRect(x: s * 0.08, y: s * 0.1, width: s * 0.46, height: s * 0.8)
        context.fill(Path(cover.offsetBy(dx: s * 0.008, dy: s * 0.008)), with: .color(.black.opacity(0.18)))
        context.fill(Path(cover), with: .color(grounds[version]))
        var label2 = context
        label2.clip(to: Path(cover.insetBy(dx: s * 0.03, dy: 0)))
        let words = name.split(separator: " ").map(String.init)
        let half = max(1, (words.count + 1) / 2)
        let first = words.prefix(half).joined(separator: " "), second = words.dropFirst(half).joined(separator: " ")
        text(&label2, first, CGPoint(x: s * 0.12, y: second.isEmpty ? s * 0.85 : s * 0.78), size: s * 0.07, weight: .heavy, color: SleevePaint.cream, width: s * 0.38)
        if !second.isEmpty {
            text(&label2, second, CGPoint(x: s * 0.12, y: s * 0.85), size: s * 0.07, weight: .heavy, color: SleevePaint.cream, width: s * 0.38)
        }
    }

    /// Colour field: soft fields of the kind colours, each sized by its share of the session.
    func field(_ context: inout GraphicsContext, _ s: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(Color(red: 0.965, green: 0.937, blue: 0.906)))
        var random = SleeveRandom(sleeve.seed, 0xF1E1D)
        let seconds = source.seconds, total = max(1e-6, source.duration)
        for kind in [SoundKind.music, .speech, .silence, .noise] {
            let share = (seconds[kind] ?? 0) / total
            guard share > 0.01 else { continue }
            let x = s * CGFloat(0.2 + 0.6 * random.next()), y = s * CGFloat(0.2 + 0.55 * random.next())
            let radius = s * 0.75 * CGFloat(share.squareRoot())
            let color = SleevePaint.kind(kind)
            context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                         with: .radialGradient(Gradient(stops: [.init(color: color.opacity(0.95), location: 0), .init(color: color.opacity(0.55), location: 0.6),
                                                               .init(color: color.opacity(0), location: 1)]),
                                               center: CGPoint(x: x, y: y), startRadius: 1, endRadius: radius))
        }
        // A fine grain, like printed card.
        let grains = Int(s * s / 90)
        for _ in 0 ..< grains {
            let light = random.next() < 0.5
            let rect = CGRect(x: s * CGFloat(random.next()), y: s * CGFloat(random.next()), width: 1, height: 1)
            context.fill(Path(rect), with: .color(light ? .white.opacity(0.08) : .black.opacity(0.05)))
        }
        text(&context, name, CGPoint(x: s * 0.06, y: s * 0.94), size: s * 0.06, weight: .heavy, color: SleevePaint.ink, width: s * 0.88)
    }

    // MARK: Dates

    /// "14 Dec 2026"
    var shortDate: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.setLocalizedDateFormatFromTemplate("d MMM yyyy")
        return formatter.string(from: source.date)
    }

    /// "14 12 '26", as a camera stamps a photo.
    var stampDate: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d M ''yy"
        return formatter.string(from: source.date)
    }
}
