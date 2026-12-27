import SwiftUI
import UIKit

/// Theme's honey colours as SwiftUI colours. The overloads take either a UIColor or a Color, so these keep
/// compiling whichever one Theme declares.
enum SongsPalette {
    static func color(_ color: UIColor) -> Color { Color(uiColor: color) }
    static func color(_ color: Color) -> Color { color }

    static let honey = color(Theme.honey)
    static let honeyInk = color(Theme.honeyInk)
    /// The web remote's green status dot.
    static let connected = Color(Theme.oklch(0.72, 0.17, 150))
}

/// A song's cover: the album art, or the web remote's empty cover (a soft fill with a note) when there is none. With
/// `wear`, the riffle's sleeves show the cover with the styles of their sleeve drawn in.
struct SongsCover: View {
    let song: Song?
    var size: CGFloat = 44
    var radius: CGFloat = 10
    var wear: SleeveWear?
    /// The sleeve in front of the riffle, which shows larger than the small cover: it loads the cover at full size.
    var sharp = false
    @Environment(\.covers) private var covers
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var sharpImage: UIImage?

    /// The cover in memory already: the worn one, or until it is drawn, the plain one.
    private var cached: UIImage? {
        guard let song, let artwork = covers?.artwork else { return nil }
        return wear.flatMap { artwork.cachedWorn(song, wear: $0) } ?? artwork.cachedThumbnail(song)
    }

    var body: some View {
        ZStack {
            if let image = sharpImage ?? image ?? cached {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Theme.fill
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.55))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .task(id: request + (wear.map { "|" + $0.id } ?? "")) {
            guard let song, let artwork = covers?.artwork else { return }
            if let wear {
                image = await artwork.wornThumbnail(for: song, wear: wear)
            } else {
                image = await artwork.thumbnail(for: song)
            }
        }
        .task(id: sharp ? request + (wear.map { "|" + $0.id } ?? "") : "") {
            // A sleeve that moves out of the front lets go of the large cover, which only the front one keeps.
            guard sharp, let song, let artwork = covers?.artwork, size * displayScale > CGFloat(ArtworkStore.smallPixels) * 1.2
            else { return sharpImage = nil }
            sharpImage = nil
            sharpImage = if let wear { await artwork.wornImage(for: song, wear: wear) } else { await artwork.image(for: song) }
        }
        .accessibilityHidden(true)
    }

    private var request: String { covers?.coverRequest(song) ?? "" }
}

/// A small record with the cover as its label, drawn like the web remote's `.record`: grooves on vinyl, a ring
/// around the label, the spindle and a fixed sheen. It spins while its song plays.
struct SongsRecord: View {
    let song: Song?
    var size: CGFloat = 72
    var spinning = false
    /// Off for the record of the sleeve flow, which moves on every frame of a riffle.
    var shadow = true
    @Environment(\.covers) private var covers
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The player covers the songs face: the record stops turning until it shows again.
    @Environment(\.pageCovered) private var covered
    @State private var image: UIImage?

    var body: some View {
        let turning = spinning && !reduceMotion
        ZStack {
            // Only the angle changes on each frame. The disc is a view of its own with the same size and image, so
            // SwiftUI doesn't draw its grooves again for every new angle.
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !turning || covered)) { context in
                SongsDisc(size: size, image: image)
                    .rotationEffect(.degrees(turning ? angle(at: context.date) : 0))
            }
            AngularGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .clear, location: 0.06),
                .init(color: .white.opacity(0.13), location: 0.12), .init(color: .clear, location: 0.2),
                .init(color: .clear, location: 0.5), .init(color: .white.opacity(0.1), location: 0.62),
                .init(color: .clear, location: 0.7), .init(color: .clear, location: 1),
            ], center: .center, angle: .degrees(-50))
                .clipShape(Circle())
                .allowsHitTesting(false)
        }
        .frame(width: size, height: size)
        // A picture blurred once, as under the sleeves: a live shadow fell on each layer of the record, and was drawn
        // offscreen again on every frame of a scroll.
        .background {
            if shadow { SleeveFlowShadow(width: size, height: size, circle: true, blur: size * 0.06, y: size * 0.04) }
        }
        .task(id: covers?.coverRequest(song) ?? "") {
            guard let song, let artwork = covers?.artwork else { return }
            image = artwork.cachedThumbnail(song)
            if image == nil { image = await artwork.thumbnail(for: song) }
        }
        .accessibilityHidden(true)
    }

    /// One turn every 7 seconds, as the web remote's spin.
    private func angle(at date: Date) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 7) / 7 * 360
    }
}

/// The vinyl and grooves of a small record, drawn once for each size and appearance and then shown as a picture. A
/// Canvas drew some twenty grooves again for every record that scrolled into the grid.
struct SongsVinyl: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var scale

    @MainActor private static var cache: [String: UIImage] = [:]

    var body: some View {
        Image(uiImage: Self.image(size: size, scale: scale, dark: colorScheme == .dark))
            .resizable()
            .frame(width: size, height: size)
    }

    @MainActor static func image(size: CGFloat, scale: CGFloat, dark: Bool) -> UIImage {
        let key = "\(Int(size * 4))|\(Int(scale))|\(dark)"
        if let image = cache[key] { return image }
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let vinyl = UIColor(Theme.vinyl).resolvedColor(with: traits)
        let groove = UIColor(Theme.groove).resolvedColor(with: traits)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
            let cg = context.cgContext
            let r = size / 2
            func circle(_ radius: CGFloat) -> CGRect { CGRect(x: r - radius, y: r - radius, width: radius * 2, height: radius * 2) }
            cg.setFillColor(vinyl.cgColor)
            cg.fillEllipse(in: circle(r))
            cg.setStrokeColor(groove.cgColor)
            cg.setLineWidth(0.8)
            var radius = r * 0.58
            while radius < r - 1 {
                cg.strokeEllipse(in: circle(radius))
                radius += 2.4
            }
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.04).cgColor)
            cg.setLineWidth(0.6)
            cg.strokeEllipse(in: circle(r * 0.62))
            // The web remote's inset rim, a little stronger, because the vinyl is nearly as dark as the page in dark mode.
            cg.setStrokeColor(UIColor(white: 1, alpha: 0.1).cgColor)
            cg.setLineWidth(1.5)
            cg.strokeEllipse(in: circle(r - 0.75))
        }
        cache[key] = image
        return image
    }
}

/// The small record's vinyl, grooves and label, drawn like the web remote's `.record`.
struct SongsDisc: View, Equatable {
    let size: CGFloat
    let image: UIImage?
    /// The colours of a label with nothing printed on it, top to bottom, used when there is no image.
    var blank: [Color] = []

    var body: some View {
        ZStack {
            SongsVinyl(size: size)
            label
                .frame(width: size * 0.54, height: size * 0.54)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color(white: 0, opacity: 0.35), lineWidth: max(1.5, size * 0.02)))
            // The spindle's shadow is a dark dot half a point lower, rather than a live shadow drawn on every frame.
            Circle()
                .fill(Theme.background)
                .frame(width: max(3, size * 0.045), height: max(3, size * 0.045))
                .background { Circle().fill(Color(white: 0, opacity: 0.5)).offset(y: 0.5) }
        }
    }

    @ViewBuilder private var label: some View {
        if let image {
            Image(uiImage: image).resizable().scaledToFill()
        } else if !blank.isEmpty {
            LinearGradient(colors: blank, startPoint: .top, endPoint: .bottom)
        } else {
            // A plain honey label, like the record in the Song title pictures, when the song has no cover.
            SongsPalette.honey
        }
    }

    static func == (a: SongsDisc, b: SongsDisc) -> Bool { a.size == b.size && a.image === b.image && a.blank == b.blank }
}

/// The key of a song, as the HUD writes it: the tonic, its sharp or flat faded, and a small m for minor.
struct SongsKeyName: View {
    let key: MusicKey

    var body: some View {
        let name = key.tonicName
        let tonic = String(name.prefix(1))
        let accidental = String(name.dropFirst())
        let minor = key.minor
        return Text("\(Text(verbatim: tonic))\(Text(verbatim: accidental).foregroundStyle(Theme.ink.opacity(0.45)))\(Text(verbatim: minor ? "m" : "").font(Theme.font(10, .semibold)).foregroundStyle(Theme.ink.opacity(0.72)))")
    }
}

/// The key of a song in a list, in the Letterpress style: no background, larger than the title and in a lighter ink, with a
/// light edge under the letters, or a dark one over them in the dark. A shifted key is honey, with its shift raised after
/// it. The column is as wide as the widest key, so the letter of every key starts on the same line: C, Cm and C♯m alike.
struct SongsKeyPress: View {
    let key: MusicKey
    var shift = 0
    var size: CGFloat = 19
    /// The edge of the letters. The track lists of an album leave it out and draw the key smaller, in a stronger ink.
    var pressed = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Self.column(size: size) { Self.name(key.transposed(shift), shift: shift, size: size, ink: pressed ? 0.62 : 0.7) }
            .shadow(color: pressed ? scheme == .dark ? .black.opacity(0.75) : .white.opacity(0.95) : .clear,
                    radius: 0, y: scheme == .dark ? -1 : 1)
    }

    /// A place in the column of keys, for a key or for what holds its place while the key is read.
    static func column(size: CGFloat = 19, @ViewBuilder _ content: () -> some View) -> some View {
        ZStack(alignment: .leading) {
            name(widest(size), shift: 2, size: size).hidden()
            content()
        }
        .fixedSize()
    }

    private static func name(_ key: MusicKey, shift: Int, size: CGFloat, ink opacity: Double = 0.62) -> Text {
        let ink = shift != 0 ? Theme.honeyText : Theme.ink.opacity(opacity)
        let name = key.tonicName
        let letter = Text(verbatim: String(name.prefix(1))).foregroundStyle(ink)
        let accidental = Text(verbatim: String(name.dropFirst())).foregroundStyle(ink.opacity(0.45))
        let mode = Text(verbatim: key.minor ? "m" : "").font(Theme.font(modeSize(size), .semibold)).foregroundStyle(ink.opacity(0.72))
        let raised = Text(verbatim: shift == 0 ? "" : shift > 0 ? " +\(shift)" : " −\(-shift)")
            .font(Theme.font(10, .heavy))
            .foregroundStyle(Theme.honeyText)
            .baselineOffset(size * 0.32)
        return Text("\(letter)\(accidental)\(mode)\(raised)").font(Theme.font(size, .semibold))
    }

    private static func modeSize(_ size: CGFloat) -> CGFloat { (size * 0.63).rounded() }

    /// The key whose name is the widest at `size`, measured once for each size.
    @MainActor private static var widestBySize: [CGFloat: MusicKey] = [:]

    @MainActor private static func widest(_ size: CGFloat) -> MusicKey {
        if let key = widestBySize[size] { return key }
        func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? font
        }
        let name = rounded(size, .semibold), mode = rounded(modeSize(size), .semibold)
        func width(_ key: MusicKey) -> CGFloat {
            (key.tonicName as NSString).size(withAttributes: [.font: name]).width
                + (key.minor ? ("m" as NSString).size(withAttributes: [.font: mode]).width : 0)
        }
        let keys = (0 ..< 12).flatMap { [MusicKey(tonic: $0, minor: false), MusicKey(tonic: $0, minor: true)] }
        let key = keys.max { width($0) < width($1) } ?? MusicKey(tonic: 8, minor: true)
        widestBySize[size] = key
        return key
    }
}

/// Three bars on the tile of the song that plays, which rise and fall while it plays and stand still while it is paused.
/// Only the row of the current song draws them, so the timeline redraws one small view.
struct SongsPlayingBars: View {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The height of each bar at rest, and the period and phase of its movement.
    private static let bars: [(rest: Double, period: Double, phase: Double)] = [(0.6, 0.9, 0.3), (1, 0.74, 1.9), (0.45, 1.1, 4.1)]

    var body: some View {
        let moving = playing && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.5) {
                ForEach(0 ..< Self.bars.count, id: \.self) { i in
                    let bar = Self.bars[i]
                    let level = moving ? 0.3 + 0.35 * (1 + sin(2 * .pi * t / bar.period + bar.phase)) : bar.rest
                    Capsule().frame(width: 3, height: 14 * level)
                }
            }
            .frame(height: 14, alignment: .bottom)
        }
        .foregroundStyle(Theme.honeyText)
        .accessibilityHidden(true)
    }
}

/// A number in a column of numbers: as wide as a number of `digits` digits, with the number on the right.
struct SongsNumberColumn<Content: View>: View {
    let digits: Int
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .trailing) {
            Text(verbatim: String(repeating: "0", count: max(1, digits))).hidden()
            content
        }
        .monospacedDigit()
    }
}

/// A key in a pill, with the saved shift in a honey chip, like the web remote's `.pill .shift`.
struct SongsKeyPill: View {
    let key: MusicKey
    var shift = 0

    var body: some View {
        HStack(spacing: 4) {
            SongsKeyName(key: key.transposed(shift))
            if shift != 0 {
                Text(shift > 0 ? "+\(shift)" : "−\(-shift)")
                    .themeFont(11, .bold)
                    .foregroundStyle(SongsPalette.honeyInk)
                    .padding(.horizontal, 5)
                    .frame(height: 17)
                    .background(SongsPalette.honey, in: .rect(cornerRadius: 8, style: .continuous))
            }
        }
        .themeFont(13, .bold)
        .foregroundStyle(Theme.ink)
        .padding(.leading, 9)
        .padding(.trailing, shift != 0 ? 4 : 9)
        .frame(height: 24)
        .background(Theme.fill, in: .capsule)
        .fixedSize()
    }
}

/// A section label of the songs face, like the web remote's `.section > .label`.
struct SongsHeader<Trailing: View>: View {
    let text: String
    var trailing: () -> Trailing
    /// The heading's identifier for UI tests, where its words alone could match a pill with the same words.
    var id: String?
    /// The size of its words: 13 on the iPhone and the iPad, larger on the Apple TV.
    var size: CGFloat = 13
    /// A symbol before its words, in a colour of its own.
    var symbol: (name: String, color: Color)?

    init(_ text: String, id: String? = nil, size: CGFloat = 13, symbol: (String, Color)? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.text = text
        self.id = id
        self.size = size
        self.symbol = symbol
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol.name)
                    .themeFont(size - 1, .semibold)
                    .foregroundStyle(symbol.color)
                    // The symbols differ in width, and the titles of the sections start at one place.
                    .frame(width: size + 3)
                    .padding(.trailing, -2)
                    .accessibilityHidden(true)
            }
            Text(text)
                .themeFont(size, .semibold)
                .foregroundStyle(Theme.muted.opacity(0.8))
                .textCase(nil)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(id ?? "")
            Spacer(minLength: 0)
            trailing()
        }
        .frame(minHeight: 28 * size / 13)
    }
}

extension SongsHeader where Trailing == EmptyView {
    init(_ text: String, id: String? = nil, size: CGFloat = 13, symbol: (String, Color)? = nil) {
        self.init(text, id: id, size: size, symbol: symbol) { EmptyView() }
    }
}

/// A small capsule button of the songs face (Retry, Download, Stop), tinted like the web remote's buttons.
struct SongsCapsuleButton: View {
    let title: String
    var systemImage: String?
    var tint: Color = Theme.fill
    var textColor: Color = Theme.ink
    var height: CGFloat = 30
    /// Whether the button widens to its share of the row, with its title centred.
    var fill = false
    /// The corner radius of a button that matches a cover's corners. Without one, the button is a capsule.
    var radius: CGFloat?
    var textSize: CGFloat = 14
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = buttonShape(radius)
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage { Image(systemName: systemImage).font(.system(size: min(height * 0.4, textSize), weight: .bold)) }
                Text(title).themeFont(textSize, .bold)
            }
            .fixedSize()
            .foregroundStyle(textColor)
            .opacity(isEnabled ? 1 : 0.45)
            .padding(.horizontal, 12)
            .frame(maxWidth: fill ? .infinity : nil)
            .frame(height: height)
            .background(tint, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: !fill, vertical: true)
    }
}

/// The ✕ beside a failed control, which puts it back as it was.
struct SongsDismissButton: View {
    /// What the ✕ does, for VoiceOver: a failure goes, or a download stops.
    var label = "Dismiss"
    var size: CGFloat = 30
    /// The corner radius beside buttons that match a cover's corners. Without one, the ✕ is a circle.
    var radius: CGFloat?
    let action: () -> Void

    var body: some View {
        let shape = buttonShape(radius)
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: size > 30 ? 13 : 11, weight: .bold))
                .foregroundStyle(Theme.muted)
                .frame(width: size, height: size)
                .background(Theme.fill, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A capsule, or a rounded rectangle for buttons that match a cover's corners.
func buttonShape(_ radius: CGFloat?) -> AnyShape {
    radius.map { AnyShape(RoundedRectangle(cornerRadius: $0, style: .continuous)) } ?? AnyShape(Capsule())
}

/// Counts of five digits and more grouped by a narrow no-break space, as everywhere in Muskey.
func spacedCount(_ n: Int) -> String {
    let digits = String(n)
    guard n >= 10000 else { return digits }
    var out = ""
    for (i, c) in digits.reversed().enumerated() {
        if i > 0, i % 3 == 0 { out.append("\u{202F}") }
        out.append(c)
    }
    return String(out.reversed())
}
