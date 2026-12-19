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
    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var sharpImage: UIImage?

    /// The cover in memory already: the worn one, or until it is drawn, the plain one.
    private var cached: UIImage? {
        guard let song else { return nil }
        return wear.flatMap { model.artwork.cachedWorn(song, wear: $0) } ?? model.artwork.cachedThumbnail(song)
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
        .task(id: model.coverRequest(song) + (wear.map { "|" + $0.id } ?? "")) {
            guard let song else { return }
            if let wear {
                image = await model.artwork.wornThumbnail(for: song, wear: wear)
            } else {
                image = await model.artwork.thumbnail(for: song)
            }
        }
        .task(id: sharp ? model.coverRequest(song) + (wear.map { "|" + $0.id } ?? "") : "") {
            // A sleeve that moves out of the front lets go of the large cover, which only the front one keeps.
            guard sharp, let song, size * displayScale > CGFloat(ArtworkStore.smallPixels) * 1.2 else { return sharpImage = nil }
            sharpImage = nil
            sharpImage = if let wear { await model.artwork.wornImage(for: song, wear: wear) } else { await model.artwork.image(for: song) }
        }
        .accessibilityHidden(true)
    }
}

/// A small record with the cover as its label, drawn like the web remote's `.record`: grooves on vinyl, a ring
/// around the label, the spindle and a fixed sheen. It spins while its song plays.
struct SongsRecord: View {
    let song: Song?
    var size: CGFloat = 72
    var spinning = false
    /// Off for the record of the sleeve flow, which moves on every frame of a riffle.
    var shadow = true
    @Environment(AppModel.self) private var model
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
        .modifier(SongsShadow(on: shadow, radius: size * 0.06, y: size * 0.04, composite: false))
        .task(id: model.coverRequest(song)) {
            guard let song else { return }
            image = model.artwork.cachedThumbnail(song)
            if image == nil { image = await model.artwork.thumbnail(for: song) }
        }
        .accessibilityHidden(true)
    }

    /// One turn every 7 seconds, as the web remote's spin.
    private func angle(at date: Date) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 7) / 7 * 360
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
            Canvas { context, canvas in
                let r = canvas.width / 2
                let center = CGPoint(x: r, y: r)
                func circle(_ radius: CGFloat) -> Path {
                    Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                }
                context.fill(circle(r), with: .color(Theme.vinyl))
                var groove = r * 0.58
                while groove < r - 1 {
                    context.stroke(circle(groove), with: .color(Theme.groove), lineWidth: 0.8)
                    groove += 2.4
                }
                context.stroke(circle(r * 0.62), with: .color(.white.opacity(0.04)), lineWidth: 0.6)
                // The web remote's inset rim, a little stronger, because the vinyl is nearly as dark as the page in dark mode.
                context.stroke(circle(r - 0.75), with: .color(.white.opacity(0.1)), lineWidth: 1.5)
            }
            label
                .frame(width: size * 0.54, height: size * 0.54)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color(white: 0, opacity: 0.35), lineWidth: max(1.5, size * 0.02)))
            Circle()
                .fill(Theme.background)
                .frame(width: max(3, size * 0.045), height: max(3, size * 0.045))
                .shadow(color: Color(white: 0, opacity: 0.5), radius: 0.5, y: 0.5)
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

extension SongsKeyName {
    /// The key whose name is the widest in the font of the lists. A column of keys takes its width, so that the letter
    /// of every key starts on the same line down the list: C, Cm and C♯m alike.
    static let widest: MusicKey = {
        func rounded(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
            let font = UIFont.systemFont(ofSize: size, weight: weight)
            return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? font
        }
        let name = rounded(13, .bold), mode = rounded(10, .semibold)
        func width(_ key: MusicKey) -> CGFloat {
            (key.tonicName as NSString).size(withAttributes: [.font: name]).width
                + (key.minor ? ("m" as NSString).size(withAttributes: [.font: mode]).width : 0)
        }
        let keys = (0 ..< 12).flatMap { [MusicKey(tonic: $0, minor: false), MusicKey(tonic: $0, minor: true)] }
        return keys.max { width($0) < width($1) } ?? MusicKey(tonic: 8, minor: true)
    }()
}

/// A key in a column of keys: as wide as the widest key name, with the name on the left.
struct SongsKeyColumn<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .leading) {
            SongsKeyName(key: SongsKeyName.widest).hidden()
            content
        }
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

/// The key pill of a song row: the key it plays in, with the saved shift in a honey chip, like the web remote's
/// `.pill .shift`.
struct SongsKeyPill: View {
    let key: MusicKey
    var shift = 0
    /// In a list of songs: the name takes the width of the widest key and the shift goes before it, so the letter of
    /// every key starts on the same line down the list.
    var column = false

    var body: some View {
        HStack(spacing: 4) {
            if column {
                chip
                SongsKeyColumn { SongsKeyName(key: key.transposed(shift)) }
            } else {
                SongsKeyName(key: key.transposed(shift))
                chip
            }
        }
        .themeFont(13, .bold)
        .foregroundStyle(Theme.ink)
        .padding(.leading, column && shift != 0 ? 4 : 9)
        .padding(.trailing, !column && shift != 0 ? 4 : 9)
        .frame(height: 24)
        .background(Theme.fill, in: .capsule)
        .fixedSize()
    }

    @ViewBuilder private var chip: some View {
        if shift != 0 {
            Text(shift > 0 ? "+\(shift)" : "−\(-shift)")
                .themeFont(11, .bold)
                .foregroundStyle(SongsPalette.honeyInk)
                .padding(.horizontal, 5)
                .frame(height: 17)
                .background(SongsPalette.honey, in: .rect(cornerRadius: 8, style: .continuous))
        }
    }
}

/// A section label of the songs face, like the web remote's `.section > .label`.
struct SongsHeader<Trailing: View>: View {
    let text: String
    var trailing: () -> Trailing
    /// The heading's identifier for UI tests, where its words alone could match a pill with the same words.
    var id: String?

    init(_ text: String, id: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.text = text
        self.id = id
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .themeFont(13, .semibold)
                .foregroundStyle(Theme.muted.opacity(0.8))
                .textCase(nil)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(id ?? "")
            Spacer(minLength: 0)
            trailing()
        }
        .frame(minHeight: 28)
    }
}

extension SongsHeader where Trailing == EmptyView {
    init(_ text: String) {
        self.text = text
        trailing = { EmptyView() }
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
