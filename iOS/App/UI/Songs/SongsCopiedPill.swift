import SwiftUI

/// A link copied in another app, at the bottom of the songs face (Copied links in Settings): its cover, name, kind and
/// artist. A tap downloads a song and opens a list in Add a Link, and a song's context menu opens it there too. Beside Record and the glass button while the
/// controls are closed, as tall as a button, and above the buttons while they are open, with room for a larger cover.
/// While the link is read, which can take seconds over the network, it shows the site and the kind that the link's
/// address tells.
struct SongsCopiedPill: View {
    let copied: CopiedLink
    let state: SongsState
    let wide: Bool
    let glass: Namespace.ID

    var body: some View {
        let job = state.link?.url == copied.target ? state.link : nil
        let failed = job?.failed == true
        let progress = job?.progress
        let done = copied.started && !failed && job == nil
        let reading = copied.details == nil
        let list = copied.details.map { $0.song == nil } ?? false
        // A song that the library has plays from there.
        let inLibrary = copied.details?.song.flatMap { state.librarySong(for: $0) } != nil
        let cover: CGFloat = wide ? 48 : 36
        let (coverRadius, pillRadius) = radii
        // The whole pill is the button: a tap does what its mark stands for.
        // A tap does nothing while the link is read or its song downloads; the pill stays as it is rather than
        // greying out.
        Button { if progress == nil, !reading { state.downloadCopied() } } label: {
            HStack(spacing: 10) {
                SongsLinkCover(address: copied.details?.cover, size: cover, radius: coverRadius)
                    .overlay(alignment: .bottomTrailing) {
                        // The closed pill has the room of one title, so its download mark sits on the cover.
                        if !wide {
                            mark(progress: progress, failed: failed, inLibrary: inLibrary, list: list, reading: reading, side: 20)
                                .offset(x: 5, y: 5)
                        }
                    }
                VStack(alignment: .leading, spacing: wide ? 4 : 1) {
                    Text(copied.details?.title ?? String(localized: "Reading link…"))
                        .themeFont(wide ? 16 : 15, .bold)
                        .foregroundStyle(failed ? Theme.failedText : Theme.ink)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if wide { Pill(text: copied.kind) }
                        if wide, reading {
                            Pill(text: copied.site)
                        } else {
                            Text(line)
                                .themeFont(13)
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if wide { mark(progress: progress, failed: failed, inLibrary: inLibrary, list: list, reading: reading, side: 36) }
            }
            .padding(.leading, wide ? 8 : 6)
            .padding(.trailing, wide ? 6 : 12)
            .frame(height: wide ? 64 : SongsFloatingControls.size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: pillRadius, style: .continuous))
        .glassEffectID("copied", in: glass)
        .contextMenu {
            if !list, !reading { Button("Show in Add a Link", systemImage: SongsFloatingControls.linkSymbol) { state.openCopied() } }
            Button("Dismiss", systemImage: "xmark") { state.dismissCopied() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(reading
            ? Text("Reading \(copied.kind) link from \(copied.site)")
            : Text("\(failed ? "Retry" : inLibrary ? "Play" : list ? "Show" : "Download") \(copied.details?.title ?? "")"))
        .accessibilityIdentifier("copied-download")
        .overlay(alignment: .topLeading) { dismiss }
        .onChange(of: done) { _, done in
            if done { state.dismissCopied() }
        }
    }

    /// The cover's corners and the pill's share a centre: the cover's radius is the pill's less the space around the
    /// cover (8 points in the wide pill, 6 in the closed one), so the closed pill's cover is a circle.
    private var radii: (cover: CGFloat, pill: CGFloat) {
        let pill: CGFloat = wide ? 22 : SongsFloatingControls.size / 2
        return (pill - (wide ? 8 : 6), pill)
    }

    /// `Album · Artist`, or under a wide pill, whose kind shows in a pill, `Artist · 12 songs`. While the link is read,
    /// `Playlist · YouTube Music`.
    private var line: String {
        var parts: [String] = []
        if !wide { parts.append(copied.kind) }
        guard let details = copied.details else {
            parts.append(copied.site)
            return parts.joined(separator: " · ")
        }
        if let artist = details.artist, !artist.isEmpty { parts.append(artist) }
        if wide, details.kind == .list, let count = details.count ?? details.entries?.count {
            parts.append(count == 1 ? "1 song" : "\(spacedCount(count)) songs")
        }
        return parts.joined(separator: " · ")
    }

    /// The honey circle with a download arrow, Play for a song of the library or a chevron for a list, which opens in
    /// Add a Link, and a red Retry after a failure. While the link is read or its song downloads, the circle keeps its
    /// arrow, a dark ring inside it shows the part done, and it pulses and glows slowly, so the pill looks busy even
    /// while the ring stands still.
    private func mark(progress: Double?, failed: Bool, inLibrary: Bool, list: Bool, reading: Bool, side: CGFloat) -> some View {
        SongsCopiedMark(progress: progress, failed: failed, busy: reading || progress != nil,
                        symbol: failed ? "arrow.clockwise" : inLibrary ? "play.fill" : list ? "chevron.right"
                            : side < 30 ? "arrow.down" : SongsFloatingControls.linkSymbol,
                        side: side)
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

/// The copied link pill's mark: the honey circle with its symbol, and while busy, the part done in a ring inside it
/// (a turning quarter while that isn't known) with a slow pulse and glow.
private struct SongsCopiedMark: View {
    let progress: Double?
    let failed: Bool
    let busy: Bool
    let symbol: String
    let side: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false

    var body: some View {
        let line: CGFloat = side < 30 ? 2 : 2.5
        let glow = busy && (lit || reduceMotion)
        ZStack {
            Circle().fill(failed ? Theme.redTint : SongsPalette.honey)
            if busy {
                Circle()
                    .strokeBorder(SongsPalette.honeyInk.opacity(0.15), lineWidth: line)
                if let progress {
                    Circle()
                        .inset(by: line / 2)
                        .trim(from: 0, to: max(0.04, min(1, progress)))
                        .stroke(SongsPalette.honeyInk, style: StrokeStyle(lineWidth: line, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.2), value: progress)
                } else {
                    SongsCopiedSpinner(line: line)
                }
            }
            Image(systemName: symbol)
                .font(.system(size: side * (busy ? 0.4 : 0.45), weight: .bold))
                .foregroundStyle(failed ? Theme.redText : SongsPalette.honeyInk)
        }
        .frame(width: side, height: side)
        .scaleEffect(busy && lit && !reduceMotion ? 1.07 : 1)
        .shadow(color: SongsPalette.honey.opacity(glow ? 0.85 : 0), radius: glow ? side * 0.3 : 0)
        .shadow(color: side < 30 ? Theme.shadow : .clear, radius: 2, y: 1)
        .onChange(of: busy, initial: true) { _, busy in
            guard busy else {
                withAnimation(.easeOut(duration: 0.2)) { lit = false }
                return
            }
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { lit = true }
        }
    }
}

/// A dark quarter that turns inside the honey circle while the link is read.
private struct SongsCopiedSpinner: View {
    let line: CGFloat
    @State private var turning = false

    var body: some View {
        Circle()
            .inset(by: line / 2)
            .trim(from: 0, to: 0.25)
            .stroke(SongsPalette.honeyInk, style: StrokeStyle(lineWidth: line, lineCap: .round))
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 1.2).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
    }
}
