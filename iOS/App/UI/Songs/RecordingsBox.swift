import SwiftUI
import UIKit

/// The Recordings box among the albums: one swipe back from the first album in the vinyl cabinet, and on a shelf of its
/// own above the albums in the grid. It shows the three newest recordings fanned on it and how many there are, and a
/// tap opens Recordings on the recording screen. It shows only while there is a recording.
struct RecordingsBox: Equatable {
    /// The three newest recordings, newest first.
    let newest: [StudioRecording]
    let count: Int

    /// The recordings as the studio lists them, newest first. Nil without any.
    init?(_ recordings: [StudioRecording]) {
        guard !recordings.isEmpty else { return nil }
        newest = Array(recordings.prefix(3))
        count = recordings.count
    }

    /// "12 recordings", or "1 recording".
    var countText: String { count == 1 ? "1 recording" : "\(spacedCount(count)) recordings" }

    /// What VoiceOver reads for the box in front of the vinyl cabinet.
    var voiceValue: String { "Recordings, \(countText)" }

    /// Everything that the drawing depends on, so its picture is drawn again only when one of them changes.
    var key: String {
        let rows = newest.map { r in
            "\(r.id)|\(r.name)|\(Int(r.duration))|\(Int(r.date.timeIntervalSince1970))|\(r.isNew)|\(r.parts)|\(r.peaks.count)|\(Int(r.peaks.reduce(0, +) * 100))"
        }
        return rows.joined(separator: "\u{1F}") + "\u{1F}\(count)"
    }
}

extension StudioRecording {
    /// The sleeve that a recording shows until it gets one of its own: one of the drawn styles, picked from its id, so it
    /// stays the same on every redraw and after a relaunch. The Photo style needs a photo of the session, which a
    /// recording doesn't have.
    var boxSleeve: SessionSleeve {
        let hash = Self.stableHash(id)
        let drawn = SessionSleeve.Style.allCases.filter { $0 != .photo }
        return SessionSleeve(style: drawn[Int(hash % UInt64(drawn.count))], seed: Int((hash >> 32) % 3))
    }

    /// FNV-1a over the bytes of a text. Swift's `hashValue` is seeded again on every launch, which would give the
    /// recording another sleeve each time.
    static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
        return hash
    }

    /// What its sleeve draws: the loudness from its small waveform, as music where it has sound and as silence where it
    /// has none. The kinds that were heard are kept in its project, which the list doesn't read.
    var sleeveSource: SessionSleeveSource {
        let levels = peaks.isEmpty ? [Float](repeating: 0.5, count: 48) : peaks.map { min(1, max(0, $0)) }
        let kinds = levels.map { $0 < 0.02 ? SoundKind.silence : .music }
        let length = max(duration, 1)
        let cell = length / Double(kinds.count)
        var parts: [SessionSleeveSource.Part] = []
        var start = 0
        for i in 1 ... kinds.count where i == kinds.count || kinds[i] != kinds[start] {
            parts.append(SessionSleeveSource.Part(range: Double(start) * cell ... Double(i) * cell, kind: kinds[start]))
            start = i
        }
        return SessionSleeveSource(duration: length, kinds: kinds, levels: levels, parts: parts, tracks: max(1, self.parts), date: date)
    }
}

/// The box: a dark card with the newest recordings fanned on it, the newest on top, each on its sleeve and with a New
/// badge while it never played. In the vinyl cabinet the name and the count are printed at its foot. The colours are
/// fixed, as on a cover, so it looks the same in light and dark mode.
struct RecordingsBoxArt: View {
    let box: RecordingsBox
    /// The name and the count at the foot. The grid's smaller sleeve has the count under it instead.
    let labelled: Bool

    /// The turn and the height of the middle of each sleeve, as a share of the box, from the one at the back.
    private static let fan: [(degrees: Double, y: CGFloat)] = [(-9, 0.37), (-2, 0.4), (6, 0.43)]
    /// The share of the box that a sleeve on it covers.
    private static let sleeveShare: CGFloat = 0.56
    static let top = Color(red: 0.227, green: 0.173, blue: 0.188)
    static let bottom = Color(red: 0.122, green: 0.094, blue: 0.106)
    static let dot = Color(red: 0.878, green: 0.282, blue: 0.235)

    var body: some View {
        GeometryReader { space in
            let s = min(space.size.width, space.size.height)
            // The oldest of the three at the back, so the newest lies on top.
            let shown = Array(box.newest.prefix(Self.fan.count).reversed())
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Self.top, Self.bottom], startPoint: .top, endPoint: .bottom)
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, recording in
                    let slot = Self.fan[Self.fan.count - shown.count + index]
                    sleeve(recording, width: s * Self.sleeveShare)
                        .rotationEffect(.degrees(slot.degrees))
                        .shadow(color: .black.opacity(0.45), radius: s * 0.02, y: s * 0.01)
                        .position(x: s * 0.5, y: s * slot.y)
                }
                if labelled { label(s) }
            }
            .frame(width: s, height: s)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private func sleeve(_ recording: StudioRecording, width w: CGFloat) -> some View {
        SessionSleeveArt(source: recording.sleeveSource, sleeve: recording.boxSleeve, name: recording.name)
            .frame(width: w, height: w)
            .clipShape(.rect(cornerRadius: w * 0.02))
            .overlay(alignment: .bottomTrailing) {
                if recording.isNew { newBadge(w) }
            }
    }

    /// In the app's honey rather than red, which marks what failed.
    private func newBadge(_ w: CGFloat) -> some View {
        Text("New")
            .font(.system(size: w * 0.075, weight: .heavy, design: .rounded))
            .foregroundStyle(SongsPalette.honeyInk)
            .lineLimit(1)
            .padding(.horizontal, w * 0.045)
            .padding(.vertical, w * 0.014)
            .background(SongsPalette.honey, in: .capsule)
            .padding(w * 0.06)
    }

    private func label(_ s: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: s * 0.012) {
            HStack(spacing: s * 0.028) {
                Circle()
                    .fill(Self.dot)
                    .frame(width: s * 0.056, height: s * 0.056)
                Text("Recordings")
                    .font(.system(size: s * 0.085, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
            }
            Text(box.countText)
                .font(.system(size: s * 0.05, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
        }
        .lineLimit(1)
        .padding(.leading, s * 0.065)
        .padding(.bottom, s * 0.05)
        .frame(width: s, height: s, alignment: .bottomLeading)
    }
}

/// The box drawn once into a picture for the vinyl cabinet, which then only moves with the sleeves on the frames of a
/// riffle, as their covers do.
@MainActor
enum RecordingsBoxPicture {
    private static var cache: [String: UIImage] = [:]

    /// The key of the picture of `box` for sleeves `side` points wide on a screen of `scale`.
    static func key(_ box: RecordingsBox, side: CGFloat, scale: CGFloat) -> String {
        "\(box.key)|\(Int(side * 4))|\(Int(scale))"
    }

    static func image(_ box: RecordingsBox, side: CGFloat, scale: CGFloat) -> UIImage? {
        let key = key(box, side: side, scale: scale)
        if let image = cache[key] { return image }
        let renderer = ImageRenderer(content: RecordingsBoxArt(box: box, labelled: true).frame(width: side, height: side))
        renderer.scale = scale
        renderer.isOpaque = true
        guard let image = renderer.uiImage else { return nil }
        // An older box never shows again, so a few pictures are enough: a portrait and a landscape one.
        if cache.count >= 4 { cache.removeAll() }
        cache[key] = image
        return image
    }
}

/// The box among the cabinet's sleeves, with the same soft shadow under it, drawn from its picture.
struct SleeveFlowBoxFace: View, Equatable {
    let image: UIImage
    let side: CGFloat
    let radius: CGFloat
    var shadow = true

    static func == (a: Self, b: Self) -> Bool {
        a.image === b.image && a.side == b.side && a.radius == b.radius && a.shadow == b.shadow
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if shadow {
                SleeveFlowShadow(width: side, height: side, corner: radius, blur: side * 0.035, y: side * 0.025)
            }
            Image(uiImage: image)
                .resizable()
                .frame(width: side, height: side)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
        }
        .frame(width: side, height: side)
    }
}

/// Recordings at the start of the top shelf above the albums in the grid: the box as one sleeve with the count under it.
/// A tap opens Recordings, as the box does in the vinyl cabinet.
struct SongsRecordingsShelf: View {
    let box: RecordingsBox
    let layout: SongsSleeveLayout
    var title = "Recordings"
    @Environment(AppModel.self) private var model

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SongsSleeve.radius, style: .continuous)
        Section {
            Button {
                Haptics.tap()
                model.openRecordingScreen(onList: true)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    RecordingsBoxArt(box: box, labelled: false)
                        .frame(width: layout.sleeve, height: layout.sleeve)
                        .clipShape(shape)
                        .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
                        .modifier(SongsShadow(on: true, radius: layout.sleeve * 0.035, y: layout.sleeve * 0.025))
                        .padding(.bottom, 6)
                    Text(box.countText)
                        .font(Theme.font(13, .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
                .frame(width: layout.tile, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SongsPressStyle())
            .accessibilityLabel("Recordings")
            .accessibilityValue(box.countText)
            .accessibilityIdentifier("recordings-box")
            // Lined up with the rows of sleeves under it, which take the same room above and below a section's only row.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
            .padding(.bottom, 18)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } header: {
            SongsHeader(title)
        }
        .listSectionSpacing(.compact)
    }
}
