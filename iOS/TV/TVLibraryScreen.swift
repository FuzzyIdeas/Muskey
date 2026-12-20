import QuartzCore
import SwiftUI

/// The library of the Mac that an iPhone shared with this TV: its albums in the vinyl cabinet of the iPhone, laid out as
/// a row across the screen, with the order of the albums under it. Playing an album shows Now Playing, and the Back
/// button on Now Playing comes back here while the music plays on.
struct TVLibraryScreen: View {
    @Environment(TVLibrary.self) private var library
    @Environment(TVPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var control: TVLibraryControl?
    /// The flow has the focus, which the controls under it take after a click down.
    @State private var flowFocused = true
    let showNowPlaying: () -> Void

    /// The room under the flow for the order and the Now Playing button.
    static let controlsHeight: CGFloat = 150

    var body: some View {
        GeometryReader { box in
            let layout = SleeveFlowLayout(size: box.size, vertical: false,
                                          insets: EdgeInsets(top: 70, leading: 0, bottom: Self.controlsHeight, trailing: 0), textScale: 1.45)
            ZStack(alignment: .topLeading) {
                switch content {
                case .albums:
                    TVFlow(albums: library.albums, flow: library.flow, layout: layout, playingID: playingAlbumID, spinning: player.playing,
                           backTrack: library.backTrack, playingEntry: player.song?.entry, artwork: library.artwork)
                        // The sleeves dim a little while the controls under them have the focus.
                        .opacity(flowFocused ? 1 : 0.55)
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
                TVLibraryControls(focus: $control, showNowPlaying: showNowPlaying)
                    .frame(width: box.size.width, height: Self.controlsHeight, alignment: .top)
                    .offset(y: box.size.height - Self.controlsHeight)
                if library.phase == .unreachable, !library.albums.isEmpty {
                    TVLibraryStatus(text: "\(quotedName(library.mac?.name ?? "Mac")) not reachable")
                        .frame(width: box.size.width - 120, alignment: .trailing)
                        .offset(x: 60, y: 40)
                }
            }
            .onAppear { setUp(layout) }
            .onChange(of: library.albums.count) { _, count in library.flow.setCount(count) }
            .onChange(of: library.draws) {
                library.flow.unflip()
                library.flow.setCount(library.albums.count)
                library.flow.riffleToStart(reduceMotion: reduceMotion)
            }
            .onChange(of: library.flow.front) {
                // A cover turned over turns back once another album comes to the front.
                if let id = library.flow.flippedID, library.albums.indices.contains(library.flow.front), library.albums[library.flow.front].id != id {
                    library.flow.unflip()
                }
            }
            .onChange(of: control) { _, control in flowFocused = control == nil }
            // A click on an album of the Top Shelf while the library shows.
            .onChange(of: library.shownAlbumID) { _, id in
                guard id != nil, let id = library.takeShownAlbum(), let index = library.albums.firstIndex(where: { $0.id == id }) else { return }
                control = nil
                library.flow.unflip()
                if reduceMotion { library.flow.jump(to: index) } else { library.flow.goTo(index) }
            }
        }
        .ignoresSafeArea()
    }

    private enum Content { case albums, loading, unreachable, empty }

    private var content: Content {
        if !library.albums.isEmpty { return .albums }
        switch library.phase {
        case .loading, .noMac: return .loading
        case .unreachable: return .unreachable
        case .ready: return .empty
        }
    }

    /// The album of the song that plays, which spins the record beside its sleeve.
    private var playingAlbumID: String? {
        if let id = player.queueAlbumID { return id }
        return player.song.flatMap { library.album(of: $0.entry)?.id }
    }

    private func setUp(_ layout: SleeveFlowLayout) {
        let flow = library.flow
        flow.vertical = false
        flow.setCount(library.albums.count)
        TVMockLibrary.pose(library, player: player)
        // An album that a Top Shelf item opened stands in front. Back from Now Playing, the album that plays does, still
        // turned over to its tracks when they were what it was played from.
        if let id = library.takeShownAlbum() ?? playingAlbumID, let index = library.albums.firstIndex(where: { $0.id == id }) {
            if flow.flippedID != id { flow.unflip() }
            flow.jump(to: index)
        }
        if TVMockLibrary.argument("--mock-sort-row") != nil {
            Task {
                try? await Task.sleep(for: .seconds(0.6))
                control = .order(library.order)
            }
        }
    }

    // MARK: Remote

    private func actions(layout: SleeveFlowLayout) -> TVFlowRemote.Actions {
        let flow = library.flow
        return TVFlowRemote.Actions(
            step: { by in
                let to = min(max(flow.front + by, 0), library.albums.count - 1)
                guard to != flow.front || abs(flow.pos - Double(to)) > 0.01 else { return }
                if reduceMotion { flow.jump(to: to) } else { flow.goTo(to) }
            },
            riffle: { riffle in
                switch riffle {
                case .down:
                    flow.touchDown(at: CACurrentMediaTime(), screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
                case let .moved(delta, time):
                    if flow.motion.mode != .drag {
                        flow.touchDown(at: time, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
                        flow.start(after: 0, at: time)
                    }
                    // A finger that moves left brings the next albums to the front.
                    flow.drag(-Double(delta) * Self.surfaceGain, at: time)
                case let .lifted(time):
                    flow.release(at: time, coast: true)
                case .settle:
                    flow.settle()
                }
            },
            turn: { back in
                guard library.albums.indices.contains(flow.front) else { return }
                let album = library.albums[flow.front]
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
            playPause: {
                guard let album = library.album(at: flow.front) else { return }
                if album.id == playingAlbumID {
                    player.togglePlay()
                } else {
                    player.play(album)
                }
            },
            showsTracks: { flow.flippedID != nil },
            focused: { focused in if focused { flowFocused = true } }
        )
    }

    /// Points of the flow for each point that the finger moves on the touch surface, which reports about one point for
    /// each point of the screen across its width.
    static let surfaceGain = 1.6
}

enum TVLibraryControl: Hashable {
    case order(AlbumOrder)
    case nowPlaying
}

/// The row under the flow: the order of the albums, and the way back to Now Playing while a song plays.
private struct TVLibraryControls: View {
    @Environment(TVLibrary.self) private var library
    @Environment(TVPlayer.self) private var player
    var focus: FocusState<TVLibraryControl?>.Binding
    let showNowPlaying: () -> Void

    /// Smart first, as the library opens in it, then the orders of the iPhone.
    static let orders: [AlbumOrder] = [.smart, .alphabetical, .added, .random]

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
            if player.song != nil {
                Button(action: showNowPlaying) {
                    Label("Now Playing", systemImage: "waveform")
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
