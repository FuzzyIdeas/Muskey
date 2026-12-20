import SwiftUI

/// The songs face: the Mac's song from another app, the Queue, Recents, the albums as a grid of sleeves and the
/// folders, or the vinyl cabinet, a riffle of sleeves over the whole face. The Album view setting picks one, and its
/// Automatic shows the grid in A–Z and the vinyl cabinet in Smart and Random. Search, Record and the gear float in a
/// glass button at the bottom right. A tap on a song plays it and turns the page back.
struct SongsFace: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @State private var state: SongsState? = SongsState.kept
    /// The face fills a wide iPad window, where the glass controls stay open.
    @State private var wide = false
    /// The wide iPad window is taller than wide.
    @State private var upright = false

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let state {
                SongsFaceContent(state: state)
            }
        }
        .onGeometryChange(for: Bool.self) { PadMode(size: $0.size, horizontal: horizontal, vertical: vertical) != nil } action: {
            wide = $0
            state?.wideWindow = $0
        }
        .onGeometryChange(for: Bool.self) {
            PadMode(size: $0.size, horizontal: horizontal, vertical: vertical) != nil && $0.size.height >= $0.size.width
        } action: {
            upright = $0
            state?.uprightWindow = $0
        }
        .onAppear {
            // The rail beside Now Playing may have made the state before the songs face showed.
            let state = state ?? SongsState.shared(model: model)
            state.wideWindow = wide
            state.uprightWindow = upright
            guard !state.prepared else {
                self.state = state
                return
            }
            state.prepared = true
            // With mocks, `--sheet=settings|pairing`, `--query=text`, `--queue-select=0,2` (Select on, with those rows
            // picked), `--controls-open`, `--search-open`, `--link-open` (Add a Link), `--copied-link=URL` (the copied link pill) and `--open-album=Title` (the album's sheet over the vinyl
            // cabinet) open a screen for a screenshot without a UI test.
            if SongsTestProbe.enabled {
                let args = ProcessInfo.processInfo.arguments
                let sheet = args.first { $0.hasPrefix("--sheet=") }?.dropFirst(8)
                state.showSettings = sheet == "settings"
                state.showPairing = sheet == "pairing"
                if let query = args.first(where: { $0.hasPrefix("--query=") })?.dropFirst(8) { state.query = String(query) }
                if let picked = args.first(where: { $0.hasPrefix("--queue-select=") })?.dropFirst(15) {
                    state.queueSelecting = true
                    state.queueSelection = Set(picked.split(separator: ",").compactMap { Int($0) })
                }
                state.controlsOpen = args.contains("--controls-open")
                state.searching = args.contains("--search-open")
                if args.contains("--link-open") { state.openLinkBar() }
                // `--recent-searches=a|b` fills Recent searches.
                if let recent = args.first(where: { $0.hasPrefix("--recent-searches=") })?.dropFirst(18) {
                    state.setRecentSearches(recent.split(separator: "|").map(String.init))
                }
                if args.contains(where: { $0.hasPrefix("--copied-link=") }) { model.settings.copiedLinks = true }
                // `--pad-sidebar=queue|activity|search|recents` opens the sidebar of an upright iPad window on that tab.
                if let tab = args.first(where: { $0.hasPrefix("--pad-sidebar=") })?.dropFirst(14) {
                    state.padSidebar = PadSidebarTab(rawValue: String(tab))
                }
            }
            // The tour shows on the first launch of an iPhone that no Mac was paired with. One that has a Mac from an
            // earlier version was set up already and skips it. Settings > Help opens the tour again.
            if !model.settings.setupShown {
                if model.mac?.macs.isEmpty ?? true || SongsTestProbe.enabled {
                    state.showSetup = true
                } else {
                    model.settings.setupShown = true
                }
            }
            self.state = state
            #if !APPSTORE
                state.restoreAlbum()
            #endif
            if SongsTestProbe.enabled, let title = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--open-album=") })?.dropFirst(13) {
                state.expandedAlbumID = model.library.artists.lazy.flatMap(\.albums).first { $0.title == title }?.id
            }
            // `--settings-open` opens Settings at launch, for a screenshot without a UI test.
            if SongsTestProbe.enabled, ProcessInfo.processInfo.arguments.contains("--settings-open") { state.showSettings = true }
            SongsState.kept = state
        }
    }
}

private struct SongsFaceContent: View {
    @Bindable var state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The current Mac, read with `version` since the Mac isn't observable.
    private var macID: String {
        _ = state.version
        return model.mac?.current?.id ?? ""
    }

    /// The vinyl cabinet with albums to show, which fills the face with sleeves while the search bar has no text.
    private var riffle: Bool {
        state.showsCabinet && state.hasAlbums
    }

    /// The album whose songs show in a sheet over the sleeves, after a long press on the front one.
    private func albumSheet(_ riffle: Bool) -> Binding<Album?> {
        Binding(get: { riffle ? state.expandedAlbumID.flatMap { model.library.album(id: $0) } : nil },
                set: { if $0 == nil { state.expandedAlbumID = nil } })
    }

    /// No songs and nothing playing: the ways to add songs fill the face, until the search bar opens.
    private var empty: Bool {
        model.library.allSongs.isEmpty && state.nowPlaying == nil && state.query.isEmpty && !state.searching
    }

    /// Search or Add a Link is open.
    private var searchShown: Bool { state.searching || !state.query.isEmpty }

    var body: some View {
        let riffle = riffle
        NavigationStack(path: $state.path) {
            Group {
                if state.padColumns {
                    PadSongsLayout(state: state)
                } else if state.linkMode, state.linkInQuery == nil {
                    SongsLinkPrompt(state: state)
                } else if state.searching, state.query.isEmpty, !state.recentSearches.isEmpty {
                    SongsRecentSearches(state: state)
                } else if riffle, state.query.isEmpty {
                    let (shelf, albums, hidden) = state.shelvedAlbums()
                    SongsSleeveFlow(albums: shelf + albums + hidden, shelf: shelf.count, hidden: hidden.count, state: state)
                } else if empty {
                    SongsEmpty(state: state)
                } else {
                    SongsList(state: state)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .containerBackground(Theme.background, for: .navigation)
            .navigationDestination(for: FolderRef.self) { folder in
                SongsFolderView(folder: folder, state: state)
            }
        }
        // The left edge is left to the system's back swipe while a folder is open. Without a loaded song, the record
        // would be empty, so neither edge turns the page. While search or Add a Link is open, a swipe from either edge
        // closes it, like Home beside the search bar, rather than turning to the record.
        .edgePageTurns(left: state.path.isEmpty, enabled: model.player.song != nil || searchShown, back: searchShown ? {
            Haptics.tap()
            withAnimation(SongsFloatingControls.morph(reduceMotion)) { state.closeSearch() }
        } : nil)
        .overlay(alignment: .topLeading) { SongsTestProbe(state: state) }
        .overlay { SongsControlsCatcher(state: state) }
        .overlay { SongsEditCatcher(state: state) }
        // The album's sheet shows its own Select bar.
        .overlay(alignment: .bottom) { SongsToastView(state: state, selectBar: !(riffle && state.expandedAlbumID != nil)) }
        .overlay(alignment: .bottomTrailing) {
            // Over the face and every folder, and under the keyboard rather than riding on top of it.
            SongsMiniPlayer(state: state).ignoresSafeArea(.keyboard, edges: .bottom)
        }
        .overlay(alignment: .bottomTrailing) { SongsFloatingControls(state: state, albums: state.hasAlbums) }
        .sheet(isPresented: $state.showSettings) {
            SettingsSheet(state: state).environment(model).testAnimationsOff()
        }
        .sheet(isPresented: $state.showPairing) {
            PairingSheet(state: state).environment(model).testAnimationsOff()
        }
        .fullScreenCover(isPresented: $state.showSetup) {
            TourScreen(state: state).environment(model).testAnimationsOff()
        }
        .sheet(item: albumSheet(riffle)) { album in
            SongsAlbumSheet(album: album, state: state).environment(model).testAnimationsOff()
        }
        .songsDeleteDialogs(state: state, active: !(riffle && state.expandedAlbumID != nil))
        .songsTagEditor(state: state, active: !(riffle && state.expandedAlbumID != nil))
        .task(id: macID) { await state.loadMacSongs() }
        .task(id: state.linkInQuery) { await state.readLink() }
        // A link copied in another app, each time Muskey comes to the front, while Copied links is on.
        .task(id: model.settings.copiedLinks) { await state.checkClipboard() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await state.checkClipboard() }
        }
        .onChange(of: model.sharedLink, initial: true) { _, link in
            guard let link else { return }
            model.sharedLink = nil
            state.takeShared(link)
        }
        .task(id: model.face) {
            guard model.face == .songs else { return }
            // Saved shifts and kept songs may have changed while the record was up.
            state.version += 1
            await state.watchNowPlaying()
        }
        .onChange(of: model.face) { _, face in
            state.controlsOpen = false
            guard face == .player else { return }
            // The keyboard of the search bar would otherwise stay up over the record.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            // A song of the album's sheet plays, and the sheet would otherwise cover the record.
            if riffle { state.expandedAlbumID = nil }
        }
        // Search in the Controls menu, from a hardware keyboard.
        .onReceive(NotificationCenter.default.publisher(for: .muskeySearch)) { _ in
            if state.padColumns { state.padSidebar = .search } else { state.openSearch() }
        }
        .accessibilityAction(.escape) { state.flipToPlayer() }
        .tint(Theme.honeyText)
    }
}

/// The scrolling part of the songs face. As the left column of an upright iPad window, it shows the grid and the
/// folders only, since the sidebar has the Queue and Recents and the player stands on the right.
struct SongsList: View {
    let state: SongsState
    var column = false
    @Environment(AppModel.self) private var model
    /// The width of a row of the list, which sets how many sleeves fit in a row. A row of sleeves measures it.
    @State private var rowWidth: CGFloat = 0

    private var library: Library { model.library }

    /// The index of letters on the right edge, while the albums are split under letters.
    private var indexed: Bool {
        state.query.isEmpty && model.settings.songsAlbums == .alphabetical
            && library.artists.reduce(0) { $0 + $1.albums.count } > SongsAlbumGroup.unlettered
    }

    var body: some View {
        ScrollViewReader { proxy in
            list
                // An album that was just added is open under its row, which scrolls to the top. The list can be made
                // after the album was asked for (it is made again when the window changes size), and the rows depend
                // on the grid's width, so this also runs on appear and once the width is known.
                .onChange(of: state.revealAlbumID, initial: true) { revealAlbum() }
                .onChange(of: rowWidth) { revealAlbum() }
                .onChange(of: state.scrollTarget) { _, target in
                    guard let target else { return }
                    state.scrollTarget = nil
                    // A frame later, the open album's songs are laid out, and an album that closed above it is gone.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(50))
                        withAnimation(.snappy(duration: 0.35)) { proxy.scrollTo(target, anchor: .top) }
                    }
                }
        }
    }

    private func revealAlbum() {
        guard let id = state.revealAlbumID, !state.showsCabinet, rowWidth > 0 else { return }
        state.revealAlbumID = nil
        if let row = SongsAlbumGrid.row(of: id, state: state, model: model, width: rowWidth) {
            state.scrollTarget = SongsSleeveRowItems.scrollID(row)
        }
    }

    private var list: some View {
        List {
            if !state.query.isEmpty, !column {
                SongsSearchSections(state: state)
            } else {
                if !column {
                    nowPlayingSection
                    queueSection
                    recentsSection
                }
                SongsAlbumGrid(state: state, width: $rowWidth)
                foldersSection
            }
        }
        .listSectionIndexVisibility(indexed ? .visible : .hidden)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listSectionSpacing(14)
        .environment(\.defaultMinListRowHeight, 40)
        .scrollDismissesKeyboard(.immediately)
        // A library of a few songs keeps the glass controls open, and their row of the album view and order then needs
        // room too.
        // The left column of an upright iPad window ends above the row of buttons, with nothing floating over it.
        .contentMargins(.bottom, column ? 16 : SongsMiniPlayer.room(model.player.song, albumRow: state.controlsPinned && state.query.isEmpty && state.hasAlbums),
                        for: .scrollContent)
        .songsPullToFlip(song: model.player.song)
        .songsTwoFingerPick(state: state)
        .animation(.snappy(duration: 0.25), value: state.albumSelecting)
        .animation(.snappy(duration: 0.3), value: library.queueIDs)
        .animation(.snappy(duration: 0.25), value: state.queueSelecting)
        .animation(.snappy(duration: 0.3), value: state.expandedAlbumID)
    }

    @ViewBuilder private var nowPlayingSection: some View {
        if let song = state.nowPlaying {
            Section {
                SongsRow(song: song, context: .single, subtitle: song.artist, pill: state.macName(song.macID),
                         state: state, testID: "nowplaying")
                    .listRowBackground(Theme.card)
            } header: {
                SongsHeader("Now playing")
            }
        }
    }

    @ViewBuilder private var queueSection: some View {
        let queue = library.queue
        if !queue.isEmpty {
            Section {
                ForEach(Array(queue.enumerated()), id: \.offset) { index, song in
                    SongsRow(song: song, context: .queue, subtitle: song.artist, state: state, testID: "queue",
                             selected: state.queueSelecting ? state.queueSelection.contains(index) : nil,
                             select: state.queueSelecting ? { state.toggleQueueSelection(index) } : nil)
                        .songsSwipeActions("queue.\(index)", state: state) {
                            Button(role: .destructive) { state.removeFromQueue(at: index) } label: {
                                Label("Remove", systemImage: "minus.circle")
                            }
                            .tint(SongsTints.remove)
                        }
                        .listRowBackground(Theme.card)
                }
                .onMove { state.moveQueue(from: $0, to: $1) }
            } header: {
                SongsQueueHeader(count: queue.count, state: state)
            }
        }
    }

    @ViewBuilder private var recentsSection: some View {
        let recents = Array(library.recents.prefix(20))
        if !recents.isEmpty {
            Section {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(recents) { song in
                            SongsRecentRecord(song: song, state: state)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .contentMargins(.horizontal, 20, for: .scrollContent)
                .scrollIndicators(.hidden)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } header: {
                SongsHeader("Recents")
            }
        }
    }

    /// One row for each set of songs: the iPhone's, which are also the Mac's Synced folder, and each other folder of
    /// the Mac. Swipe left on a row to hide it, and on a Mac's folder to remove it from the Mac's list.
    @ViewBuilder private var foldersSection: some View {
        Section {
            if !library.hidesIPhone {
                NavigationLink(value: FolderRef.iPhone) {
                    SongsFolderLabel(icon: "iphone", name: "iPhone", count: library.visibleLocalSongs.count)
                }
                .accessibilityIdentifier("folder.iPhone")
                .listRowBackground(Theme.card)
                .songsSwipeActions("folder.iPhone", allowsFullSwipe: false, state: state) {
                    Button { state.hide(.folder(HiddenSet.place(of: .iPhone), name: "iPhone", mac: nil)) } label: {
                        Label("Hide", systemImage: "eye.slash")
                    }
                    .tint(SongsTints.hide)
                }
            }
            if let mac = model.mac, let current = mac.current {
                let _ = state.version
                // The folders of a Mac that doesn't answer stay, with a muted icon: their kept and cached songs play.
                let away = !model.macAnswers(current.id)
                ForEach(library.macFolders(macID: current.id, synced: model.syncedRoot(macID: current.id)), id: \.root) { folder in
                    let ref = FolderRef.mac(macID: current.id, root: folder.root)
                    let control = SongsControl.root(HiddenSet.place(of: ref))
                    NavigationLink(value: ref) {
                        SongsFolderLabel(icon: "folder", name: "\(folder.root) (\(current.name))", count: folder.count, muted: away,
                                         busy: state.working.contains(control), failure: state.controlFailures[control]) {
                            state.clearFailure(control)
                        }
                    }
                    .accessibilityIdentifier("folder.\(folder.root)")
                    .listRowBackground(Theme.card)
                    .songsSwipeActions("folder.\(folder.root)", allowsFullSwipe: false, state: state) {
                        Button { state.askUnshare(macID: current.id, root: folder.root, count: folder.count) } label: {
                            Label("Remove", systemImage: "minus.circle")
                        }
                        .tint(SongsTints.remove)
                        Button { state.hide(.folder(HiddenSet.place(of: ref), name: folder.root, mac: current.name)) } label: {
                            Label("Hide", systemImage: "eye.slash")
                        }
                        .tint(SongsTints.hide)
                    }
                }
            }
        } header: {
            SongsHeader("Folders")
        }
    }
}

/// A folder row: its symbol, its name and how many songs it holds, as the web remote's `.folder-row`. While its Remove
/// waits for the Mac, a spinner takes the count's place, and after a failed one the red pill, Retry and the ✕ do.
struct SongsFolderLabel: View {
    let icon: String
    let name: String
    let count: Int
    /// A folder of a Mac that doesn't answer.
    var muted = false
    var busy = false
    var failure: SongsRowFailure?
    var dismiss: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(muted ? Theme.muted.opacity(0.45) : Theme.honeyText)
                .frame(width: 24)
            Text(name)
                .font(Theme.font(16, .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer(minLength: 6)
            if let failure {
                SongsControlFailure(failure: failure, dismiss: dismiss)
            } else if busy {
                ProgressView().controlSize(.small)
            } else {
                Pill(text: spacedCount(count))
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityValue(muted ? "Not reachable" : "")
    }
}

/// A recent song as a small record, with its title under it. The record of the song that plays spins.
struct SongsRecentRecord: View {
    let song: Song
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = model.player.song?.id == song.id
        let _ = state.version
        let waiting = !model.canPlay(song)
        Button { state.play(song, .recents) } label: {
            VStack(spacing: 7) {
                SongsRecord(song: song, size: 76, spinning: current && model.player.isPlaying)
                    .padding(.top, 2)
                    .opacity(waiting ? SongsRow.waitingOpacity : 1)
                    .overlay {
                        if state.checking.contains(song.id) { ProgressView().controlSize(.small) }
                    }
                // A tap on a song whose Mac doesn't answer says so in place of its title; another tap tries again.
                if let failure = state.rowFailures[song.id]?.pill {
                    // Smaller than the rows' pills, so it fits under the record.
                    Text(failure.text)
                        .font(Theme.font(11, .semibold))
                        .foregroundStyle(Theme.redText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.redTint, in: .capsule)
                        .frame(width: 84)
                        .accessibilityIdentifier("recent-failure")
                } else {
                    Text(song.title)
                        .font(Theme.font(12, .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                        .frame(width: 84)
                        .opacity(waiting ? SongsRow.waitingOpacity : 1)
                }
            }
        }
        .buttonStyle(SongsPressStyle())
        .contextMenu {
            Button { state.enqueue([song]) } label: { Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward") }
            if case .mac = song.source, !state.isKept(song) {
                Button { state.keep(song) } label: { Label("Keep on iPhone", systemImage: "arrow.down.circle") }
            }
            Button { state.editTags(song, in: model.library.recents) } label: { Label("Edit", systemImage: "pencil") }
            OpenInMenu(subjects: OpenIn.song(song))
            Button { state.hide(.song(song)) } label: { Label("Hide", systemImage: "eye.slash") }
            Button(role: .destructive) { state.askDelete([song], name: song.title, from: .song(song.id)) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .accessibilityLabel(song.title)
        .accessibilityValue(waiting ? "\(song.artist), Not reachable" : song.artist)
        .accessibilityAction(named: "Queue") { state.enqueue([song]) }
        .accessibilityIdentifier("recent.\(song.title)")
    }
}

/// Search results, or what a pasted link holds, which the Mac downloads.
private struct SongsSearchSections: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let link = state.linkInQuery
        if let link {
            SongsLinkSections(url: link, state: state)
        }
        // Jump to: songs, albums and artists, ranked as the Mac ranks them.
        let results = link == nil ? model.library.jump(state.query) : []
        if results.isEmpty {
            if link == nil {
                Section {
                    Text("No songs, albums or artists match")
                        .font(Theme.font(15))
                        .foregroundStyle(Theme.muted.opacity(0.7))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .listRowBackground(Color.clear)
            }
        } else {
            Section {
                ForEach(results) { hit in
                    switch hit {
                    case let .song(song):
                        SongsRow(song: song, context: .search, subtitle: song.untagged == true ? song.album : "\(song.artist) · \(song.album)", state: state,
                                 testID: "search")
                            .songsSwipes(song, state: state)
                            .listRowBackground(Theme.card)
                    case let .album(album):
                        SongsJumpRow(title: album.title, subtitle: album.untagged ? songCount(album.songs.count) : "\(album.artist) · \(songCount(album.songs.count))",
                                     kind: "Album", cover: album.coverSong, round: false) { state.playAlbum(album) }
                            .contextMenu {
                                Button { state.queueAlbum(album) } label: { Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward") }
                                Button { state.reveal(album) } label: { Label("Show in Library", systemImage: "square.stack") }
                                Button { state.editTags(album) } label: { Label("Edit Album", systemImage: "pencil") }
                                OpenInMenu(subjects: OpenIn.album(album))
                            }
                            .accessibilityIdentifier("search-album.\(album.title)")
                            .listRowBackground(Theme.card)
                    case let .artist(name, albums):
                        SongsJumpRow(title: name, subtitle: albums.count == 1 ? "1 album" : "\(albums.count) albums", kind: "Artist",
                                     cover: albums.first?.coverSong, round: true) { state.playArtist(name) }
                            .contextMenu {
                                if let first = albums.first {
                                    Button { state.reveal(first) } label: { Label("Show in Library", systemImage: "square.stack") }
                                }
                                OpenInMenu(subjects: OpenIn.artist(name))
                            }
                            .accessibilityIdentifier("search-artist.\(name)")
                            .listRowBackground(Theme.card)
                    }
                }
            } header: {
                SongsHeader("Results")
            }
        }
    }

    private func songCount(_ count: Int) -> String { count == 1 ? "1 song" : "\(spacedCount(count)) songs" }
}

/// An album or an artist among the results of Jump to: a tap plays it.
private struct SongsJumpRow: View {
    let title: String
    let subtitle: String
    let kind: String
    let cover: Song?
    let round: Bool
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                SongsCover(song: cover, size: 44, radius: round ? 22 : 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(Theme.font(16, .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(Theme.font(14))
                        .foregroundStyle(Theme.muted.opacity(0.8))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Pill(text: kind, textColor: Theme.muted)
            }
            .frame(minHeight: 44)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SongsPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue("\(kind), \(subtitle)")
    }
}

/// What the songs face plays and queues, for UI tests with mocks only: the current song, its context, the Queue and
/// the output, as the label of an element that is too small and faint to see.
struct SongsTestProbe: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    static let enabled = ProcessInfo.processInfo.arguments.contains("--mock")

    var body: some View {
        if Self.enabled {
            let _ = state.version
            let context: String = switch model.player.context {
            case let .album(id): "album:\(id)"
            case let .artist(name): "artist:\(name)"
            case .recents: "recents"
            case let .folder(id): "folder:\(id)"
            case .queue: "queue"
            case .search: "search"
            case .single: "single"
            }
            let flow = state.albumFlow
            let sleeves = state.showsCabinet ? state.orderedAlbums() : []
            // The Recordings box stands at -1, before the first album.
            let front = state.showsCabinet && flow.front < 0 ? "Recordings" : sleeves.indices.contains(flow.front) ? sleeves[flow.front].title : ""
            let open = state.expandedAlbumID.flatMap { model.library.album(id: $0)?.title } ?? ""
            let album = "|query=\(state.query)|open=\(open)|front=\(front)"
            let text = "song=\(model.player.song?.title ?? "")|context=\(context)|flow=\(flow.vertical ? "column" : "row")|caption=\(flow.vertical ? flow.textSide.rawValue : "below")|swipe=\(state.openSwipes.isEmpty ? "closed" : "open")|queue=\(model.library.queue.map(\.title).joined(separator: ","))|output=\(model.mac?.output.rawValue ?? "")|mac=\(model.mac?.current?.name ?? "")|syncmac=\(model.mac?.syncMac?.name ?? "")|title=\(model.settings.songTitle.rawValue)|limit=\(model.settings.sizeLimitMB)|skip=\(model.settings.skipButtons.rawValue)|lyrics=\(model.settings.lyricsScreen)|live=\(model.settings.dashboardLiveActivity)|local=\(model.library.localSongs.count)|macsongs=\(model.library.macSongs.count)|hidden=\(model.settings.hidden.count)|view=\(model.settings.albumView.rawValue)|playback=\(model.settings.macSongs.rawValue)|setup=\(model.settings.setupShown)|cover=\(flow.backReady ? "back" : flow.flippedID == nil ? "front" : "turning")|shuffled=\(model.player.isShuffled)" + album
            Text(verbatim: text)
                .font(.system(size: 1))
                .frame(width: 2, height: 2)
                .clipped()
                .opacity(0.02)
                .allowsHitTesting(false)
                .accessibilityLabel(Text(verbatim: text))
                .accessibilityIdentifier("probe")
        }
    }
}

/// The Queue's heading with its count, Select and Clear. While Select is on, Remove takes away the picked rows and
/// Done ends it.
private struct SongsQueueHeader: View {
    let count: Int
    let state: SongsState

    var body: some View {
        // The count stays beside the title, and the buttons go to the right.
        HStack(spacing: 8) {
            Text("Queue")
                .font(Theme.font(13, .semibold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("queue-heading")
            Pill(text: spacedCount(count)).accessibilityIdentifier("queue-count")
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if state.queueSelecting {
                    let picked = state.queueSelection.count
                    SongsCapsuleButton(title: picked == 0 ? "Remove" : "Remove \(spacedCount(picked))", tint: picked == 0 ? Theme.fill : Theme.redTint,
                                       textColor: picked == 0 ? Theme.muted.opacity(0.5) : Theme.redText, height: 26) {
                        state.removeSelectedFromQueue()
                    }
                    .disabled(picked == 0)
                    .accessibilityIdentifier("queue-remove")
                    SongsCapsuleButton(title: "Done", height: 26) { state.toggleQueueSelecting() }
                        .accessibilityIdentifier("queue-done")
                } else {
                    SongsCapsuleButton(title: "Select", height: 26) { state.toggleQueueSelecting() }
                        .accessibilityIdentifier("queue-select")
                    SongsCapsuleButton(title: "Clear", height: 26) { state.clearQueue() }
                        .accessibilityIdentifier("queue-clear")
                }
            }
        }
        .textCase(nil)
        .frame(minHeight: 28)
    }
}
