import SwiftUI

/// The dock: the floating glass transport at the bottom, which its handle opens into the sheet of tempo, instruments
/// and Transcribe. A tap on the handle opens or closes it, and a drag follows the finger from the handle, the strip
/// across its top, or the room around the clocks and the buttons. The waveform and the buttons keep their own gestures.
struct Dock: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let safeBottom: CGFloat
    /// Height of the face between the top of the safe area and its bottom, for the room that the open sheet gets.
    let available: CGFloat
    @State private var naturalMore: CGFloat = 340
    @State private var transportHeight: CGFloat = 160
    @State private var drag: HandleDrag?
    /// A wide window with room for the open sheet keeps it open, without the handle (PadPlayer).
    @Environment(\.padPlayer) private var padPlayer
    @Environment(\.tallLyrics) private var tallLyrics

    private struct HandleDrag {
        var startOpen: CGFloat
        var lastY: CGFloat
        var lastTime: Date
        var velocity: CGFloat = 0
        var moved = false
    }

    /// The sheet's height: all of it, or the room between the top row and the transport, where it then scrolls.
    private var moreRoom: CGFloat {
        max(160, min(naturalMore, available - transportHeight - 124))
    }

    var body: some View {
        let open = ui.dock
        // Beside the rail, the open dock keeps floating with its corners round, as the rail does.
        let floating: CGFloat = padPlayer?.rail != nil ? 1 : 1 - open
        let pad = 12 + 16 * open
        let corner = 34 * floating
        let shape = UnevenRoundedRectangle(topLeadingRadius: 34, bottomLeadingRadius: corner, bottomTrailingRadius: corner,
                                           topTrailingRadius: 34, style: .continuous)
        VStack(spacing: 4) {
            ScrollView(.vertical) {
                DockSheet(ui: ui)
                    .padding(.horizontal, pad)
                    .padding(.top, 4)
                    .padding(.bottom, 22)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { naturalMore = $0 }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: open * moreRoom)
            .opacity(Double(open))
            .padding(.horizontal, -pad)
            .allowsHitTesting(open > 0.5)
            .accessibilityHidden(open < 0.5)

            Transport(ui: ui, drag: backgroundDrag)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { transportHeight = $0 }
        }
        .padding(.top, 24)
        .padding(.horizontal, pad)
        .padding(.bottom, 12 + (18 + safeBottom * (1 - floating)) * open)
        .background(Theme.background.opacity(0.6 * open), in: shape)
        .faceGlass(.regular, in: shape)
        .overlay(alignment: .top) {
            if padPlayer?.pinsDock != true { handle }
        }
        .padding(.horizontal, 10 * floating)
        .padding(.bottom, (14 + safeBottom * 0.6) * floating)
        // The glass changes its height with the waveform in it, not ahead of it.
        .animation(.spring(duration: 0.45, bounce: 0), value: tallLyrics && model.discFace == .lyrics)
    }

    private var handle: some View {
        Capsule()
            .fill(Theme.ink.opacity(0.3))
            .frame(width: 40, height: 5)
            .frame(height: 26)
            // The whole strip across the top of the dock, above the waveform, takes the drag, not only the handle. In the
            // open dock it stops above the tempo's row, or a tap on Reset tempo would close the dock.
            .frame(maxWidth: .infinity)
            .padding(.bottom, 10 * (1 - ui.dock))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged(dragChanged)
                    .onEnded { dragEnded($0) }
            )
            .accessibilityElement()
            .accessibilityLabel("Tempo, instruments and notes")
            .accessibilityValue(model.dockOpen ? "Open" : "Closed")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("dockHandle")
            .accessibilityAction { setOpen(!model.dockOpen) }
    }

    private func dragChanged(_ value: DragGesture.Value) {
        if padPlayer?.pinsDock == true { return }
        if drag == nil { drag = HandleDrag(startOpen: ui.dock, lastY: value.location.y, lastTime: value.time) }
        guard var current = drag else { return }
        let travel = -value.translation.height
        if !current.moved, abs(travel) < 4 { return }
        current.moved = true
        let elapsed = value.time.timeIntervalSince(current.lastTime)
        if elapsed > 0 { current.velocity = (current.lastY - value.location.y) / elapsed }
        current.lastY = value.location.y
        current.lastTime = value.time
        drag = current
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { ui.dock = max(0, min(1, current.startOpen + travel / moreRoom)) }
    }

    /// A drag that starts on the dock's background, away from the handle: a few points of travel before it takes
    /// over, and no tap, so the buttons and clocks around it keep their taps.
    private var backgroundDrag: DockDrag {
        DockDrag(changed: dragChanged, ended: { dragEnded($0, tap: false) })
    }

    private func dragEnded(_ value: DragGesture.Value, tap: Bool = true) {
        guard let current = drag else { return }
        drag = nil
        if !current.moved {
            if tap { setOpen(!model.dockOpen) }
            return
        }
        let open = abs(current.velocity) > 400 ? current.velocity > 0 : ui.dock > 0.5
        setOpen(open)
    }

    private func setOpen(_ open: Bool) {
        Haptics.tap()
        model.dockOpen = open
        withAnimation(.timingCurve(0.3, 0.7, 0.2, 1, duration: 0.34)) { ui.dock = open ? 1 : 0 }
    }
}

/// What a drag on the dock's background does, handed to the transport so the room around its controls takes it.
struct DockDrag {
    let changed: (DragGesture.Value) -> Void
    let ended: (DragGesture.Value) -> Void

    /// For a transport without a sheet to open.
    static var none: DockDrag { DockDrag(changed: { _ in }, ended: { _ in }) }
}

/// The open part of the dock: Tempo, Instruments and Transcribe. A wide window puts Tempo and Instruments side by side
/// where the dock is wide enough for both.
struct DockSheet: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    @Environment(\.padPlayer) private var pad
    @Environment(\.padToolsRow) private var toolsRow
    @Environment(\.tallLyrics) private var tallLyrics

    var body: some View {
        VStack(spacing: 14) {
            if tallLyrics, model.discFace == .lyrics { LyricsDockRow(ui: ui) }
            if let toolsRow {
                if toolsRow { row } else { stack }
            } else if pad != nil {
                ViewThatFits(in: .horizontal) {
                    row.frame(minWidth: PadDockRow.narrowest)
                    stack
                }
            } else {
                TempoSection()
                InstrumentsSection(ui: ui)
            }
            if ui.transcribeWide(volumes: model.player.volumes, shown: model.player.shownStems) {
                TranscribeButton(ui: ui)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }
        .animation(.snappy(duration: 0.28), value: ui.transcribeWide(volumes: model.player.volumes, shown: model.player.shownStems))
    }

    private var row: some View {
        PadDockRow {
            TempoSection()
            InstrumentsSection(ui: ui)
        }
    }

    private var stack: some View {
        VStack(spacing: 14) {
            TempoSection()
            InstrumentsSection(ui: ui)
        }
    }
}

/// The waveform, the clocks and the five buttons.
struct Transport: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let drag: DockDrag
    @State private var dismissedFailure = false
    @Environment(\.padPlayer) private var pad
    @Environment(\.tallLyrics) private var tallLyrics
    /// How far the two skip buttons have turned, in degrees: a half turn for each flip between the pairs.
    @State private var skipTurn: Double?

    var body: some View {
        let player = model.player
        let wave = ui.wave
        VStack(spacing: 4) {
            // Over tall and full screen lyrics the waveform is a thin strip, which leaves the lyrics more of the height,
            // and the clocks of tall lyrics stand at its ends.
            let slim = tallLyrics && thin
            HStack(spacing: 8) {
                if slim { ClockText(wave: wave, left: false) }
                WaveformView(wave: wave, compact: thin)
                if slim { ClockText(wave: wave, left: true) }
            }
            .padding(.top, slim ? 8 : 18)
            controls(clocks: !slim)
        }
        .animation(.spring(duration: 0.45, bounce: 0), value: thin)
        .task(id: player.song?.id) { await wave.load(player: player) }
        .task(id: laneKey) { await wave.loadLanes(player: player) }
        .onChange(of: "\(singing) \(model.settings.skipButtons.rawValue)") {
            // A choice made in Settings turns the buttons too, unless a swipe already did, and so does the lyrics face
            // with its 30 second buttons coming or going.
            let pair = skipPair
            guard let turn = skipTurn, SkipButton.pair(at: turn) != pair else { return }
            withAnimation(SkipButton.flip) { skipTurn = turn + 180 }
        }
    }

    private var thin: Bool {
        model.discFace == .lyrics && (ui.lyricsFull || tallLyrics) && ui.notes == nil && ui.dock < 0.5
    }

    /// The lyrics face has Back 30 seconds and Forward 30 seconds under the disc, so the skip buttons change to the
    /// songs while it shows, whatever Skip buttons says.
    /// A wide window that shows the lyrics beside the record has no 30 second buttons, so the skip buttons stay.
    private var singing: Bool { PadPlayer.lyricsOnDisc(model.discFace, pad: pad) && !ui.lyricsFull && ui.notes == nil }

    private var skipPair: SkipButtons { singing ? .songs : model.settings.skipButtons }

    /// The clocks and the five buttons. The room between them drags the dock open or closed.
    private func controls(clocks: Bool) -> some View {
        let player = model.player
        let wave = ui.wave
        return VStack(spacing: 4) {
            if clocks { Clocks(wave: wave) }
            HStack {
                LoopButton(wave: wave)
                Spacer()
                SkipButton(forward: false, pair: skipPair, keeps: !singing, turn: $skipTurn)
                Spacer()
                PlayPauseOrb(volume: true)
                Spacer()
                SkipButton(forward: true, pair: skipPair, keeps: !singing, turn: $skipTurn)
                Spacer()
                VocalsButton(dismissedFailure: $dismissedFailure, ui: ui)
            }
            .padding(.horizontal, 4)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .onChanged(drag.changed)
                .onEnded(drag.ended)
        )
    }

    /// The lanes change with the stems and with the volumes of the instruments.
    /// The waveform's rows change with the instruments that play, not with their volumes, so a slide on an instrument
    /// reads the bars again only when it turns the instrument off or back on.
    private var laneKey: String {
        let player = model.player
        let shown = WaveModel.shownStems(of: player)?.map(\.name).joined(separator: ",") ?? "song"
        return "\(player.song?.id ?? "") \(shown)"
    }
}

/// A round honey button with a glyph, like Play in the dock, which acts as the finger lands. Busy while a Mac's song is
/// copied before it can play.
struct HoneyOrbButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    var size: CGFloat = 56
    var busy = false
    let action: () -> Void

    var body: some View {
        PressButton(style: OrbStyle(color: Color(Theme.honey), busy: busy), action: action) {
            OrbGlyph(systemImage: systemImage, size: size)
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// The glyph of a honey button, in the size of the whole button.
struct OrbGlyph: View {
    let systemImage: String
    let size: CGFloat

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: (size * 22 / 56).rounded(), weight: .bold))
            .foregroundStyle(Color(Theme.honeyInk))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: size, height: size)
    }
}

/// Play or Pause for the song that is loaded, in the dock and in the player of an upright iPad window's songs face.
struct PlayPauseOrb: View {
    @Environment(AppModel.self) private var model
    var size: CGFloat = 56
    var identifier = "playButton"
    /// A ring around the button shows the volume of this device or of the Apple TV that plays the song, and a slide on the
    /// button changes it. A song on a Mac has no ring, and neither has one on a TV whose volume the Mac can't set.
    var volume = false

    var body: some View {
        let player = model.player
        let image = player.isPlaying ? "pause.fill" : "play.fill", label = player.isPlaying ? "Pause" : "Play"
        let busy = player.activity.map { !$0.failed } ?? false
        Group {
            if volume, player.song != nil, !elsewhere {
                VolumeOrb(systemImage: image, label: label, identifier: identifier, size: size, busy: busy, action: toggle)
            } else {
                HoneyOrbButton(systemImage: image, label: label, identifier: identifier, size: size, busy: busy, action: toggle)
            }
        }
        .disabled(player.song == nil)
    }

    private var elsewhere: Bool {
        model.player.streaming && (model.player.streamOutput == .mac || model.player.streamOutput == .tv && SystemVolume.shared.tvLevel == nil)
    }

    private func toggle() {
        model.player.togglePlay()
        Haptics.tap()
    }
}

/// Back 5 seconds or Forward 5 seconds, or Previous song or Next song, as Skip buttons says, and the songs while the
/// lyrics face shows its 30 second buttons. A swipe up or down on either one flips both to the other pair, a half turn
/// around their horizontal middle, and Skip buttons keeps the choice, except over the lyrics.
struct SkipButton: View {
    @Environment(AppModel.self) private var model
    let forward: Bool
    /// The pair that shows before any swipe.
    let pair: SkipButtons
    /// A swipe saves its pair in Skip buttons.
    let keeps: Bool
    @Binding var turn: Double?

    static let flip = Animation.spring(duration: 0.32, bounce: 0)

    /// The pair that shows at a turn: the 5 seconds at 0, 360…, the songs at 180, 540….
    static func pair(at turn: Double) -> SkipButtons {
        let angle = abs(turn.truncatingRemainder(dividingBy: 360))
        return angle > 90 && angle < 270 ? .songs : .seconds
    }

    var body: some View {
        let player = model.player
        let angle = turn ?? (pair == .songs ? 180 : 0)
        RoundButton(systemImage: forward ? "goforward.5" : "gobackward.5", label: forward ? "Forward 5 seconds" : "Back 5 seconds",
                    identifier: forward ? "forward5" : "back5") {
            player.skip(forward ? 5 : -5)
            Haptics.tick()
        }
        .accessibilityAction(named: "Songs") { flip(up: true) }
        .modifier(FlipFaces(angle: angle, back: RoundButton(systemImage: forward ? "forward.end" : "backward.end",
                                                             label: forward ? "Next song" : "Previous song",
                                                             identifier: forward ? "nextSong" : "previousSong") {
                // Next on the last song and Previous on the first one do nothing, so the button stays quiet too.
                if !(forward ? player.hasNext : player.hasPrevious) { return }
                Task { forward ? await player.next() : await player.previous() }
                Haptics.tick()
            }
            .accessibilityAction(named: "5 seconds") { flip(up: true) }))
        // Wins over the button's tap once the finger moves, so a swipe flips the pair without skipping.
        .highPriorityGesture(
            DragGesture(minimumDistance: 14)
                .onEnded { value in
                    let dx = value.translation.width, dy = value.translation.height
                    let predicted = value.predictedEndTranslation.height
                    guard abs(dy) > abs(dx) * 1.2, abs(dy) > 22 || abs(predicted) > 60 else { return }
                    flip(up: dy < 0)
                }
        )
        .onAppear { if turn == nil { turn = angle } }
    }

    /// A swipe up turns the top of the buttons away, a swipe down turns it towards the eye.
    private func flip(up: Bool) {
        let from = turn ?? (pair == .songs ? 180 : 0)
        let to = from + (up ? 180 : -180)
        Haptics.tap()
        withAnimation(Self.flip) { turn = to }
        if keeps { model.settings.skipButtons = Self.pair(at: to) }
    }
}

/// A face that turns around its horizontal middle by `angle`, with `back` on its other side: the face shows until a
/// quarter turn, then the back, upright.
private struct FlipFaces<Back: View>: ViewModifier, Animatable {
    var angle: Double
    let back: Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let showsBack = SkipButton.pair(at: angle) == .songs
        ZStack {
            content
                .opacity(showsBack ? 0 : 1)
                .allowsHitTesting(!showsBack)
                .accessibilityHidden(showsBack)
            back
                .rotation3DEffect(.degrees(180), axis: (x: 1, y: 0, z: 0))
                .opacity(showsBack ? 1 : 0)
                .allowsHitTesting(showsBack)
                .accessibilityHidden(!showsBack)
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
    }
}

/// The elapsed time, the loop and the time left, under the waveform.
struct Clocks: View {
    @Environment(AppModel.self) private var model
    let wave: WaveModel

    var body: some View {
        let player = model.player
        let position = wave.scrub ?? player.time
        HStack(alignment: .firstTextBaseline) {
            Text(timeText(position))
                .frame(minWidth: 44, alignment: .leading)
            Spacer()
            if let loop = player.loop {
                Text("\(timeText(loop.lowerBound)) to \(timeText(loop.upperBound))")
                    .font(Theme.font(12, .bold))
                    .foregroundStyle(Theme.honeyText)
            }
            Spacer()
            Text("−" + timeText(max(0, player.duration - position)))
                .frame(minWidth: 44, alignment: .trailing)
        }
        .font(Theme.font(12, .semibold))
        .monospacedDigit()
        .foregroundStyle(Theme.muted.opacity(0.8))
        .accessibilityHidden(true)
    }
}

/// The time played or the time left, at one end of the thin waveform.
private struct ClockText: View {
    @Environment(AppModel.self) private var model
    let wave: WaveModel
    let left: Bool

    var body: some View {
        let player = model.player
        let position = wave.scrub ?? player.time
        Text(left ? "−" + timeText(max(0, player.duration - position)) : timeText(position))
            .font(Theme.font(12, .semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.muted.opacity(0.8))
            .fixedSize()
            .frame(minWidth: 34, alignment: left ? .trailing : .leading)
            .accessibilityHidden(true)
    }
}

/// A 48-point round button of the transport.
struct RoundButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    var size: CGFloat = 24
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            RoundGlyph(systemImage: systemImage, size: size)
                .contentShape(.circle)
        }
        .buttonStyle(PressStyle(fill: true))
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// Darkens a control a little while a finger is on it, as the web remote's `:active` does.
struct PressStyle: ButtonStyle {
    var fill = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.pressLook(configuration.isPressed, fill: fill)
    }
}

extension View {
    /// The look of `PressStyle` while a finger is down, for a control that tracks its own touches instead of a Button's.
    func pressLook(_ pressed: Bool, fill: Bool = false) -> some View {
        background(Circle().fill(fill && pressed ? Theme.fill : .clear))
            .brightness(pressed && !fill ? -0.05 : 0)
            .animation(.easeOut(duration: 0.14), value: pressed)
    }
}

/// Loop: starts a loop where the song is, ends it, then clears it, as R does on the Mac. A long press turns Repeat
/// song on or off, as a long press on the record does.
private struct LoopButton: View {
    @Environment(AppModel.self) private var model
    let wave: WaveModel

    var body: some View {
        let player = model.player
        let started = wave.loopStart != nil
        let on = player.loop != nil
        LoopFace(on: on, started: started, repeatSong: player.repeatSong)
            .contentShape(.circle)
            .onTapGesture {
                wave.pressLoop(player: player)
                Haptics.tick()
            }
            .onLongPressGesture(minimumDuration: 0.5) {
                withAnimation(.snappy(duration: 0.25)) { player.repeatSong.toggle() }
                Haptics.flip()
            }
            .disabled(player.song == nil)
            .accessibilityElement()
            .accessibilityLabel("Loop")
            .accessibilityValue(on ? "On" : started ? "Started" : "")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("loopButton")
            .accessibilityAction { wave.pressLoop(player: player) }
            .accessibilityAction(named: "Repeat song") { player.repeatSong.toggle() }
    }
}

/// Vocals turns the singing off or on. The first time, the instruments are separated, and a ring around the button
/// fills while that runs, on the iPhone or on a Mac; the song then fades out and plays again without the singing from
/// where the tap was. A long press does the same from the beginning of the song, once every instrument is separated,
/// and turns the record to the lyrics for singing along.
/// The button turns honey only once the singing really stops, so a tap that waits for the separation doesn't read as
/// done. A failure turns the button red, and a tap tries again. In the dock and under the lyrics.
struct VocalsButton: View {
    @Environment(AppModel.self) private var model
    @Binding var dismissedFailure: Bool
    /// The player face, which turns to the lyrics when a long press starts the song again without its vocals.
    var ui: PlayerUI?
    var size: CGFloat = 48
    var background: Color = .clear
    var identifier = "vocalsButton"
    /// A long press just ended, so the tap that UIKit sends when the finger lifts does nothing.
    @State private var pressedLong = false

    /// The long press: the vocals off, the song from its beginning, and the lyrics on the disc.
    private func singAlong() {
        model.player.vocalsOffFromBeginning()
        ui?.showDiscFace(.lyrics, of: model)
    }

    var body: some View {
        let player = model.player
        let off = player.vocalsOff
        let failed: Bool = if case .failed = player.stemsState { !dismissedFailure } else { false }
        let progress: Double? = if case let .separating(p) = player.shownStemsState { p } else { nil }
        // Honey only once the vocals are off for real: while the instruments are separated, the singing goes on.
        let lit = player.vocalsSilenced && !failed
        ZStack(alignment: .topTrailing) {
            Button {
                if pressedLong {
                    pressedLong = false
                    return
                }
                if failed {
                    dismissedFailure = false
                    player.separateStems()
                } else {
                    player.toggleVocals()
                }
                Haptics.tick()
            } label: {
                VocalsFace(off: off, lit: lit, failed: failed, progress: progress, size: size, background: background)
                    .contentShape(.circle)
            }
            .buttonStyle(PressStyle(fill: !lit))
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                    guard !failed else { return }
                    pressedLong = true
                    singAlong()
                    Haptics.flip()
                }
            )
            .disabled(player.song == nil)
            .accessibilityLabel("Vocals")
            .accessibilityAction(named: "Vocals off from the beginning") { singAlong() }
            .accessibilityValue(progress.map { "\(Int($0 * 100))%" } ?? (off ? "Off" : ""))
            .accessibilityIdentifier(identifier)

            if failed {
                Button {
                    dismissedFailure = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 18, height: 18)
                        .background(Theme.card, in: .circle)
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: -2)
                .accessibilityLabel("Dismiss")
            }
        }
        .onChange(of: player.song?.id) { dismissedFailure = false }
    }
}
