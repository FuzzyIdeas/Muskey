import SwiftUI

/// A link copied in another app, at the bottom of the songs face (Copied links in Settings): its cover, name, kind and
/// artist. A tap downloads it, and its context menu opens it in Add a Link. Beside Record and the glass button while the
/// controls are closed, as tall as a button, and above the buttons while they are open, with room for a larger cover.
struct SongsCopiedPill: View {
    let copied: CopiedLink
    let state: SongsState
    let wide: Bool
    let glass: Namespace.ID

    var body: some View {
        let job = state.link?.url == copied.target ? state.link : nil
        let adding = state.addingAlbum?.url == copied.url ? state.addingAlbum : nil
        let failed = job?.failed == true || adding?.failed == true
        let progress: Double? = job?.progress ?? adding.flatMap { adding in
            guard adding.running else { return nil }
            guard let status = adding.status, status.total > 0 else { return 0 }
            return Double(status.completed) / Double(status.total)
        }
        let done = copied.started && !failed && job == nil && (adding == nil || adding?.added == true)
        // A song that the library has plays from there.
        let inLibrary = copied.details.song.flatMap { state.librarySong(for: $0) } != nil
        let cover: CGFloat = wide ? 48 : 36
        // The whole pill downloads: a tap starts the download that its button stands for.
        Button { state.downloadCopied() } label: {
            HStack(spacing: 10) {
                SongsLinkCover(address: copied.details.cover, size: cover, radius: wide ? 10 : 8)
                    .overlay(alignment: .bottomTrailing) {
                        // The closed pill has the room of one title, so its download mark sits on the cover.
                        if !wide {
                            mark(progress: progress, failed: failed, inLibrary: inLibrary, side: 20)
                                .offset(x: 5, y: 5)
                        }
                    }
                VStack(alignment: .leading, spacing: wide ? 4 : 1) {
                    Text(copied.details.title)
                        .themeFont(wide ? 16 : 15, .bold)
                        .foregroundStyle(failed ? Theme.failedText : Theme.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if wide { Pill(text: copied.kind) }
                        Text(line)
                            .themeFont(13)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if wide { mark(progress: progress, failed: failed, inLibrary: inLibrary, side: 36) }
            }
            .padding(.leading, wide ? 8 : 6)
            .padding(.trailing, wide ? 6 : 12)
            .frame(height: wide ? 64 : SongsFloatingControls.size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(progress != nil)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: wide ? 22 : SongsFloatingControls.size / 2, style: .continuous))
        .glassEffectID("copied", in: glass)
        .contextMenu {
            Button("Show in Add a Link", systemImage: SongsFloatingControls.linkSymbol) { state.openCopied() }
            Button("Dismiss", systemImage: "xmark") { state.dismissCopied() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(failed ? "Retry" : inLibrary ? "Play" : "Download") \(copied.details.title)"))
        .accessibilityIdentifier("copied-download")
        // An album that adds keeps its Stop in Add a Link, where its Keep and Delete question shows.
        .overlay(alignment: .topLeading) {
            if adding?.running != true || !copied.started { dismiss }
        }
        .onChange(of: done) { _, done in
            if done { state.dismissCopied() }
        }
    }

    /// `Album · Artist`, or under a wide pill, whose kind shows in a pill, `Artist · 12 songs`.
    private var line: String {
        var parts: [String] = []
        if !wide { parts.append(copied.kind) }
        if let artist = copied.details.artist, !artist.isEmpty { parts.append(artist) }
        if wide, copied.details.kind == .list, let count = copied.details.count ?? copied.details.entries?.count {
            parts.append(count == 1 ? "1 song" : "\(spacedCount(count)) songs")
        }
        return parts.joined(separator: " · ")
    }

    /// The honey circle with the Add a Link symbol, or Play for a song of the library, a ring while the download runs,
    /// and a red Retry after it failed.
    private func mark(progress: Double?, failed: Bool, inLibrary: Bool, side: CGFloat) -> some View {
        let line: CGFloat = side < 30 ? 2.5 : 3
        return ZStack {
            if let progress {
                Circle().fill(Theme.card)
                Circle().stroke(Theme.fill, lineWidth: line)
                Circle()
                    .trim(from: 0, to: max(0.04, progress))
                    .stroke(SongsPalette.honey, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: progress)
            } else {
                Circle().fill(failed ? Theme.redTint : SongsPalette.honey)
                Image(systemName: failed ? "arrow.clockwise" : inLibrary ? "play.fill" : side < 30 ? "arrow.down" : SongsFloatingControls.linkSymbol)
                    .font(.system(size: side * 0.45, weight: .bold))
                    .foregroundStyle(failed ? Theme.redText : SongsPalette.honeyInk)
            }
        }
        .frame(width: side, height: side)
        .shadow(color: side < 30 ? Theme.shadow : .clear, radius: 2, y: 1)
    }

    private var dismiss: some View {
        Button { state.dismissCopied() } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(Theme.muted)
                .frame(width: 20, height: 20)
                .background(Theme.card, in: .circle)
                .shadow(color: Theme.shadow, radius: 3, y: 1)
                .frame(width: 32, height: 32)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .offset(x: -12, y: -12)
        .accessibilityLabel("Dismiss copied link")
        .accessibilityIdentifier("copied-dismiss")
    }
}
