import QuartzCore
import SwiftUI

/// The library of the Mac that an iPhone shared with this TV: its albums in the vinyl cabinet of the iPhone, laid out as
/// a row across the screen, with the order of the albums and the album view under it, or in the iPhone's grid with
/// those controls above it. Playing an album shows Now Playing, and the Back button on Now Playing comes back here
/// while the music plays on.
struct TVLibraryScreen: View {
    @Environment(TVLibrary.self) private var library
    @Environment(TVPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @FocusState private var control: TVLibraryControl?
    /// The sleeve of the grid that has the focus, by its album's id.
    @FocusState private var tile: String?
    /// The sleeve that the grid scrolls to and focuses.
    @State private var reveal: String?
    /// The flow has the focus, which the controls under it take after a click down.
    @State private var flowFocused = true
    /// The album that a click in the grid opened in the vinyl cabinet, turned over to its tracks. Turning it back shows
    /// the grid again.
    @State private var fromGrid: String?
    /// The Recordings box drawn once into a picture for the flow, with the key of what it was drawn from.
    @State private var boxPicture: (key: String, image: UIImage)?
    /// The album whose menu a held click on the front cover opened.
    @State private var menuAlbum: Album?
    let showNowPlaying: () -> Void

    /// The room under the flow for the order, the album view and the Now Playing button.
    static let controlsHeight: CGFloat = 150

    var body: some View {
        GeometryReader { box in
            let layout = SleeveFlowLayout(size: box.size, vertical: false,
                                          insets: EdgeInsets(top: 70, leading: 0, bottom: Self.controlsHeight, trailing: 0), textScale: 1.45)
            let boxKey = library.recordingsBox.map { RecordingsBoxPicture.key($0, side: layout.side, scale: displayScale) }
            ZStack(alignment: .topLeading) {
                switch content {
                case .albums where showsGrid:
                    TVAlbumGrid(tile: $tile, reveal: $reveal, playingID: playingAlbumID, playingPresetID: player.queuePresetID,
                                spinning: player.playing, open: openFromGrid, play: { album in play(album) },
                                openPreset: { preset in open(preset) }, playPreset: { preset in play(preset) }, change: { album, change in
                                    library.change(album, change)
                                    if Self.reveals(change) { focusTile(album.id) }
                                }) {
                        controls
                    }
                    .frame(width: box.size.width, height: box.size.height)
                    // Back on a sleeve goes up to the controls, and Back on the controls leaves the app, as tvOS expects.
                    .onExitCommand(perform: tile == nil ? nil : { control = .view(.grid) })
                case .albums:
                    TVFlow(albums: library.albums, recordings: library.recordings,
                           boxImage: boxPicture?.key == boxKey ? boxPicture?.image : nil, presets: library.presets.shown,
                           flow: library.flow, layout: layout,
                           playingID: playingAlbumID, spinning: player.playing, backTrack: library.backTrack,
                           playingEntry: player.song?.entry, artwork: library.artwork)
                        // The sleeves dim a little while the controls under them have the focus. A veil of the
                        // background's colour dims them as one picture: an opacity on the flow would apply to each
                        // sleeve and record by itself, and the records would show through the front cover.
                        .overlay {
                            Theme.background.opacity(flowFocused ? 0 : 0.45)
                                .allowsHitTesting(false)
                        }
                        .animation(.easeOut(duration: 0.25), value: flowFocused)
                    TVFlowRemote(actions: actions(layout: layout))
                        .frame(width: box.size.width, height: box.size.height - Self.controlsHeight)
                case .loading:
                    ProgressView()
                        .frame(width: box.size.width, height: box.size.height - Self.controlsHeight)
                case .unreachable:
                    TVLibraryNotice(title: "\(quotedName(library.mac?.name ?? "Mac")) not reachable", symbol: "wifi.exclamationmark",
                                    action: "Try again") { library.refresh() }
                        .frame(width: box.size.width, height: box.size.height - Self.controlsHeight)
                case .empty:
                    TVLibraryNotice(title: "No albums on \(quotedName(library.mac?.name ?? "the Mac"))", symbol: "square.stack",
                                    action: "Try again") { library.refresh() }
                        .frame(width: box.size.width, height: box.size.height - Self.controlsHeight)
                }
                if !(content == .albums && showsGrid) {
                    controls
                        .frame(width: box.size.width, height: Self.controlsHeight, alignment: .top)
                        .offset(y: box.size.height - Self.controlsHeight)
                }
                if library.phase == .unreachable, !library.albums.isEmpty {
                    TVLibraryStatus(text: "\(quotedName(library.mac?.name ?? "Mac")) not reachable")
                        .frame(width: box.size.width - 120, alignment: .trailing)
                        .offset(x: 60, y: 40)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: showsGrid)
            .confirmationDialog(menuAlbum?.title ?? "", isPresented: Binding(get: { menuAlbum != nil }, set: { if !$0 { menuAlbum = nil } }),
                                titleVisibility: .visible, presenting: menuAlbum) { album in
                TVShelfButtons(album: album) { change in changeShelf(album, change) }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear { setUp(layout) }
            .onChange(of: shelfLayout) { old, shelves in
                let flow = library.flow
                let slot = flow.front + old.openers.count
                stand(shelves)
                // The presets come between the box and the albums once the songs are compared, and a new one before the others:
                // the flow goes with the box or the preset that it stood on.
                guard flow.front < 0, old.openers.indices.contains(slot), let place = library.place(of: old.openers[slot]), place != flow.front
                else { return }
                flow.jump(to: place)
            }
            .onChange(of: library.draws) {
                library.flow.unflip()
                library.flow.setCount(library.albums.count)
                library.flow.riffleToStart(reduceMotion: reduceMotion)
            }
            .onChange(of: library.flow.front) {
                // A cover turned over turns back once another album comes to the front.
                if let id = library.flow.flippedID, library.album(at: library.flow.front)?.id != id { library.flow.unflip() }
            }
            // A cover that a click in the grid turned over, turned back: the grid shows again, on that album.
            .onChange(of: library.flow.flippedID) { _, id in
                guard id == nil, let opened = fromGrid else { return }
                fromGrid = nil
                focusTile(opened)
            }
            .onChange(of: control) { _, control in flowFocused = control == nil }
            .onChange(of: boxKey, initial: true) { _, key in
                guard let key, let box = library.recordingsBox else { return boxPicture = nil }
                guard boxPicture?.key != key, let image = RecordingsBoxPicture.image(box, side: layout.side, scale: displayScale) else { return }
                boxPicture = (key, image)
            }
            // A click on an album of the Top Shelf while the library shows.
            .onChange(of: library.shownAlbumID) { _, id in
                guard id != nil, let id = library.takeShownAlbum(), let index = library.albums.firstIndex(where: { $0.id == id }) else { return }
                if showsGrid { return focusTile(id) }
                control = nil
                library.flow.unflip()
                if reduceMotion { library.flow.jump(to: index) } else { library.flow.goTo(index) }
            }
        }
        .ignoresSafeArea()
    }

    private enum Content { case albums, loading, unreachable, empty }

    private var content: Content {
        if !library.albums.isEmpty || library.recordings != nil { return .albums }
        switch library.phase {
        case .loading, .noMac: return .loading
        case .unreachable: return .unreachable
        case .ready: return .empty
        }
    }

    /// The grid shows, unless a click in it opened an album in the vinyl cabinet.
    private var showsGrid: Bool { library.view == .grid && fromGrid == nil }

    private var controls: some View {
        TVLibraryControls(focus: $control, showNowPlaying: showNowPlaying, pickView: pickView)
    }

    /// The Recordings box and the presets before the albums, the albums of the top shelf and the hidden albums, which the
    /// flow stands behind soft stops.
    private var shelfLayout: TVShelfLayout {
        TVShelfLayout(openers: library.openerIDs, shelf: library.shelfCount, hidden: library.hiddenCount, count: library.albums.count)
    }

    private func stand(_ shelves: TVShelfLayout) {
        library.flow.setLead(shelves.openers.count, shelf: shelves.shelf, hidden: shelves.hidden, count: shelves.count)
    }

    /// The album of the song that plays, which spins the record beside its sleeve.
    private var playingAlbumID: String? {
        if let id = player.queueAlbumID { return id }
        return player.song.flatMap { library.album(of: $0.entry)?.id }
    }

    private func setUp(_ layout: SleeveFlowLayout) {
        let flow = library.flow
        flow.vertical = false
        stand(shelfLayout)
        TVMockLibrary.pose(library, player: player)
        // An album that a Top Shelf item opened stands in front. Back from Now Playing, the preset or the album that plays
        // does, the album still turned over to its tracks when they were what it was played from.
        let preset = player.queuePresetID.flatMap { library.place(of: $0) == nil ? nil : $0 }
        let shown = library.takeShownAlbum() ?? preset ?? playingAlbumID
        if let id = shown, let index = library.place(of: id) {
            if flow.flippedID != id { flow.unflip() }
            flow.jump(to: index)
        }
        if showsGrid {
            flow.unflip()
            if let shown { focusTile(shown) }
            mockGrid()
            keepGridFocus()
        }
        if TVMockLibrary.argument("--mock-sort-row") != nil {
            Task {
                try? await Task.sleep(for: .seconds(0.6))
                control = .order(library.order)
            }
        }
    }

    // MARK: Grid

    /// The vinyl cabinet or the grid, from the controls. The focus stays on the control that was picked, which moves
    /// from under the flow to above the grid.
    private func pickView(_ view: AlbumView) {
        fromGrid = nil
        library.flow.unflip()
        library.setView(view)
        Task {
            try? await Task.sleep(for: .seconds(0.05))
            control = .view(view)
        }
    }

    /// A click on a sleeve of the grid: the vinyl cabinet shows with the album in front, and turns it over to its tracks.
    private func openFromGrid(_ id: String) {
        let flow = library.flow
        guard let index = library.place(of: id), let album = library.album(at: index) else { return }
        flow.unflip()
        flow.jump(to: index)
        library.backTrack = player.song.flatMap { song in album.songs.firstIndex { library.entry(of: $0) == song.entry } } ?? 0
        fromGrid = id
        control = nil
        Task {
            // Once the flow shows, so the cover turns in sight.
            try? await Task.sleep(for: .seconds(0.15))
            guard fromGrid == id else { return }
            if reduceMotion { flow.holdFlip(id: id, at: 1) } else { flow.showBack(true, id: id) }
        }
    }

    /// `--mock-grid=Title` focuses that album's sleeve in the grid, a preset's tile by its name, or the Recordings box for
    /// `Recordings`, and `--mock-grid-open=Title` clicks it 2 seconds after launch, as the simulator takes no presses
    /// without Simulator.app.
    private func mockGrid() {
        func id(_ title: String) -> String? {
            title == "Recordings" ? RecordingsBox.flipID
                : library.presets.shown.first { $0.name == title }?.id ?? library.albums.first { $0.title == title }?.id
        }
        if let title = TVMockLibrary.argument("--mock-grid"), let id = id(title) { focusTile(id) }
        if let title = TVMockLibrary.argument("--mock-grid-open"), let id = id(title) {
            Task {
                try? await Task.sleep(for: .seconds(2))
                if let preset = library.presets.shown.first(where: { $0.id == id }) { open(preset) } else { openFromGrid(id) }
            }
        }
    }

    private func focusTile(_ id: String) {
        reveal = id
    }

    /// The grid has no flow that takes the focus when it lands nowhere (TVFlowRemoteView), so once the library has
    /// faded in and a sleeve had the time to take the focus, a focus that is nowhere goes to the album view's control
    /// above the sleeves.
    private func keepGridFocus() {
        Task {
            try? await Task.sleep(for: .seconds(TVFlowRemoteView.screenFade + 0.3))
            guard TVScreenShown.library, showsGrid, tile == nil, control == nil, menuAlbum == nil, reveal == nil else { return }
            control = .view(.grid)
        }
    }

    private func play(_ album: Album) {
        if album.id == playingAlbumID {
            player.togglePlay()
        } else {
            player.play(album)
        }
    }

    // MARK: Presets

    /// Play/Pause on a preset: a new queue of it, or a pause of the one that plays.
    private func play(_ preset: SongPreset) {
        if preset.id == player.queuePresetID, !player.ended {
            player.togglePlay()
        } else {
            player.play(preset)
        }
    }

    /// A click on a preset plays a new queue of it and shows Now Playing. The preset that plays goes on, as the album that
    /// plays does.
    private func open(_ preset: SongPreset) {
        if preset.id != player.queuePresetID || player.ended {
            guard player.play(preset) else { return }
        } else if player.paused {
            player.togglePlay()
        }
        showNowPlaying()
    }

    // MARK: Shelves

    /// Add to Top Shelf, Remove from Top Shelf and Unhide Album bring the album into view where it went, as on the
    /// iPhone. After Hide Album, the next album takes its place in front.
    static func reveals(_ change: TVShelfChange) -> Bool { change != .hidden(true) }

    /// A change from the menu of the front cover: the flow stands behind the shelves as they are now, and rides to the
    /// album where it went.
    private func changeShelf(_ album: Album, _ change: TVShelfChange) {
        let flow = library.flow
        library.change(album, change)
        stand(shelfLayout)
        guard Self.reveals(change), let index = library.albums.firstIndex(where: { $0.id == album.id }) else { return }
        flow.unflip()
        if reduceMotion { flow.jump(to: index) } else { flow.goTo(index, omega: 7) }
    }

    // MARK: Remote

    private func actions(layout: SleeveFlowLayout) -> TVFlowRemote.Actions {
        let flow = library.flow
        return TVFlowRemote.Actions(
            step: { by in
                // The presets and the Recordings box stand before the first album of the top shelf.
                let to = min(max(flow.front + by, -flow.lead), library.albums.count - 1)
                guard to != flow.front || abs(flow.pos - Double(to)) > 0.01 else { return }
                if reduceMotion { flow.jump(to: to) } else { flow.goTo(to) }
            },
            riffle: { riffle in
                switch riffle {
                case .down:
                    flow.touchDown(at: CACurrentMediaTime(), screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum,
                                   tuning: Self.tuning(pointsPerAlbum: layout.pointsPerAlbum))
                case let .moved(delta, time):
                    if flow.motion.mode != .drag {
                        flow.touchDown(at: time, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum,
                                       tuning: Self.tuning(pointsPerAlbum: layout.pointsPerAlbum))
                        flow.start(after: 0, at: time)
                    }
                    // A finger that moves right brings the next albums to the front, as the focus follows the finger
                    // everywhere else on tvOS.
                    flow.drag(Double(delta) * layout.pointsPerAlbum / Self.surfacePerAlbum, at: time)
                case let .lifted(time):
                    flow.release(at: time, coast: true, fastest: true)
                case .settle:
                    flow.settle()
                }
            },
            turn: { back in
                guard let album = library.album(at: flow.front) else { return }
                if back {
                    // The highlight starts on the song that plays, when the album plays.
                    library.backTrack = player.song.flatMap { song in album.songs.firstIndex { library.entry(of: $0) == song.entry } } ?? 0
                    if reduceMotion { flow.holdFlip(id: album.id, at: 1) } else { flow.showBack(true, id: album.id) }
                } else {
                    if reduceMotion { flow.unflip() } else { flow.showBack(false, id: nil) }
                }
            },
            moveTrack: { by in
                guard let album = library.album(at: flow.front) else { return }
                library.backTrack = min(max(library.backTrack + by, 0), album.songs.count - 1)
            },
            playTrack: {
                guard let album = library.album(at: flow.front) else { return }
                player.play(album, from: library.backTrack)
                showNowPlaying()
            },
            playAlbum: {
                if let preset = library.preset(at: flow.front) { return open(preset) }
                guard let album = library.album(at: flow.front) else { return }
                if album.id != playingAlbumID || player.ended {
                    player.play(album)
                } else if player.paused {
                    player.togglePlay()
                }
                showNowPlaying()
            },
            playPause: {
                if let preset = library.preset(at: flow.front) { return play(preset) }
                guard let album = library.album(at: flow.front) else { return }
                play(album)
            },
            showsTracks: { flow.flippedID != nil },
            hold: {
                // The Recordings box and the presets have no shelf of their own.
                guard flow.front >= 0, let album = library.album(at: flow.front) else { return }
                flow.settle()
                menuAlbum = album
            },
            focused: { focused in if focused { flowFocused = true } },
            focusElsewhere: { control != nil || menuAlbum != nil || showsGrid }
        )
    }

    /// The travel on the touch surface for each album of a slow swipe, in the points that it reports, about one for
    /// each point of the screen across its width: a slow swipe across the whole surface riffles six albums.
    static let surfacePerAlbum = 320.0
    /// Thumb speeds on the touch surface, in its points a second, where a swipe starts to riffle more albums than its
    /// travel and where it riffles the most. Swipes up to the first one move the flow evenly with the thumb, and a fast
    /// flick from the middle to the edge or from edge to edge crosses most of the library.
    static let slowSurfaceSpeed = 1500.0
    static let fastSurfaceSpeed = 6000.0
    /// The fastest that a flick carries the flow on after the thumb lifts, in albums a second, and how long it carries
    /// on: a fast flick glides on through tens of albums.
    static let coastLimit = 80.0
    static let momentum = 0.7

    /// The flow's motion for the Siri Remote, whose speeds are given in the points of the touch surface.
    static func tuning(pointsPerAlbum: Double) -> SleeveFlowMotion.Tuning {
        let flowPerSurface = pointsPerAlbum / surfacePerAlbum
        return SleeveFlowMotion.Tuning(coastLimit: coastLimit, slowSpeed: slowSurfaceSpeed * flowPerSurface,
                                       fastSpeed: fastSurfaceSpeed * flowPerSurface, momentum: momentum)
    }
}

/// Add to Top Shelf or Remove from Top Shelf, and Hide Album or Unhide Album, with the iPhone's words, in the menu that
/// a held click opens on the front cover or on a sleeve of the grid. A hidden album stands on the bottom shelf, and
/// only Unhide Album takes it off.
struct TVShelfButtons: View {
    @Environment(TVLibrary.self) private var library
    let album: Album
    let change: (TVShelfChange) -> Void

    var body: some View {
        if library.isHidden(album) {
            Button("Unhide Album", systemImage: "eye") { change(.hidden(false)) }
        } else {
            if library.isShelved(album) {
                Button("Remove from Top Shelf", systemImage: "rectangle.stack.badge.minus") { change(.top(false)) }
            } else {
                Button("Add to Top Shelf", systemImage: "rectangle.stack.badge.plus") { change(.top(true)) }
            }
            Button("Hide Album", systemImage: "eye.slash") { change(.hidden(true)) }
        }
    }
}

/// What the flow stands before its first album and after its last: the Recordings box and the presets by their ids, the
/// albums of the top shelf and the hidden albums.
private struct TVShelfLayout: Equatable {
    var openers: [String]
    var shelf: Int
    var hidden: Int
    var count: Int
}

enum TVLibraryControl: Hashable {
    case order(AlbumOrder)
    case view(AlbumView)
    case nowPlaying
}

/// The row under the flow and above the grid: the order of the albums, the vinyl cabinet or the grid, and the way back
/// to Now Playing while a song plays.
private struct TVLibraryControls: View {
    @Environment(TVLibrary.self) private var library
    @Environment(TVPlayer.self) private var player
    var focus: FocusState<TVLibraryControl?>.Binding
    let showNowPlaying: () -> Void
    let pickView: (AlbumView) -> Void

    /// Smart first, as the library opens in it, then the orders of the iPhone.
    static let orders: [AlbumOrder] = [.smart, .alphabetical, .added, .random]
    /// The album views of the iPhone's switch, without Adaptive.
    static let views: [AlbumView] = [.cabinet, .grid]

    var body: some View {
        HStack(alignment: .bottom, spacing: 60) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Order")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .padding(.leading, 8)
                HStack(spacing: 16) {
                    ForEach(Self.orders, id: \.self) { order in
                        Button(order.title) { library.setOrder(order) }
                            .buttonStyle(TVChipStyle(selected: library.order == order))
                            .focused(focus, equals: .order(order))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("View")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .padding(.leading, 8)
                HStack(spacing: 16) {
                    ForEach(Self.views, id: \.self) { view in
                        Button(view.name) { pickView(view) }
                            .buttonStyle(TVChipStyle(selected: library.view == view))
                            .focused(focus, equals: .view(view))
                    }
                }
            }
            if player.song != nil {
                Button(action: showNowPlaying) {
                    HStack(spacing: 14) {
                        TVPlayingBars()
                        Text("Now Playing")
                    }
                }
                .buttonStyle(TVChipStyle(selected: false))
                .focused(focus, equals: .nowPlaying)
            }
        }
        .focusSection()
        .padding(.top, 6)
    }
}

/// A small control in the row under the flow: muted at rest, lifted and lit while it has the focus, and marked with a
/// check while it is the one picked.
private struct TVChipStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        TVChip(configuration: configuration, selected: selected)
    }
}

private struct TVChip: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(spacing: 10) {
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 22, weight: .bold))
            }
            configuration.label
        }
        .font(.system(size: 28, weight: selected ? .bold : .semibold))
        .foregroundStyle(focused ? Color.black : selected ? Theme.ink : Theme.muted)
        .padding(.horizontal, 28)
        .frame(height: 64)
        .background {
            Capsule(style: .continuous)
                .fill(focused ? AnyShapeStyle(Color.white) : AnyShapeStyle(Theme.fill))
        }
        .scaleEffect(focused ? 1.08 : configuration.isPressed ? 0.97 : 1)
        .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 18, y: 10)
        .animation(.spring(duration: 0.25, bounce: 0.2), value: focused)
    }
}

/// A Mac that doesn't answer, or a library without albums, with the action that tries again.
private struct TVLibraryNotice: View {
    let title: String
    let symbol: String
    let action: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: symbol)
                .font(.system(size: 90, weight: .light))
                .foregroundStyle(Theme.muted)
            Text(title)
                .font(Theme.font(44, .bold))
                .foregroundStyle(Theme.ink)
            Button(action, action: retry)
                .buttonStyle(TVChipStyle(selected: false))
        }
    }
}

/// The state of the Mac while its last albums show: a dot and its words, never shaped like a button.
private struct TVLibraryStatus: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Theme.redText)
                .frame(width: 12, height: 12)
            Text(text)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(Theme.redText)
        }
    }
}
