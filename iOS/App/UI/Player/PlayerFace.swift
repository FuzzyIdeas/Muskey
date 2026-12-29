import SwiftUI

/// The player face: the top row, the disc with the record or the lyrics inside the circle of fifths, the song title,
/// and the dock floating over the bottom, as the web remote's song view lays them out. An iPad's window lays it out
/// beside a rail upright, and sideways with the disc in the middle between two cards (`PadCentreFace`), or with the
/// lyrics beside the record in a window too narrow for the cards (PadLayout).
struct PlayerFace: View {
    @Environment(AppModel.self) private var model
    @State private var ui = PlayerUI()
    /// Room that the closed dock takes at the bottom, which the record stays above.
    @State private var dockRoom: CGFloat = 230
    /// `dockRoom` with the record showing. The dock gets lower for tall lyrics, and the disc keeps this room under them.
    @State private var recordDockRoom: CGFloat = 0
    /// `dockRoom` was read from the dock.
    @State private var dockRead = false
    /// Sideways, the room that the card of Tempo and Instruments takes under the lyrics, which their band stays above.
    @State private var toolsRoom: CGFloat = 280
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical

    var body: some View {
        GeometryReader { space in
            let below = model.settings.songTitle == .below
            let rail = PadRailState.shared.placement(in: space.size.width)
            let found = PadPlayer(size: space.size, mode: PadMode(size: space.size, horizontal: horizontal, vertical: vertical),
                                  rail: rail, below: below)
            // Sideways with room for the cards, the iPhone's views in the middle lay out as on an iPhone, without PadPlayer.
            let centre = found.map { !$0.upright } == true && PadCentreFace.fits(space.size)
            let pad = centre ? nil : found
            let side = pad.flatMap { $0.upright ? nil : sideLayout(space.size, below: below) }
            let width = pad?.width ?? space.size.width
            ZStack(alignment: rail.trailing ? .topLeading : .topTrailing) {
                Group {
                    if centre {
                        PadCentreFace(ui: ui, size: space.size, safeBottom: space.safeAreaInsets.bottom)
                    } else {
                        face(pad: pad, side: side, size: CGSize(width: width, height: space.size.height), safeBottom: space.safeAreaInsets.bottom)
                    }
                }
                    .frame(width: width)
                    .accessibilityHidden(ui.notes != nil && !centre && NotesScreen.fills(pad: pad, size: space.size))
                // An iPhone held sideways shows the notes over the whole screen, with a close and a play button of their own.
                if let notes = ui.notes, !centre, NotesScreen.fills(pad: pad, size: space.size) {
                    NotesScreen(ui: ui, sheet: notes, full: true)
                        .transition(.opacity)
                        .zIndex(3)
                }
                if let placement = pad?.rail {
                    // Above the record, which a finger can slide or a skip can throw past the rail.
                    PadRail(ui: ui, placement: placement, faceWidth: space.size.width)
                        .padding(placement.trailing ? .trailing : .leading, PadRailState.inset)
                        .frame(maxWidth: .infinity, alignment: placement.trailing ? .trailing : .leading)
                        .transition(.move(edge: placement.trailing ? .trailing : .leading).combined(with: .opacity))
                        .zIndex(2)
                }
            }
            .frame(width: space.size.width, height: space.size.height)
            .environment(\.padPlayer, pad)
            .environment(\.lyricsFont, centre ? 24 : lyricsFont(pad: pad, side: side))
            .padSync(pad, ui: ui)
            // A title or a record that a finger slides is gone once its middle reaches the edge of Now Playing, or the
            // edge of the record's column sideways.
            .onChange(of: centre ? PadCentreFace.column(width: width) / 2 : side.map { $0.column / 2 } ?? width / 2, initial: true) { _, reach in
                ui.reach = reach
            }
        }
        .background(Theme.background.ignoresSafeArea())
        // The title reaches 16 points from each side, and it ignores a slide that starts in the band, so a swipe from
        // the edge turns the page and never also skips a song.
        .edgePageTurns(enabled: true, band: EdgeSwipe.band)
        .task(id: model.player.song?.id) { await songChanged() }
        .onChange(of: model.player.isPlaying, initial: true) { syncSpin() }
        .onChange(of: model.player.speed) { syncSpin() }
        .onChange(of: model.discFace) {
            // The record coming back ends the full screen lyrics, so the lyrics face opens on the disc next time.
            if model.discFace == .record, ui.lyricsFull { ui.lyricsFull = false }
        }
        .onChange(of: model.randomPick?.id) {
            guard let pick = model.randomPick, pick.flies else { return }
            ui.fly(forward: true, of: model) { await model.play(pick) }
        }
        .onChange(of: model.dockOpen, initial: true) {
            withAnimation(.timingCurve(0.3, 0.7, 0.2, 1, duration: 0.34)) { ui.dock = model.dockOpen ? 1 : 0 }
            if model.dockOpen { sawTranscribe() }
        }
        .onChange(of: model.player.song?.id) { old, _ in
            // An iPad pins the dock open, so a new song in the open dock counts as another sighting. The first song
            // after launch doesn't, since the dock that opened with it already counted.
            if old != nil, model.dockOpen, ui.notes == nil { sawTranscribe() }
        }
        .task { await PlayerTestHooks.apply(model: model, ui: ui) }
        // The screen turns sideways while the notes show, so they can fill it.
        .onChange(of: ui.notes != nil, initial: true) { _, shown in NotesOrientation.shown(shown) }
        .onDisappear { NotesOrientation.shown(false) }
    }

    /// The wide Transcribe button shows the first three times it is seen, and a pill beside Instruments does after that.
    private func sawTranscribe() {
        let seen = model.settings.transcribeSeen
        ui.transcribePill = seen >= 3
        if seen < 3 { model.settings.transcribeSeen = seen + 1 }
    }

    /// The sideways stage, in the room over the dock's cards.
    private func sideLayout(_ size: CGSize, below: Bool) -> PadSideLayout {
        let width = size.width - 2 * PadPlayer.margin, under = PadPlayer.under(below: below)
        return PadSideLayout(width: width, height: size.height - PadPlayer.topRow - dockRoom - 12, under: under,
                             bandBottom: size.height - PadPlayer.topRow - toolsRoom - 8,
                             toolsRow: PadSideLayout.toolsRow(width: width, height: size.height, under: under))
    }

    /// Lyrics as large as the room of a wide window suits, the same size beside the record or on it as over the full
    /// screen.
    private func lyricsFont(pad: PadPlayer?, side: PadSideLayout?) -> CGFloat? {
        guard let pad else { return nil }
        return side?.font ?? min(28, max(21, ((pad.width - 2 * PadPlayer.uprightMargin) * 0.042).rounded()))
    }

    /// Now Playing in `size`: the top row, the stage or the notes, and the dock, or the dock's two cards sideways.
    private func face(pad: PadPlayer?, side: PadSideLayout?, size: CGSize, safeBottom: CGFloat) -> some View {
        let pinned = pad?.pinsDock == true
        return ZStack(alignment: .top) {
            VStack(spacing: 0) {
                TopRow(ui: ui, notesOpen: ui.notes != nil)
                    .zIndex(1)
                Group {
                    // Sideways, the notes take the place of the lyrics beside the record (`PadSideStage`).
                    if let notes = ui.notes, side == nil, !NotesScreen.fills(pad: pad, size: size) {
                        NotesScreen(ui: ui, sheet: notes)
                            .padding(.top, 8)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    } else {
                        // The disc and the full screen lyrics share the room, and a zoom on the line in the middle
                        // of the lyrics takes one to the other.
                        LyricsZoom(ui: ui, progress: ui.zoomHold ?? (ui.lyricsFull && model.discFace == .lyrics ? 1 : 0),
                                   pinch: ui.pinch,
                                   disc: stage(pad, side: side, width: size.width),
                                   full: FullLyrics(ui: ui))
                            .transition(.opacity)
                    }
                }
                .padding(.bottom, dockRoom + 12)
            }
            .padding(.horizontal, pad?.margin ?? 16)

            if side == nil {
                Color.black
                    .opacity(pinned ? 0 : 0.22 * ui.dock)
                    .ignoresSafeArea()
                    .allowsHitTesting(!pinned && ui.dock > 0.5)
                    .onTapGesture { model.dockOpen = false }
                    .accessibilityHidden(true)
            }

            // Read before the frame that stretches it to the bottom, so the top is the top of the dock itself.
            if let side {
                PadSidePanel(ui: ui, layout: side, safeBottom: safeBottom)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("face")).minY } action: {
                        dockRoom = max(0, size.height - $0)
                        toolsRoom = dockRoom
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                Dock(ui: ui, safeBottom: safeBottom, available: size.height)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named("face")).minY
                    } action: { top in
                        // The open dock that a wide window keeps open is part of the layout, and the stage sits above it.
                        guard ui.dock < 0.01 || pinned else { return }
                        let room = max(0, size.height - top)
                        // The lyrics grow into the room that the lower dock leaves them. The first room is set without a
                        // glide.
                        withAnimation(dockRead && pad == nil ? .spring(duration: 0.45, bounce: 0) : nil) {
                            dockRoom = room
                            if model.discFace != .lyrics { recordDockRoom = room }
                        }
                        dockRead = true
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .coordinateSpace(name: "face")
        .environment(\.tallLyrics, pad == nil)
    }

    /// The disc with the title under it, or sideways the disc with the lyrics beside it.
    @ViewBuilder private func stage(_ pad: PadPlayer?, side: PadSideLayout?, width: CGFloat) -> some View {
        if let side {
            PadSideStage(ui: ui, layout: side)
        } else {
            Stage(ui: ui, fullWidth: width, pad: pad, lyricsGain: pad == nil ? max(0, recordDockRoom - dockRoom) : 0)
        }
    }

    private func syncSpin() {
        ui.spin.set(playing: model.player.isPlaying, rate: model.player.speed)
    }

    /// A new song: the ring goes back to the song's mode, and the cover and its glow load.
    private func songChanged() async {
        ui.songChanged()
        guard let song = model.player.song else {
            ui.cover = nil
            ui.glow = nil
            return
        }
        let image = await model.artwork.image(for: song) ?? PlayerTestHooks.mockCover(for: song)
        guard model.player.song?.id == song.id else { return }
        let colors = image?.glowColors()
        // After a skip, the record comes in with its new cover at once, rather than fading from the old one.
        withAnimation(ui.flight == nil ? .easeInOut(duration: 0.6) : nil) { ui.cover = image }
        withAnimation(.easeInOut(duration: 0.6)) { ui.glow = colors }
    }
}

/// The disc with the title and the key under it, as one group a little above the middle of the room over the dock.
struct Stage: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let fullWidth: CGFloat
    /// Upright beside the rail on an iPad, where the disc is as wide as Now Playing.
    let pad: PadPlayer?
    /// The largest disc, in the column between the cards of a window held sideways (`PadCentreFace`).
    var size: CGFloat?
    /// The free backdrop on each side of this column, or nil for the margins of Now Playing.
    var beside: BackdropRoom?
    /// The height that a lower dock adds under tall lyrics. The disc stays out of it: with a size of its own for the lyrics
    /// it jumped sideways as the record started down.
    var lyricsGain: CGFloat = 0
    @Environment(\.tallLyrics) private var tallLyrics
    /// The height of the title and the key row under the disc, which they leave there while tall lyrics hide them.
    @State private var underHeight: CGFloat?

    var body: some View {
        GeometryReader { space in
            let below = model.settings.songTitle == .below
            // Beside the rail, the lyrics show in the rail, and the disc keeps the record.
            let lyrics = PadPlayer.lyricsOnDisc(model.discFace, pad: pad)
            let disc = discSize(in: space.size, below: below)
            // The lyrics take all the height over their row of controls, and come closer to the sides than the disc.
            let tall = tallLyrics ? CGSize(width: fullWidth - 8, height: max(disc, space.size.height - LyricsControls.room - 6)) : nil
            let singing = lyrics && tall != nil
            ZStack(alignment: .top) {
                // The disc keeps its place under tall lyrics, so the record and the ring only go down and come back up.
                // Its room is read inside the padding, which grows and shrinks with the dock, so it is the same in every
                // frame.
                GeometryReader { box in
                    let disc = discSize(in: box.size, below: below)
                    RaisedCenter {
                        VStack(spacing: 10) {
                            Disc(ui: ui, size: disc)
                            // Under tall lyrics only the height of the title and the key row stays.
                            ZStack(alignment: .top) {
                                if singing { Color.clear.frame(height: underHeight ?? PadPlayer.under(below: below) - 10) }
                                if !singing {
                                    VStack(spacing: 10) {
                                        // The title and the key row streak too while the lyrics zoom to the full screen.
                                        if below {
                                            SongTitle(ui: ui, place: .below)
                                                .lyricsZoomBlur()
                                                .padding(.top, 8)
                                        }
                                        // The same row on both faces, so Key down, the key and Key up stay in place when
                                        // the face turns. Under the record it spreads no wider than an iPhone's, since only
                                        // its middle three buttons show there.
                                        KeyStepRow(ui: ui, singing: lyrics)
                                            .frame(width: min(fullWidth - 32, max(disc, 336), lyrics ? .infinity : 340))
                                            .lyricsZoomBlur()
                                    }
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { underHeight = $0 }
                                    .transition(.opacity)
                                }
                            }
                        }
                        .animation(.spring(duration: 0.26, bounce: 0), value: model.discFace)
                    }
                }
                .padding(.bottom, lyricsGain)
                if let tall {
                    VStack(spacing: 6) {
                        LyricsPlane(ui: ui, size: disc, room: tall)
                            .lyricsPinch(ui: ui, enabled: singing)
                        if singing {
                            LyricsControls(ui: ui)
                                .frame(width: fullWidth - 24)
                                .lyricsZoomBlur()
                                .transition(.opacity)
                        }
                    }
                    .animation(.spring(duration: 0.26, bounce: 0), value: model.discFace)
                }
            }
            // The lyrics are wider than this room, which would push the disc aside in a stack that grew with them.
            .frame(width: space.size.width, height: space.size.height, alignment: .top)
        }
        // Clear of the bands along the sides, where a swipe turns the page.
        .padding(.horizontal, -8)
        .scratchBackdrop(enabled: scratches, room: room, volume: scrolls ? nil : room)
        .padding(.horizontal, 8)
    }

    /// The backdrop goes on to the edges of the screen, or to the rail or an open card.
    private var room: BackdropRoom {
        let margin = pad?.margin ?? 16
        return BackdropRoom(left: (beside?.left ?? margin) + 8, right: (beside?.right ?? margin) + 8)
    }

    /// Tall lyrics scroll beside the disc, where a slide would change the volume.
    private var scrolls: Bool { tallLyrics && PadPlayer.lyricsOnDisc(model.discFace, pad: pad) }

    /// The web remote's `min(86cqw, 100cqh - 160px, 340px)`, where the box is the screen less 12 points.
    private func discSize(in space: CGSize, below: Bool) -> CGFloat {
        let room = space.height - PadPlayer.under(below: below)
        if let size { return max(200, min(size, room)).rounded() }
        if pad != nil { return max(200, min(space.width, room)).rounded() }
        return max(160, min(0.86 * (fullWidth - 12), room, 340))
    }

    /// The backdrop shows, with no open dock or full screen lyrics over it.
    private var scratches: Bool {
        !(ui.lyricsFull && model.discFace == .lyrics) && (ui.dock < 0.5 || pad?.pinsDock == true || size != nil)
    }
}

/// Lock Key, Lock Tempo and Lock Instruments: the capsule of `LockLabel` as a button.
struct LockToggle: View {
    let title: String
    let isOn: Bool
    var waiting = false
    var small = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LockLabel(title: title, isOn: isOn, waiting: waiting, small: small)
                // A taller place to tap than the capsule shows, as the other pills have.
                .padding(.vertical, small ? 12 : 10)
                .contentShape(Rectangle())
                .padding(.vertical, small ? -12 : -10)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

/// The small round button that resets a value, shown beside it once it changed.
struct ResetButton: View {
    let label: String
    var size: CGFloat = 28
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ResetGlyph(size: size)
                .padding(8)
                .contentShape(Rectangle())
                .padding(-8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
