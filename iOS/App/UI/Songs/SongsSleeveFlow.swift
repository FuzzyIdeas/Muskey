import CoreImage
import CoreText
import QuartzCore
import SwiftUI
import Synchronization
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The rail's own flow, and the animation of the rail's own changes, which the sleeves follow when the riffle gets
/// taller or shorter.
struct SleeveFlowRail {
    let flow: SleeveFlowModel
    var resize: Animation?
}

/// The flow's layers, laid out for a height that SwiftUI moves through on every frame of an animated change. In the
/// iPad's rail the sleeves then move and spread with the riffle's frame while Recents opens or closes above it. Laid
/// out for the new height at once, they jumped there while the frame around them was still moving. The songs face
/// changes height at once, as it always has.
private struct SleeveFlowHeight<Content: View>: View, Animatable {
    var height: CGFloat
    let animated: Bool
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { animated ? height : 0 }
        set { if animated { height = newValue } }
    }

    var body: some View { content(height) }
}

/// The rail's riffle fades into the glass at both ends, over the room that the front sleeve keeps from each end, where
/// the sleeves of the stacks reach.
private struct SleeveFlowEnds: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: SleeveFlowLayout.margin)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: SleeveFlowLayout.margin)
        }
    }
}

/// The page's colour behind the status bar and under the row of buttons, over the column's most blurred sleeves, so the
/// time and the buttons read over any cover.
private struct SleeveFlowShades: View {
    /// The depth of each shade, from its edge of the screen, and the page's colour at that edge.
    let top: (depth: CGFloat, amount: Double)
    let bottom: (depth: CGFloat, amount: Double)

    /// The column of an upright iPad window: under the status bar, and behind the row of buttons.
    init(column layout: SleeveFlowLayout) {
        top = (layout.insets.top + 30, 0.5)
        bottom = (layout.insets.bottom + layout.foot, 0.45)
    }

    /// The bands at the top and bottom of an iPhone's screen, behind the status bar and the controls.
    init(top: CGFloat, bottom: CGFloat) {
        self.top = (top, 0.35)
        self.bottom = (bottom, 0.2)
    }

    var body: some View {
        VStack(spacing: 0) {
            shade(top.amount, from: .top)
                .frame(height: top.depth)
            Spacer(minLength: 0)
            shade(bottom.amount, from: .bottom)
                .frame(height: bottom.depth)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Eased, so the shade has no edge where it ends.
    private func shade(_ amount: Double, from edge: UnitPoint) -> some View {
        let stops = (0 ... 6).map { i in
            let t = Double(i) / 6
            return Gradient.Stop(color: Theme.background.opacity(amount * (1 - t * t * (3 - 2 * t))), location: t)
        }
        return LinearGradient(stops: stops, startPoint: edge, endPoint: edge == .top ? .bottom : .top)
    }
}

/// The flow of the songs face lays out under the status bar and the home indicator, which its stacks reach.
private struct FullScreenFlow: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.ignoresSafeArea() } else { content }
    }
}

// MARK: Flow

/// The albums of Smart and Random as vinyl sleeves that fill the songs face: a column of sleeves standing almost
/// edge-on, with the one in front facing the eye and its title and artist floating over it. A drag anywhere riffles
/// through them, slowly one sleeve at a time and fast to an end in one swipe. A tap on the front sleeve plays its
/// album, a tap on another sleeve brings it to the front, and a long press on the front sleeve opens its songs in a
/// sheet. In landscape the sleeves stand in a row, with the title under the front cover.
///
/// The top shelf stands one swipe back from the first album, behind a soft stop: the albums put on it, newest nearest,
/// then the presets, which a tap plays, and the Recordings box before them while there are recordings, which a tap opens. The flow still starts on the first
/// album, so the shelf is there to reach but never in the way. The hidden albums stand on the bottom shelf, one swipe
/// on from the last album, behind a soft stop as well.
struct SongsSleeveFlow: View {
    /// The albums of the top shelf, then the others, then the hidden albums.
    let albums: [Album]
    /// How many of the albums are on the top shelf.
    var shelf = 0
    /// How many of the albums are hidden, at the end.
    var hidden = 0
    let state: SongsState
    /// In the rail beside Now Playing on an iPad: a flow of its own, always a column, whose covers don't turn over
    /// and whose front sleeve rides under the finger.
    var rail: SleeveFlowRail?
    /// The blur where the stacks reach the screen's edges. Off where the flow stands inside a card, as on the tour,
    /// whose edges aren't the screen's. The rail never has it: the blur lays the page's colour under the sleeves, which
    /// showed as a dark band over the rail's glass, so the rail fades its stacks into the glass instead (PadRail).
    var edgeBlur = true
    /// In the column of an upright iPad window, which stands in a frame as tall as the screen: how far that frame
    /// reaches past the column on each side, and the room at its foot for the row of buttons (SleeveFlowLayout).
    var bleed: CGFloat = 0
    var foot: CGFloat = 0
    /// Riffle or Scroll whatever the setting says, as on the tour, whose card is no taller than a sleeve and a half.
    var motion: CabinetMotion?
    /// Takes a tap on the front sleeve instead of playing its album, as in the picker of an album's cover, whose sleeves
    /// don't turn over or open.
    var pick: ((Album) -> Void)?
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var size: CGSize = .zero
    @State private var insets = EdgeInsets()
    /// The window's safe area, for the blur behind the status bar and the home indicator. The faces lay out under both,
    /// so SwiftUI reports no safe area inside them.
    @State private var screenInsets = EdgeInsets()
    /// The Recordings box drawn into a picture, made after a change rather than while the body is evaluated.
    @State private var boxPicture: (key: String, image: UIImage)?
    @Environment(\.displayScale) private var displayScale

    /// The id that playing and opening an album pass for the flow, where a list would pass the row of a sleeve.
    static let rowID = "flow"
    /// With mocks, `--sleeve-flow-row` lays the flow out as a row on a portrait screen, as landscape does.
    private static let forcedRow = SongsTestProbe.enabled && ProcessInfo.processInfo.arguments.contains("--sleeve-flow-row")

    private var flow: SleeveFlowModel { rail?.flow ?? state.albumFlow }

    /// The Recordings box, on the songs face while there are recordings. The iPad's rail keeps to the albums.
    private var box: RecordingsBox? {
        guard rail == nil, pick == nil else { return nil }
        return RecordingsBox(model.studio?.recordings ?? [])
    }

    /// The presets between the box and the top shelf, the newest nearest to the shelf.
    private var presets: [SongPreset] { rail == nil && pick == nil ? model.shownPresets : [] }

    /// The preset at a place before the albums, or nil at the Recordings box.
    private func preset(at place: Int, presets: [SongPreset]) -> SongPreset? {
        let slot = place + presets.count
        return presets.indices.contains(slot) ? presets[slot] : nil
    }

    /// The sleeves before the first album, once the flow has room for them.
    private func openers(box: RecordingsBox?, boxImage: UIImage?, presets: [SongPreset], side: CGFloat) -> [SleeveFlowOpener] {
        guard flow.lead > 0, flow.lead == presets.count + (box == nil ? 0 : 1) else { return [] }
        // Smaller than the screen's pixels: the drawing is soft lines, and a dozen of them stay in memory.
        let pixels = min(Int(side * displayScale), 720)
        return (box == nil ? [] : [SleeveFlowOpener(id: RecordingsBox.flipID, image: boxImage)])
            + presets.map { SleeveFlowOpener(id: $0.id, image: PresetPictures.shared.picture(of: $0, named: true, pixels: pixels)) }
    }

    /// The rail stands on the album or playlist that plays: its place among the albums. Nil on the songs face, whose riffle
    /// stays where it was left, and for a song that no album lists.
    private var railFront: Int? {
        guard rail != nil, let song = model.player.song else { return nil }
        if case let .album(id) = model.player.context, let index = albums.firstIndex(where: { $0.id == id }) { return index }
        let id = model.library.albumID(of: song)
        return albums.firstIndex { $0.id == id }
    }

    /// Brings an album to the rail's front, unless a finger is on the sleeves.
    private func bring(_ index: Int) {
        guard flow.motion.mode != .drag else { return }
        flow.setCount(albums.count)
        // On the back of the page nobody sees the sleeves move.
        if reduceMotion || model.face != .player { flow.jump(to: index) } else { flow.goTo(index, omega: 7) }
    }

    /// With mocks, `--sleeve-flow-at=12.4` holds the flow between two sleeves, as in the middle of a riffle,
    /// `--caption=right` puts the title on the right, as after a drag on the left half, and `--cover-flipped` turns the
    /// front cover over to its songs, or `--cover-flipped=0.4` holds it that share of the way over.
    private static func holdForScreenshots(_ flow: SleeveFlowModel, albums: [Album]) {
        guard SongsTestProbe.enabled else { return }
        let args = ProcessInfo.processInfo.arguments
        if let at = args.first(where: { $0.hasPrefix("--sleeve-flow-at=") }).flatMap({ Double($0.dropFirst(17)) }) { flow.stand(at: at) }
        if args.contains("--caption=right") { flow.noteDrag(averageX: 0, width: 100, reduceMotion: true) }
        guard albums.indices.contains(flow.front) else { return }
        if args.contains("--cover-flipped") {
            flow.holdFlip(id: albums[flow.front].id, at: 1)
        } else if let share = args.first(where: { $0.hasPrefix("--cover-flipped=") }).flatMap({ Double($0.dropFirst(16)) }) {
            flow.holdFlip(id: albums[flow.front].id, at: share)
        }
    }

    var body: some View {
        // A row whenever the room is wider than tall: an iPhone held sideways, and an iPad in landscape, whose size
        // class stays regular both ways.
        let wide = size != .zero && size.width > size.height
        let vertical = rail != nil || (!Self.forcedRow && verticalSizeClass != .compact && !wide)
        // In the two columns of an upright iPad window the flow stands in the left one, beside the album's details: its
        // front sleeve moves with the finger, and its stacks blur more the nearer they come to the ends of the screen.
        let column = rail == nil && vertical && state.padColumns
        let shown = size == .zero ? CGSize(width: 402, height: 874) : size
        let riffle = motion.map { $0 == .riffle } ?? model.settings.riffles
        // Only the iPhone's flow lays out under the status bar: the rail and the column measure their own safe area.
        let screen = rail == nil && !column ? screenInsets : EdgeInsets()
        let layout = SleeveFlowLayout(size: shown, vertical: vertical, insets: insets, rail: rail != nil, column: column,
                                      bleed: bleed, foot: foot, riffle: riffle, screen: screen)
        let box = box
        let presets = presets
        let lead = presets.count + (box == nil ? 0 : 1)
        let boxKey = box.map { RecordingsBoxPicture.key($0, side: layout.side, scale: displayScale) }
        let openers = openers(box: box, boxImage: boxPicture?.key == boxKey ? boxPicture?.image : nil, presets: presets, side: layout.side)
        let before = flow.lead > 0 && flow.front < 0
        let presetInFront = before ? preset(at: flow.front, presets: presets) : nil
        let boxInFront = before && presetInFront == nil
        let front = before ? nil : albums.indices.contains(flow.front) ? albums[flow.front] : albums.first
        let waitingID = front.flatMap { waiting($0) ? $0.id : nil }
        let flippedID = flow.flippedID
        let flipped = flippedID.flatMap { id in albums.firstIndex { $0.id == id } }
        ZStack(alignment: .topLeading) {
            SleeveFlowHeight(height: shown.height, animated: rail?.resize != nil) { height in
                // The sleeves keep their size through the change; only the spacing of the stacks follows the height.
                let layout = height == shown.height ? layout
                    : SleeveFlowLayout(size: CGSize(width: shown.width, height: height), vertical: vertical, insets: insets,
                                       rail: rail != nil, column: column, bleed: bleed, foot: foot, riffle: riffle,
                                       screen: screen, side: layout.side)
                let layers = ZStack(alignment: .topLeading) {
                    // Core Animation draws the sleeves, and SwiftUI the turned cover, and in a row the sleeves near the
                    // front with the record between them.
                    let near = layout.showsRecord ? SleeveFlowStage.rowNear : 0
                    let turned = flipped == nil ? nil : flippedID
                    let focus: SleeveFlowFocus.Kind? = column ? .column : edgeBlur && rail == nil ? edgeBands(layout) : nil
                    if !SleeveFlowMeter.bare {
                        SleeveFlowStacks(albums: albums, flow: flow, layout: layout, near: near, expandedID: state.expandedAlbumID,
                                         waitingID: waitingID, flippedID: turned, openers: openers, focus: focus, artwork: model.artwork)
                            .frame(width: layout.size.width, height: layout.size.height)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    if near > 0 || turned != nil {
                        SleeveFlowStage(albums: albums, flow: flow, layout: layout, expandedID: state.expandedAlbumID,
                                        playingID: model.player.song.map(model.library.albumID(of:)), spinning: model.player.isPlaying,
                                        waitingID: waitingID, flippedID: turned, openers: openers, near: near)
                            .transaction { $0.animation = nil }
                    }
                    // The page's colour behind the status bar and the buttons, over the blurred ends of the stacks.
                    if column {
                        SleeveFlowShades(column: layout)
                    } else if edgeBlur, rail == nil, layout.vertical, case let .bands(top, bottom) = focus {
                        SleeveFlowShades(top: top, bottom: bottom)
                    }
                    // The search bar sits over the title while it is open, and the back of a turned cover has the title.
                    // The column shows it too, beside the album's details: the eye stays on the sleeves during a riffle.
                    SleeveFlowCaption(albums: albums, flow: flow, layout: layout, waitingID: waitingID)
                        .opacity((state.searching && rail == nil) || flippedID != nil ? 0 : 1)
                        .animation(.easeOut(duration: 0.2), value: state.searching || flippedID != nil)
                }
                if rail != nil {
                    // The rail's riffle stands on the rail's foot, which stays still while Recents opens or closes
                    // above it, so its top edge moves down or up with the riffle's height. Laid out from the frame's
                    // new top, the sleeves landed there in the first frame. Its fade and corners move with it.
                    GeometryReader { room in
                        layers
                            .frame(width: room.size.width, height: height, alignment: .topLeading)
                            .mask { SleeveFlowEnds() }
                            .clipShape(.rect(cornerRadius: 18, style: .continuous))
                            .offset(y: room.size.height - height)
                    }
                } else if column {
                    // The blur fades into the page over the gap before the album's details on the right. The page's
                    // colour over it, rather than a mask, which would draw the whole column offscreen on every frame.
                    layers
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .overlay(alignment: .trailing) {
                            LinearGradient(colors: [Theme.background.opacity(0), Theme.background], startPoint: .leading, endPoint: .trailing)
                                .frame(width: layout.bleed)
                                .allowsHitTesting(false)
                        }
                } else {
                    layers.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .modifier(SleeveFlowVoiceOver(front: front, value: presetInFront.map { "\($0.name), Preset" } ?? (boxInFront ? box?.voiceValue ?? "" : front.map(value) ?? ""),
                                          flow: flow, state: state, rowID: Self.rowID, box: boxInFront, preset: presetInFront,
                                          openRecordings: openRecordings, pick: pick))
            .accessibilityIdentifier(rail == nil ? "sleeve-flow" : "rail-flow")
            // Outside the flow's one VoiceOver element, so the back's songs can be reached one by one.
            if let flipped {
                SleeveFlowBack(album: albums[flipped], index: flipped, flow: flow, layout: layout, state: state)
            }
        }
        // The minimum keeps the sleeves, laid out for the size measured last, from holding the flow at that size: after a
        // turn of the screen it stayed as wide or as tall as before, and the covers were far too large.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(SleeveFlowGesture(layout: layout, flow: flow, reduceMotion: reduceMotion,
                                   enabled: { rail != nil || (!state.controlsOpen && !state.searching) },
                                   zone: { zone(at: $0, layout: layout) },
                                   frontID: { albums.indices.contains(flow.front) ? albums[flow.front].id : nil },
                                   tap: { tap(at: $0, layout: layout) },
                                   longPress: { longPress(at: $0, layout: layout) }))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
            if abs(new.width - size.width) > 0.5 || abs(new.height - size.height) > 0.5 {
                // In the rail the sleeves spread with the riffle's frame, on the same spring as the rail's own change.
                // The first size comes at once.
                if let resize = rail?.resize, size != .zero {
                    withAnimation(resize) { size = new }
                } else {
                    size = new
                }
            }
            screenInsets = Self.windowInsets()
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { new in
            // The rail floats inside the safe area, with none of its own.
            guard rail == nil else { return }
            // The keyboard of the search bar raises the bottom inset, and the sleeves stay where they are under it.
            insets = EdgeInsets(top: new.top, leading: new.leading, bottom: new.bottom > 80 ? insets.bottom : new.bottom, trailing: new.trailing)
        }
        .modifier(FullScreenFlow(on: rail == nil))
        .onAppear {
            flow.setLead(lead, shelf: shelf, hidden: hidden, count: albums.count)
            if flow.draw != state.draws {
                flow.draw = state.draws
                flow.unflip()
                flow.jump(to: flow.start)
                if let playing = railFront { flow.jump(to: playing) }
                if rail == nil { Self.holdForScreenshots(flow, albums: albums) }
            }
            unflipUnlessInFront()
            if SleeveFlowMeter.sweeps, rail == nil {
                if model.face != .songs { model.face = .songs }
                if ProcessInfo.processInfo.arguments.contains("--flow-paused"), model.player.isPlaying { model.player.pause() }
                SleeveFlowMeter.sweep(length: layout.vertical ? shown.height : shown.width, hands: sweepHands(layout))
            }
        }
        .onChange(of: vertical, initial: true) { _, vertical in flow.vertical = vertical }
        // A scratch over the preset in front plays it.
        .onChange(of: presetInFront?.id, initial: true) { _, id in
            if rail == nil, pick == nil { model.frontPreset = id }
        }
        .onDisappear {
            if rail == nil, pick == nil { model.frontPreset = nil }
        }
        .onChange(of: albums.count) { _, count in flow.setCount(count) }
        // The first recording made or the last one deleted, or the studio's list read late at launch.
        .onChange(of: lead) { _, lead in flow.setLead(lead, shelf: shelf, hidden: hidden, count: albums.count) }
        // An album put on the top shelf or taken off, which the album's reveal then brings into view.
        .onChange(of: shelf) { _, shelf in flow.setLead(lead, shelf: shelf, hidden: hidden, count: albums.count) }
        // An album hidden or shown again, which moves to the bottom shelf or back among the albums.
        .onChange(of: hidden) { _, hidden in flow.setLead(lead, shelf: shelf, hidden: hidden, count: albums.count) }
        .onChange(of: boxKey, initial: true) { _, key in
            guard let key, let box else { return boxPicture = nil }
            guard boxPicture?.key != key, let image = RecordingsBoxPicture.image(box, side: layout.side, scale: displayScale) else { return }
            boxPicture = (key, image)
        }
        .onChange(of: state.draws) { _, draws in
            flow.draw = draws
            flow.unflip()
            flow.setCount(albums.count)
            if let playing = railFront { bring(playing) } else { flow.riffleToStart(reduceMotion: reduceMotion) }
        }
        // Another album or playlist plays, or it moved in the order of the albums.
        .onChange(of: railFront) { _, index in
            if let index { bring(index) }
        }
        // The page turns to Now Playing, after a riffle that left another album in front.
        .onChange(of: model.face) { _, face in
            if face == .player, let playing = railFront { bring(playing) }
        }
        // Another album in front, or the turned one hidden or deleted: the new front shows its cover.
        .onChange(of: flow.front) { unflipUnlessInFront() }
        .onChange(of: flipped) { unflipUnlessInFront() }
        // The search bar's results take the place of the sleeves, so the cover turns back before they show.
        .onChange(of: state.searching) { _, searching in
            if searching { flow.unflip(animated: true) }
        }
        // An album that was just added comes to the front, a moment after the sleeves show in place of the results.
        .onChange(of: state.revealAlbumID, initial: true) { _, id in
            guard let id, rail == nil else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                guard state.revealAlbumID == id else { return }
                state.revealAlbumID = nil
                let albums = state.orderedAlbums()
                guard let index = albums.firstIndex(where: { $0.id == id }) else { return }
                flow.setCount(albums.count)
                if reduceMotion { flow.jump(to: index) } else { flow.goTo(index, omega: 7) }
            }
        }
    }

    /// The finger of `--flow-sweep`, which drags the flow as the gesture does.
    /// The bands at the screen's edges where the sleeves blur: behind the status bar and under the mini player and the
    /// buttons in a column, and at both sides in a row.
    private func edgeBands(_ layout: SleeveFlowLayout) -> SleeveFlowFocus.Kind {
        let band = SleeveFlowLayout.edgeBand
        return layout.vertical ? .bands(start: screenInsets.top + band, end: screenInsets.bottom + SongsMiniPlayer.room + band)
            : .bands(start: max(screenInsets.leading, 16) + 28, end: max(screenInsets.trailing, 16) + 28)
    }

    private func sweepHands(_ layout: SleeveFlowLayout) -> SleeveFlowMeter.Hands {
        let flow = flow
        var last: CGFloat = 0
        return SleeveFlowMeter.Hands(down: { y in
            last = y
            let time = CACurrentMediaTime()
            flow.touchDown(at: time, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
            flow.start(after: 0, at: time)
        }, move: { y in
            // A riffle follows the finger down to the later albums; a scroll moves the stacks with it.
            flow.drag(layout.riffles ? Double(y - last) : -Double(y - last), at: CACurrentMediaTime())
            last = y
        }, up: {
            flow.release(at: CACurrentMediaTime(), coast: !layout.riffles)
        })
    }

    /// Only the front cover shows its back.
    private func unflipUnlessInFront() {
        guard let id = flow.flippedID else { return }
        if !albums.indices.contains(flow.front) || albums[flow.front].id != id { flow.unflip() }
    }

    /// What a touch that starts at `point` can do: turn the front cover over while the flow stands on it, turn the
    /// turned cover back from its heading or from the empty part under a short list, scroll or play the list under that
    /// heading, or riffle from the stacks. A cover still on its way over can be caught anywhere, since its list doesn't
    /// take touches yet.
    private func zone(at point: CGPoint, layout: SleeveFlowLayout) -> SleeveFlowZone {
        let rect = layout.placed(flow).front
        // The rail's covers never turn over, so a touch anywhere riffles.
        guard rect.contains(point), rail == nil, pick == nil else { return .outside }
        if flow.flippedID != nil {
            let y = point.y - rect.minY
            // The list starts under the heading's line, 1 point tall, and its last song's row ends at `backSongsEnd`.
            let empty = y > flow.backHeading + 1 + flow.backSongsEnd
            return !flow.backReady || y < flow.backHeading || empty ? .backHeading : .back
        }
        // The Recordings box and the presets have no back, so a drag across them riffles.
        return flow.front >= 0 && abs(flow.pos - Double(flow.front)) < 0.3 ? .front : .outside
    }

    /// The safe area of the window that shows the app, or none before it has one.
    private static func windowInsets() -> EdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let i = scene?.keyWindow?.safeAreaInsets ?? scene?.windows.first?.safeAreaInsets else { return EdgeInsets() }
        return EdgeInsets(top: i.top, leading: i.left, bottom: i.bottom, trailing: i.right)
    }

    /// The artist, or for a folder of songs without tags (named after the folder, like its artist), its song count.
    static func subtitle(_ album: Album) -> String { SleeveFlowCaption.subtitle(album) }

    /// Every song of the album waits for a Mac that doesn't answer.
    private func waiting(_ album: Album) -> Bool {
        _ = state.version
        return !album.songs.contains(where: model.canPlay)
    }

    private func value(_ album: Album) -> String {
        let place = "\(spacedCount(flow.front + 1)) of \(spacedCount(albums.count))"
        return waiting(album) ? "\(album.title), \(Self.subtitle(album)), Not reachable, \(place)"
            : "\(album.title), \(Self.subtitle(album)), \(place)"
    }

    /// The sleeve under a point of the flow, the nearest to the eye where several overlap: an album's index, or a place
    /// under 0 for the Recordings box or a preset.
    private func sleeve(at point: CGPoint, layout: SleeveFlowLayout) -> Int? {
        let count = albums.count
        guard count > 0 else { return nil }
        // The rail's front sleeve stands where the last drag left it.
        let layout = layout.placed(flow)
        let side = layout.side
        let origin = layout.front.origin
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let geometry = layout.geometry
        let pos = flow.pos
        // Only the sleeves that the stage draws.
        let shown = layout.shownStacks(geometry)
        let lo = max(-flow.lead, Int((pos - shown.before).rounded(.up)))
        let hi = min(count - 1, Int((pos + shown.after).rounded(.down)))
        guard lo <= hi else { return nil }
        let front = flow.front
        var best: (index: Int, z: Double)?
        for i in lo ... hi {
            let placement = geometry.place(Double(i) - pos)
            // The front sleeve's record is part of it, as in the grid. The box has no record.
            let reach = i == front && i >= 0 && layout.showsRecord ? side * (1 + SongsSleeveLayout.pulledPeek) : side
            guard SleeveFlowGeometry.contains(local, placement.transform, width: reach, height: side) else { continue }
            if best == nil || placement.zIndex > best!.z { best = (i, placement.zIndex) }
        }
        return best?.index
    }

    private func tap(at point: CGPoint, layout: SleeveFlowLayout) {
        // The back's list plays its own songs.
        if flow.flippedID != nil, layout.placed(flow).front.contains(point) { return }
        // With the search bar open, a tap on the sleeves only closes it.
        if state.searching, rail == nil {
            flow.settle()
            return state.closeSearch()
        }
        guard !flow.caught, let index = sleeve(at: point, layout: layout) else { return flow.settle() }
        if index != flow.front { return flow.goTo(index) }
        flow.settle()
        guard abs(flow.pos - Double(index)) < 0.12 else { return }
        if let pick { return pick(albums[index]) }
        if index >= 0 { return state.playAlbum(albums[index], row: Self.rowID) }
        if let preset = preset(at: index, presets: presets) { state.playPreset(preset) } else { openRecordings() }
    }

    /// The recording screen turned over to its list of recordings. The box never starts a recording.
    private func openRecordings() {
        Haptics.tap()
        model.openRecordingScreen(onList: true)
    }

    private func longPress(at point: CGPoint, layout: SleeveFlowLayout) {
        if flow.flippedID != nil, layout.placed(flow).front.contains(point) { return }
        flow.settle()
        guard pick == nil else { return }
        guard !state.searching || rail != nil, let index = sleeve(at: point, layout: layout), index == flow.front else { return }
        // A preset opens its screen, and the Recordings box has no songs to open.
        guard index >= 0 else {
            if let preset = preset(at: index, presets: presets) { state.editPreset(preset) }
            return
        }
        // The rail opens the album's songs on the songs face.
        if rail != nil {
            state.closeSearch()
            if state.expandedAlbumID != albums[index].id { state.toggleAlbum(albums[index].id, row: Self.rowID) }
            turnPage(.down)
            return
        }
        state.toggleAlbum(albums[index].id, row: Self.rowID)
    }
}

/// The flow as one VoiceOver element: swipes up and down step through the albums, and its actions are the ones that
/// a tap, a long press and the grid's sleeves give. A swipe back from the first album reaches the Recordings box, whose
/// action opens Recordings.
private struct SleeveFlowVoiceOver: ViewModifier {
    let front: Album?
    let value: String
    let flow: SleeveFlowModel
    let state: SongsState
    let rowID: String
    /// The Recordings box is in front.
    let box: Bool
    var preset: SongPreset?
    let openRecordings: () -> Void
    var pick: ((Album) -> Void)?

    func body(content: Content) -> some View {
        let songs: LocalizedStringKey = front?.id == state.expandedAlbumID ? "Close songs" : "Songs"
        let turn: LocalizedStringKey = flow.flippedID == nil ? "Tracks" : "Cover"
        // One chain of modifiers for the albums and the box, with the actions picked inside it. Two chains would make
        // SwiftUI build the whole flow again whenever the box comes to the front, and its covers load again.
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pick == nil ? "Albums" : "Covers")
            .accessibilityValue(value)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: flow.jump(to: flow.front + 1)
                case .decrement: flow.jump(to: flow.front - 1)
                @unknown default: break
                }
            }
            .accessibilityAction { if let preset { state.playPreset(preset) } else if box { openRecordings() } else { play() } }
            .accessibilityActions {
                if pick != nil {
                    Button("Use cover") { play() }
                } else if let preset {
                    Button("Play") { state.playPreset(preset) }
                    Button("Edit preset") { state.editPreset(preset) }
                    Button("Delete preset") { state.deletePreset(preset.id) }
                } else if box {
                    Button("Recordings") { openRecordings() }
                } else {
                    Button("Play") { play() }
                    Button("Shuffle") { if let front { state.shuffleAlbum(front) } }
                    Button(songs) { if let front { state.toggleAlbum(front.id, row: rowID) } }
                    // The swipe across the front cover, which turns it over to its songs, and back to the cover. Its
                    // songs come after the flow while they show.
                    Button(turn) {
                        if flow.flippedID == nil { flow.showBack(true, id: front?.id) } else { flow.showBack(false, id: nil) }
                    }
                    Button("Queue") { if let front { state.queueAlbum(front) } }
                    // The same as the grid's sleeves. The album's sheet has them in its More menu too.
                    Button(front.map(state.library.isHidden) == true ? "Unhide album" : "Hide album") {
                        if let front { state.toggleHidden(front) }
                    }
                    Button("Delete album") { deleteAlbum() }
                }
            }
    }

    private func play() {
        guard let front else { return }
        if let pick { pick(front) } else { state.playAlbum(front, row: rowID) }
    }

    private func deleteAlbum() {
        guard let front else { return }
        state.askDelete(front.songs, name: front.title, from: .album(front.id))
    }
}

// MARK: Gesture

/// UIKit's pan over the whole flow, which riffles for a drag along it and turns the front cover over for a drag across
/// it. It waits for the swipes from the edges of the screen, which turn the page to the record, and stays off while the
/// glass controls or the search bar are open.
///
/// Where the finger touches down decides the rest: a drag along the flow riffles unless it starts on the back of a
/// turned cover, whose list scrolls instead. A drag across starts a turn on the front cover, or on the heading of the
/// back, and does nothing elsewhere, so the songs on the back keep their swipe buttons.
private struct SleeveFlowGesture: UIGestureRecognizerRepresentable {
    let layout: SleeveFlowLayout
    let flow: SleeveFlowModel
    let reduceMotion: Bool
    let enabled: () -> Bool
    /// What a touch that starts at a point of the flow can do.
    let zone: (CGPoint) -> SleeveFlowZone
    /// The album in front, which a turn starts on.
    let frontID: () -> String?
    /// A point of the flow, in its own coordinates.
    let tap: (CGPoint) -> Void
    let longPress: (CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(converter: converter) }

    func makeUIGestureRecognizer(context: Context) -> SleeveFlowRecognizer {
        let recognizer = SleeveFlowRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.maximumNumberOfTouches = 1
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: SleeveFlowRecognizer, context: Context) {
        let coordinator = context.coordinator
        coordinator.vertical = layout.vertical
        coordinator.enabled = enabled
        coordinator.reduceMotion = reduceMotion
        coordinator.zone = zone
        recognizer.onDown = { [flow, layout, zone] time, point in
            // A touch on the back of a turned cover belongs to its list, and the flow stays as it is.
            switch zone(coordinator.converter.convert(globalPoint: point)) {
            case .back, .backHeading: return
            case .front, .outside: flow.touchDown(at: time, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
            }
        }
        recognizer.onTap = { [tap] point in tap(coordinator.converter.convert(globalPoint: point)) }
        recognizer.onLongPress = { [longPress] point in longPress(coordinator.converter.convert(globalPoint: point)) }
        recognizer.onFinish = { [flow] in flow.settle() }
    }

    func handleUIGestureRecognizerAction(_ recognizer: SleeveFlowRecognizer, context: Context) {
        let coordinator = context.coordinator
        let vertical = coordinator.vertical
        let translation = recognizer.translation(in: recognizer.view)
        if coordinator.turning { return turn(recognizer, coordinator, translation: translation) }
        let along = vertical ? translation.y : translation.x
        switch recognizer.state {
        case .began:
            // The pan starts once the finger has moved a little, which isn't applied, so the flow doesn't jump.
            coordinator.along = along
            let moved = recognizer.moved
            flow.start(after: Double(vertical ? moved.y : moved.x), at: recognizer.touchTime)
        case .changed:
            let delta = along - coordinator.along
            coordinator.along = along
            // A finger that moves up or left brings the next albums to the front. A riffle thumbs the other way, down
            // through the albums as through records in a crate, whose later albums stand below.
            flow.drag(layout.riffles ? Double(delta) : -Double(delta), at: recognizer.touchTime)
            noteSide(recognizer, coordinator)
        case .ended:
            // In a riffle the sleeve in front stays there when the finger lifts, as a record does when the hand stops in
            // a crate, rather than the flow coasting on past it.
            flow.release(at: recognizer.touchTime, coast: !layout.riffles)
            noteSide(recognizer, coordinator)
        case .cancelled, .failed:
            flow.settle()
        default:
            break
        }
    }

    /// A drag across the cover turns it: across the column's cover from left to right, or up the row's cover, as the
    /// riffle there takes the drags from side to side. The share of the cover's side that the finger moved sets the turn.
    private func turn(_ recognizer: SleeveFlowRecognizer, _ coordinator: Coordinator, translation: CGPoint) {
        let across = coordinator.vertical ? translation.x : -translation.y
        switch recognizer.state {
        case .began:
            // As with the riffle, the first few points aren't applied, so the cover doesn't jump.
            coordinator.across = across
            guard let id = flow.flippedID ?? frontID() else { return }
            flow.settle()
            flow.beginFlip(id: id, at: recognizer.touchTime)
        case .changed:
            flow.dragFlip(Double((across - coordinator.across) / max(layout.side, 1)), at: recognizer.touchTime)
        case .ended:
            flow.releaseFlip(at: recognizer.touchTime)
        case .cancelled, .failed:
            flow.releaseFlip()
        default:
            break
        }
    }

    /// The title goes to the part of the sleeve away from where the finger has mostly been during this drag.
    private func noteSide(_ recognizer: SleeveFlowRecognizer, _ coordinator: Coordinator) {
        guard coordinator.vertical, let x = recognizer.averageX else { return }
        if layout.rail || layout.column {
            // Taken across the rail or the column, since it stands at one side of the screen, where every finger would
            // be on the same half of it. The title keeps clear of the finger.
            let local = coordinator.converter.convert(globalPoint: CGPoint(x: x, y: 0)).x
            return flow.noteDrag(averageX: Double(local), width: Double(layout.size.width), reduceMotion: coordinator.reduceMotion)
        }
        guard let width = recognizer.view?.window?.bounds.width else { return }
        flow.noteDrag(averageX: Double(x), width: Double(width), reduceMotion: coordinator.reduceMotion)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let converter: CoordinateSpaceConverter
        var vertical = true
        var reduceMotion = false
        var enabled: () -> Bool = { true }
        var zone: (CGPoint) -> SleeveFlowZone = { _ in .outside }
        var along: CGFloat = 0
        var across: CGFloat = 0
        /// This drag turns the cover rather than riffling.
        var turning = false

        init(converter: CoordinateSpaceConverter) {
            self.converter = converter
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? SleeveFlowRecognizer else { return true }
            turning = false
            guard enabled() else { return false }
            let t = pan.moved
            let along = vertical ? abs(t.y) > abs(t.x) : abs(t.x) > abs(t.y)
            switch zone(converter.convert(globalPoint: pan.startPoint)) {
            case .back:
                return false
            case .backHeading:
                turning = !along
                return turning
            case .front:
                turning = !along
                return true
            case .outside:
                return along
            }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other is UIScreenEdgePanGestureRecognizer
        }
    }
}

/// A pan that also says when a finger touches down, taps, long presses and lets go, with the time of each touch, so
/// the flow can stop under the finger and measure its speed, and where the touches of a drag lie on average.
final class SleeveFlowRecognizer: UIPanGestureRecognizer {
    /// The time of the touch and where it touched down in the window.
    var onDown: ((TimeInterval, CGPoint) -> Void)?
    /// A point in the window.
    var onTap: ((CGPoint) -> Void)?
    var onLongPress: ((CGPoint) -> Void)?
    /// After every touch, whatever it turned out to be.
    var onFinish: (() -> Void)?
    /// The time of the last touch event, in the same clock as `CACurrentMediaTime()`.
    private(set) var touchTime: TimeInterval = 0

    static let longPressDuration: TimeInterval = 0.45
    static let slop: CGFloat = 10

    /// How far the finger is from where it touched down, in the window. UIKit leaves the first few points out of a
    /// pan's translation, so the translation can still be zero when the pan asks whether to begin.
    private(set) var moved: CGPoint = .zero
    /// The average horizontal place of the touch events since the finger touched down, in the window.
    var averageX: CGFloat? { touches > 0 ? sumX / CGFloat(touches) : nil }

    /// Where the finger touched down, in the window.
    var startPoint: CGPoint { start }

    private var start: CGPoint = .zero
    private var travelled: CGFloat = 0
    private var pressed = false
    private var pressTimer: Timer?
    private var sumX: CGFloat = 0
    private var touches = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let touch = touches.first, (event.allTouches?.count ?? 1) == 1 else { return }
        start = touch.location(in: nil)
        moved = .zero
        travelled = 0
        pressed = false
        sumX = start.x
        self.touches = 1
        touchTime = touch.timestamp
        onDown?(touch.timestamp, start)
        pressTimer?.invalidate()
        pressTimer = Timer.scheduledTimer(withTimeInterval: Self.longPressDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.pressedLong() }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first {
            touchTime = touch.timestamp
            let p = touch.location(in: nil)
            moved = CGPoint(x: p.x - start.x, y: p.y - start.y)
            travelled = max(travelled, hypot(moved.x, moved.y))
            sumX += p.x
            self.touches += 1
            if travelled > Self.slop { cancelPress() }
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        cancelPress()
        if let touch = touches.first {
            touchTime = touch.timestamp
            if state == .possible, !pressed, travelled <= Self.slop { onTap?(touch.location(in: nil)) }
        }
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        cancelPress()
        super.touchesCancelled(touches, with: event)
    }

    override func reset() {
        super.reset()
        cancelPress()
        onFinish?()
    }

    private func pressedLong() {
        pressTimer = nil
        guard state == .possible, travelled <= Self.slop, numberOfTouches > 0 else { return }
        pressed = true
        onLongPress?(location(in: nil))
        // The finger stays down after a long press, and moving it then does nothing until it lifts.
        state = .failed
    }

    private func cancelPress() {
        pressTimer?.invalidate()
        pressTimer = nil
    }
}
