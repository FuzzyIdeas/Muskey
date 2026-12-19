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
        Button { state.downloadCopied() } label: {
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
                        .foregroundStyle(failed ? Theme.failedText : reading ? Theme.muted : Theme.ink)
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
        .disabled(progress != nil || reading)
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

    /// The cover's corners and the pill's, which share a centre: the pill's radius is the cover's plus the space
    /// around the cover (8 points in the wide pill, 6 in the closed one). Shots pass `--copied-radius=pill` for a less
    /// round pill or `--copied-radius=cover` for a rounder cover.
    private var radii: (cover: CGFloat, pill: CGFloat) {
        let inset: CGFloat = wide ? 8 : 6
        switch Self.radiusChoice {
        case "pill": return wide ? (10, 10 + inset) : (8, 8 + inset)
        case "cover": return wide ? (22 - inset, 22) : (SongsFloatingControls.size / 2 - inset, SongsFloatingControls.size / 2)
        default: return wide ? (10, 22) : (8, SongsFloatingControls.size / 2)
        }
    }

    private static let radiusChoice: String? = SongsTestProbe.enabled
        ? ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--copied-radius=") }.map { String($0.dropFirst(16)) }
        : nil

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
    /// Add a Link; a ring while the download runs, a turning quarter while the link is read, and a red Retry after it
    /// failed.
    private func mark(progress: Double?, failed: Bool, inLibrary: Bool, list: Bool, reading: Bool, side: CGFloat) -> some View {
        let line: CGFloat = side < 30 ? 2.5 : 3
        return ZStack {
            if reading {
                Circle().fill(Theme.card)
                Circle().stroke(Theme.fill, lineWidth: line)
                SongsWorkSpinner(lineWidth: line)
            } else if let progress {
                Circle().fill(Theme.card)
                Circle().stroke(Theme.fill, lineWidth: line)
                Circle()
                    .trim(from: 0, to: max(0.04, progress))
                    .stroke(SongsPalette.honey, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: progress)
            } else {
                Circle().fill(failed ? Theme.redTint : SongsPalette.honey)
                Image(systemName: failed ? "arrow.clockwise" : inLibrary ? "play.fill" : list ? "chevron.right" : side < 30 ? "arrow.down" : SongsFloatingControls.linkSymbol)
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
