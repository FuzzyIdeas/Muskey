import SwiftUI

/// Add a Link while the search bar at the bottom doesn't hold a link: what a link adds and the Paste button, in place of
/// the songs, with the downloads that run under them. A pasted link fills the bar, and the songs face shows what the
/// link holds.
struct SongsLinkPrompt: View {
    let state: SongsState
    /// The Activity tab of the iPad's sidebar: on the sidebar's glass, from the top, with every long operation under
    /// the Paste button in sections by kind, where the iPhone lists only the downloads.
    var sidebar = false
    @Environment(AppModel.self) private var model
    /// The library sync's card, from a tap on its row.
    @State private var syncShown = false

    #if APPSTORE
        static let subtitle: LocalizedStringKey = "Download MP3, AAC or FLAC files to your library from a link"
        static let noLink: LocalizedStringKey = "No link to an MP3, AAC or FLAC file"
    #else
        static let subtitle: LocalizedStringKey = "Play or download songs to your library from a YouTube or Spotify link"
        static let noLink: LocalizedStringKey = "No link found"
    #endif

    var body: some View {
        let sections: [(group: SongsWork.ActivityGroup, items: [SongsWork])] = sidebar
            ? SongsWork.activityGroups(model, state)
            : [(.downloads, SongsWork.downloads(model, state))].filter { !$0.items.isEmpty }
        let recent = state.recentDownloads()
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 28) {
                    prompt
                    ForEach(sections.map { $0.group }, id: \.self) { group in
                        list(sections.first { $0.group == group }?.items ?? [], title: group.rawValue,
                             identifier: sidebar ? "activity-\(group)" : "link-downloads")
                    }
                    if !recent.isEmpty { recentList(recent) }
                }
                .padding(.top, sidebar ? 16 : 24)
                .padding(.bottom, sidebar ? 16 : SongsEmpty.controls + 24)
                // Centred while it fits, and scrolled once the downloads make it taller than the screen. The sidebar's
                // starts at its top, under the link bar.
                .frame(maxWidth: .infinity, minHeight: sidebar ? nil : proxy.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.immediately)
        }
        .background(sidebar ? .clear : Theme.background)
        .animation(.snappy(duration: 0.25), value: sections.flatMap(\.items).map(\.id))
        // A container of its own, or SwiftUI hands its identifier to every child and the Paste button loses its own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(sidebar ? "activity" : "link-prompt")
    }

    /// The work that runs, and the work that failed, as in the songs face's pill: the downloads under Add a Link, and
    /// each kind of work in the iPad's sidebar.
    private func list(_ downloads: [SongsWork], title: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: title)
                .padding(.horizontal, 4)
            VStack(spacing: 4) {
                ForEach(downloads) { work in
                    SongsWorkRow(work: work, count: 1, state: state) {
                        // The library sync has nowhere to go, so a tap opens it in place, as on the pill.
                        if work.kind == .sync {
                            Haptics.tap()
                            syncShown = true
                        } else {
                            SongsWorkActions.open(work, model: model, state: state)
                        }
                    }
                    .frame(height: 52)
                    .popover(isPresented: work.kind == .sync ? $syncShown : .constant(false), arrowEdge: .bottom) {
                        SongsSyncCard(state: state) { syncShown = false }
                            .presentationCompactAdaptation(.popover)
                    }
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.fill.opacity(0.5), in: .rect(cornerRadius: 18))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 480)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    /// Songs and albums that came from links before, newest first.
    private func recentList(_ rows: [SongsState.RecentDownload]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Recently downloaded")
                .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    SongsRecentRow(row: row) { state.openRecent(row) }
                    if row.id != rows.last?.id {
                        Rectangle().fill(Theme.separator).frame(height: 1).padding(.leading, 52)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Theme.fill.opacity(0.5), in: .rect(cornerRadius: 18))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 480)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("link-recent")
    }

    private var prompt: some View {
        VStack(spacing: 12) {
            Image(systemName: SongsFloatingControls.linkSymbol)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(SongsPalette.honeyInk)
                .frame(width: 64, height: 64)
                .background(SongsPalette.honey, in: .circle)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text("Add a Link")
                .themeFont(24, .bold)
                .foregroundStyle(Theme.ink)
            Text(Self.subtitle)
                .themeFont(15)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // The system's button reads the clipboard only when it is tapped, so iOS doesn't ask to allow pasting.
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
                Task { @MainActor in state.query = text }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(SongsPalette.honey)
            .padding(.top, 8)
            .accessibilityIdentifier("link-paste")
            if !state.query.isEmpty {
                Text(Self.noLink)
                    .themeFont(13, .semibold)
                    .foregroundStyle(Theme.failedText)
                    .accessibilityIdentifier("link-none")
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 420)
        .contentShape(Rectangle())
        .onTapGesture {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }
}

/// A row of Recently downloaded: the cover, the album or the song with its artist, and the mark of the site it came
/// from.
struct SongsRecentRow: View {
    let row: SongsState.RecentDownload
    let open: () -> Void

    var body: some View {
        let (song, title, line): (Song?, String, String) = switch row {
        case let .song(song): (song, song.title, song.artist)
        case let .album(album): (album.coverSong, album.title, album.songs.count == 1 ? "\(album.artist) · 1 song" : "\(album.artist) · \(spacedCount(album.songs.count)) songs")
        }
        let site = song?.sourceLink.flatMap(URL.init(string:)).map(CopiedLink.site(of:))
        Button(action: open) {
            HStack(spacing: 12) {
                SongsCover(song: song, size: 40, radius: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .themeFont(15, .semibold)
                        .foregroundStyle(Theme.ink)
                    Text(line)
                        .themeFont(13)
                        .foregroundStyle(Theme.muted.opacity(0.8))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let mark = site.flatMap(LinkTagPill.mark(of:)) {
                    Image(mark)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .accessibilityLabel(site ?? "")
                }
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("link-recent-row")
    }
}

/// The search bar open with no text: searches by sound once songs were measured, and the searches that played a song,
/// newest first. A tap searches again.
struct SongsRecentSearches: View {
    let state: SongsState
    /// The Search tab of the iPad's sidebar: on the sidebar's glass, without the room for the glass controls under it.
    var sidebar = false
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if model.sounds.ready { examples }
                if !state.recentSearches.isEmpty { recents }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, sidebar ? 16 : SongsEmpty.controls + 24)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(sidebar ? .clear : Theme.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recent-searches")
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Sound, tempo and key")
                .padding(.horizontal, 4)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(SoundQuery.examples, id: \.self) { example in
                    SongsCapsuleButton(title: example, height: 38, fill: true) {
                        Haptics.tap()
                        state.query = example
                    }
                    .accessibilityIdentifier("search-example.\(example)")
                }
            }
        }
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel(text: "Recent searches")
                Spacer()
                Button("Clear") {
                    Haptics.tap()
                    withAnimation(.snappy(duration: 0.25)) { state.clearSearches() }
                }
                .themeFont(13, .semibold)
                .foregroundStyle(Theme.honeyText)
                .accessibilityLabel("Clear recent searches")
                .accessibilityIdentifier("recent-searches-clear")
            }
            .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(state.recentSearches, id: \.self) { text in
                    Button { state.query = text } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.muted.opacity(0.6))
                            Text(text)
                                .themeFont(16)
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.up.left")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.muted.opacity(0.5))
                        }
                        .frame(minHeight: 46)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Remove from recent searches", systemImage: "trash", role: .destructive) {
                            withAnimation(.snappy(duration: 0.25)) { state.forgetSearch(text) }
                        }
                    }
                    .accessibilityIdentifier("recent-search")
                    if text != state.recentSearches.last {
                        Rectangle().fill(Theme.separator).frame(height: 1).padding(.leading, 26)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 2)
            .background(Theme.fill.opacity(0.5), in: .rect(cornerRadius: 18))
        }
    }
}
