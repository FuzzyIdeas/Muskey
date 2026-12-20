import SwiftUI

/// The long operations of the app at the bottom of the songs face (`SongsWork`), wherever they started and also after
/// iOS closed the app: the first one in a glass capsule, with a ring of the part done around its record or its symbol,
/// its name, the step and how far it got, and its Stop, Resume or Retry. While more than one runs, a count sits on the
/// ring, and a tap opens the list of all of them. With one, a tap goes where the work came from: the song's player, the
/// add's link, the album, or Settings. The library sync has nowhere to go, so a tap opens it in place, with how far it
/// got and its Pause.
struct SongsWorkPill: View {
    let state: SongsState
    let glass: Namespace.ID
    @Environment(AppModel.self) private var model
    @State private var open = false
    /// The popover shows the library sync rather than the list. A row of the list swaps it in, in the same popover.
    @State private var syncShown = false

    static func shows(_ model: AppModel, _ state: SongsState) -> Bool {
        !SongsWork.pill(model, state).isEmpty
    }

    var body: some View {
        let items = SongsWork.pill(model, state)
        if let lead = items.first {
            SongsWorkRow(work: lead, count: items.count, state: state) {
                if items.count > 1 {
                    Haptics.tap()
                    syncShown = false
                    open = true
                } else if lead.kind == .sync {
                    Haptics.tap()
                    syncShown = true
                    open = true
                } else {
                    SongsWorkActions.open(lead, model: model, state: state)
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .frame(height: SongsFloatingControls.size)
            .faceGlass(.regular.interactive(), in: .capsule)
            .glassEffectID("work", in: glass)
            // A sideways swipe takes the pill away: failures are dismissed, and the work that runs keeps running out
            // of sight, in its own screen and under Add a Link.
            .swipeAway { SongsWorkActions.sweep(items, model: model, state: state) }
            .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                Group {
                    if syncShown {
                        SongsSyncCard(state: state) { open = false }
                    } else {
                        SongsWorkList(state: state) { work in
                            if work.kind == .sync {
                                syncShown = true
                            } else {
                                open = false
                                SongsWorkActions.open(work, model: model, state: state)
                            }
                        }
                    }
                }
                .presentationCompactAdaptation(.popover)
            }
            .onChange(of: items.map(\.kind)) { _, kinds in
                if !syncShown, kinds.count < 2 { open = false }
                if syncShown, !kinds.contains(.sync) { open = false }
            }
        }
    }
}

/// Every long operation, one row each with its own button, from the pill's tap while more than one runs.
struct SongsWorkList: View {
    let state: SongsState
    let tapped: (SongsWork) -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = SongsWork.pill(model, state)
        VStack(spacing: 4) {
            ForEach(items) { work in
                SongsWorkRow(work: work, count: 1, state: state) {
                    tapped(work)
                }
                .padding(.horizontal, 8)
                .frame(height: 52)
            }
        }
        .padding(.vertical, 8)
        .frame(width: 360)
        .accessibilityIdentifier("work-list")
    }
}

/// One operation: its disc with the ring, its name and line, and its button. `count` above 1 puts the number of
/// operations on the ring, for the pill.
struct SongsWorkRow: View {
    let work: SongsWork
    let count: Int
    let state: SongsState
    let tap: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Button(action: tap) {
                HStack(spacing: 10) {
                    SongsWorkDisc(work: work, count: count)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(work.title)
                            .themeFont(15, .bold)
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Text(work.line)
                            .themeFont(13)
                            .monospacedDigit()
                            .foregroundStyle(work.failed ? Theme.redText : Theme.muted)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(count > 1 ? "\(work.title), and \(count - 1) more" : work.title)
            .accessibilityValue(work.line)
            .accessibilityIdentifier(count > 1 ? "work-pill" : "work-\(work.identifier)")
            control
        }
        .contextMenu { SongsWorkActions.menu(work, model: model, state: state) }
    }

    @ViewBuilder private var control: some View {
        switch work.control {
        case .none:
            EmptyView()
        case .stop:
            glyphButton("stop.fill", label: SongsWorkActions.stopTitle(work), id: "stop") { SongsWorkActions.stop(work, model: model, state: state) }
        case .pause:
            glyphButton("pause.fill", label: "Pause syncing", id: "pause") { SongsWorkActions.pause(work, model: model, state: state) }
        case let .albumStop(finished):
            Menu {
                Button("Keep currently downloaded songs (\(spacedCount(finished)))") { state.endAlbum(keep: true) }
                    .disabled(finished == 0)
                Button("Delete downloaded songs", role: .destructive) { state.endAlbum(keep: false) }
            } label: {
                SongsWorkGlyph(symbol: "stop.fill")
            }
            .accessibilityLabel("Stop adding the album")
            .accessibilityIdentifier("work-\(work.identifier)-stop")
        case .resume:
            capsule("Resume", symbol: "play.fill", ink: Theme.honeyText, tint: Theme.honeyTint) {
                SongsWorkActions.resume(work, model: model, state: state)
            }
        case .retry:
            capsule("Retry", symbol: "arrow.clockwise", ink: Theme.redText, tint: Theme.redTint) {
                SongsWorkActions.retry(work, model: model, state: state)
            }
        }
    }

    private func glyphButton(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            Haptics.tick()
        } label: {
            SongsWorkGlyph(symbol: symbol)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier("work-\(work.identifier)-\(id)")
    }

    private func capsule(_ title: String, symbol: String, ink: Color, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            action()
            Haptics.tick()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                Text(title)
                    .themeFont(13, .bold)
            }
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(ink)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(tint, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("work-\(work.identifier)-\(title.lowercased())")
    }
}

/// The round button at the end of a work's row, like Stop.
struct SongsWorkGlyph: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.ink)
            .frame(width: 32, height: 32)
            .background(Theme.fill, in: .circle)
            .contentShape(.circle)
    }
}

/// The song's record, the pasted list's cover or the work's symbol, inside a ring of the part done: honey while it
/// runs, dimmed while it is paused, red after a failure, and a quarter that turns while the part done isn't known.
/// `count` above 1 puts the number of operations on the ring, for the pill.
struct SongsWorkDisc: View {
    let work: SongsWork
    var count = 1

    var body: some View {
        ZStack {
            Circle().stroke(Theme.fill, lineWidth: 2.5)
            if work.failed {
                Circle().stroke(Theme.redText, lineWidth: 2.5)
            } else if let progress = work.progress {
                Circle()
                    .trim(from: 0, to: max(0.02, min(1, progress)))
                    .stroke(work.paused ? SongsPalette.honey.opacity(0.5) : SongsPalette.honey, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.3), value: progress)
            } else {
                SongsWorkSpinner()
            }
            inner
        }
        .frame(width: 40, height: 40)
        .overlay(alignment: .topTrailing) {
            if count > 1 {
                SongsCountBadge(count: count)
                    .offset(x: 5, y: -3)
            }
        }
    }

    @ViewBuilder private var inner: some View {
        if let song = work.song {
            SongsRecord(song: song, size: 30, shadow: false)
        } else if let cover = work.cover {
            AsyncImage(url: cover) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                symbolDisc
            }
            .frame(width: 30, height: 30)
            .clipShape(.circle)
        } else {
            symbolDisc
        }
    }

    private var symbolDisc: some View {
        Image(systemName: work.symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.muted)
            .frame(width: 30, height: 30)
            .background(Theme.fill, in: .circle)
    }
}

/// A small count on the corner of a glyph: the operations on the pill's ring, and the songs of the Queue and the
/// operations on the tabs of the iPad's sidebar. VoiceOver reads the count from the view that it sits on.
struct SongsCountBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: spacedCount(count))
            .font(Theme.font(11, .bold))
            .monospacedDigit()
            .foregroundStyle(Theme.honeyText)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(Theme.honeyTint, in: .capsule)
            .fixedSize()
            .accessibilityHidden(true)
    }
}

extension SongsWork {
    /// The part of the accessibility identifiers of the work's row and buttons that names the kind of work.
    var identifier: String {
        switch kind {
        case .separation: "separation"
        case .album: "album"
        case .song: "song"
        case .playlist: "playlist"
        case .sync: "sync"
        case .analyze: "analyze"
        case let .model(kind): "model-\(kind.rawValue)"
        case .notes: "notes"
        case .instruments: "instruments"
        }
    }
}

/// A quarter of the ring that turns, for work whose part done isn't known yet.
struct SongsWorkSpinner: View {
    var lineWidth: CGFloat = 2.5
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.25)
            .stroke(SongsPalette.honey, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 1.2).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
    }
}

/// What the pill's taps, buttons and menus do for each kind of work.
@MainActor
enum SongsWorkActions {
    static func open(_ work: SongsWork, model: AppModel, state: SongsState) {
        switch work.kind {
        case .separation:
            if let song = model.accurate.requestSong { state.play(song, .single) }
        case .album:
            state.showAlbumAdd()
        case .song:
            // The link fills the bar, whose row shows the song.
            if let url = state.link?.url { state.query = url.absoluteString }
        case let .playlist(link):
            if let album = album(of: link, model: model) { state.reveal(album) }
        case .analyze:
            if let name = model.keys.batchAlbum, let album = model.library.artists.flatMap(\.albums).first(where: { $0.title == name }) {
                state.reveal(album)
            }
        case .sync, .model:
            state.showSettings = true
        case .notes:
            state.flipToPlayer()
        case .instruments:
            break
        }
    }

    static func stop(_ work: SongsWork, model: AppModel, state: SongsState) {
        switch work.kind {
        case .separation: model.accurate.stop()
        case .song: state.stopLink()
        case .sync: model.mac?.stopSync()
        case .analyze: model.keys.stopAll()
        case let .model(kind): model.models?.remove(kind)
        default: break
        }
    }

    /// Stops the library sync and holds the next ones until Resume. The files copied so far stay, and Resume goes on
    /// from there.
    static func pause(_ work: SongsWork, model: AppModel, state: SongsState) {
        guard work.kind == .sync else { return }
        SyncActivity.shared.pause()
        model.mac?.stopSync()
    }

    static func resume(_ work: SongsWork, model: AppModel, state: SongsState) {
        switch work.kind {
        case .separation: model.accurate.resume()
        case .album: addAgain(state)
        case .sync:
            SyncActivity.shared.resume()
            Task {
                try? await model.mac?.sync(manual: true)
                // A Resume right after Pause waits for the stopped sync to end, which doesn't start a new one.
                if SyncActivity.shared.resuming { try? await model.mac?.sync(manual: true) }
            }
        default: break
        }
    }

    static func retry(_ work: SongsWork, model: AppModel, state: SongsState) {
        switch work.kind {
        case .separation: model.accurate.retry()
        case .song: if let url = state.link?.url { state.download(url, play: false) }
        case .album: addAgain(state)
        case let .playlist(link): if let album = album(of: link, model: model) { state.syncPlaylist(album) }
        case .sync: Task { try? await model.mac?.sync(manual: true) }
        default: break
        }
    }

    /// A swipe on the pill: failures that can be dismissed are, and the rest leaves the pill until it ends or fails.
    static func sweep(_ items: [SongsWork], model: AppModel, state: SongsState) {
        for work in items {
            if work.dismissable {
                dismiss(work, model: model, state: state)
            } else {
                state.sweptWork.insert(work.swept)
            }
        }
    }

    static func dismiss(_ work: SongsWork, model: AppModel, state: SongsState) {
        switch work.kind {
        case .separation: model.accurate.dismiss()
        case .song: if state.link?.failed == true { state.link = nil }
        case .album: state.dismissAlbum()
        case let .playlist(link): PlaylistSyncs.shared.dismissFailure(link)
        case .sync: SyncActivity.shared.dismissFailure()
        default: break
        }
    }

    static func stopTitle(_ work: SongsWork) -> String {
        switch work.kind {
        case .separation: "Stop accurate stem separation"
        case .sync: "Stop Syncing"
        case .analyze: "Stop Analyzing Keys"
        case .model: "Stop Downloading"
        default: "Stop"
        }
    }

    @ViewBuilder
    static func menu(_ work: SongsWork, model: AppModel, state: SongsState) -> some View {
        switch work.kind {
        case .separation where work.song != nil: Button("Play", systemImage: "play") { open(work, model: model, state: state) }
        case .album: Button("Show Album Add", systemImage: "square.stack") { open(work, model: model, state: state) }
        case .playlist, .analyze: Button("Show Album", systemImage: "square.stack") { open(work, model: model, state: state) }
        case .sync, .model: Button("Show in Settings", systemImage: "gearshape") { open(work, model: model, state: state) }
        default: EmptyView()
        }
        switch work.control {
        case .stop: Button(stopTitle(work), systemImage: "stop.fill") { stop(work, model: model, state: state) }
        case .pause: Button("Pause syncing", systemImage: "pause.fill") { pause(work, model: model, state: state) }
        case .resume: Button("Resume", systemImage: "play.fill") { resume(work, model: model, state: state) }
        case .retry: Button("Retry", systemImage: "arrow.clockwise") { retry(work, model: model, state: state) }
        case .albumStop, .none: EmptyView()
        }
        if work.dismissable {
            Button("Dismiss", systemImage: "xmark") { dismiss(work, model: model, state: state) }
        }
    }

    private static func addAgain(_ state: SongsState) {
        guard let adding = state.addingAlbum, let details = adding.details else { return state.showAlbumAdd() }
        state.addAlbum(details, from: adding.url, onIPhone: adding.place.onIPhone)
    }

    private static func album(of link: String, model: AppModel) -> Album? {
        model.library.artists.flatMap(\.albums).first { PlaylistSyncs.shared.playlist(for: $0)?.link == link }
    }
}

extension View {
    /// A floating pill that a sideways swipe takes away. The pill follows the finger, then slides out past the edge
    /// after a swipe of 90 points or a quick flick, and `dismiss` runs once it is out of sight. The swipe has priority
    /// over the pill's taps, so a swipe that ends on a button never presses it.
    func swipeAway(moved: ((CGFloat) -> Void)? = nil, dismiss: @escaping () -> Void) -> some View {
        modifier(SwipeAway(moved: moved, dismiss: dismiss))
    }
}

private struct SwipeAway: ViewModifier {
    /// How far the swipe moved the pill, as a part of its width.
    let moved: ((CGFloat) -> Void)?
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How far the swipe moved the pill.
    @State private var swipe: CGFloat = 0
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .offset(x: swipe)
            .opacity(1 - min(0.8, abs(swipe) / max(1, width)))
            .highPriorityGesture(
                DragGesture(minimumDistance: 14)
                    .onChanged { drag in
                        guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                        swipe = drag.translation.width
                    }
                    .onEnded { drag in
                        let far = abs(drag.translation.width) > 90 || abs(drag.predictedEndTranslation.width) > 220
                        guard far, abs(drag.translation.width) > abs(drag.translation.height) else {
                            return withAnimation(.spring(duration: 0.3)) { swipe = 0 }
                        }
                        Haptics.tick()
                        let side: CGFloat = drag.translation.width < 0 ? -1 : 1
                        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.2)) {
                            swipe = side * (width + 40)
                        } completion: {
                            dismiss()
                            swipe = 0
                        }
                    }
            )
            .accessibilityAction(named: "Dismiss", dismiss)
            .onChange(of: swipe) { _, swipe in moved?(min(1, abs(swipe) / max(1, width))) }
    }
}
