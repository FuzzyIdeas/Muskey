import SwiftUI

extension EnvironmentValues {
    /// The lyrics take the whole room between the top row and the dock, with `LyricsControls` under them and the title
    /// over them: on an iPhone, and in a window as narrow as one. A wide window has layouts of its own.
    @Entry var tallLyrics = false
}

/// The row under the lyrics: the capo, the key and the timing of the lines, each a value between − and +, which a
/// double tap on the value sets back. The key is in
/// the middle, where the key row under the record has it. A chevron over the key points the way out: a tap on it, or a
/// swipe up that starts anywhere on the row, brings the record back, since a swipe on the lines scrolls them.
struct LyricsControls: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    static let height: CGFloat = 48
    static let chevron: CGFloat = 18
    /// All that the row takes under the lyrics.
    static let room = height + chevron

    /// How far a swipe that sends the lyrics away has pulled the row.
    @GestureState private var pull: CGFloat = 0
    @State private var landedAt: Date?

    var body: some View {
        VStack(spacing: 0) {
            Button { close() } label: {
                Image(systemName: "chevron.compact.up")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 120, height: Self.chevron)
                    // As easy to hit as a taller button, up into the faded end of the lines.
                    .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close lyrics")
            .accessibilityIdentifier("lyricsClose")
            controls
        }
        .contentShape(Rectangle())
        .offset(y: pull)
        .animation(.spring(duration: 0.3, bounce: 0.2), value: pull)
        .simultaneousGesture(swipe)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .scratchHole()
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($pull) { value, pull, _ in
                let dx = value.translation.width, dy = value.translation.height
                pull = abs(dy) > max(10, abs(dx)) ? max(-28, min(10, dy * 0.4)) : 0
            }
            .onChanged { _ in if landedAt == nil { landedAt = .now } }
            .onEnded { value in
                let landed = landedAt ?? .now
                landedAt = nil
                let dx = value.translation.width, dy = value.translation.height
                guard dy < 0, -dy > abs(dx) * 1.3, dy < -40 || (dy < -12 && value.predictedEndTranslation.height < -100) else { return }
                // The buttons act as a finger lands on them, so a swipe that started on one takes its step back.
                ui.undoRowPress(since: landed.addingTimeInterval(-0.2))
                close()
            }
    }

    private func close() {
        guard model.discFace == .lyrics else { return }
        ui.showDiscFace(.record, of: model)
    }

    private var controls: some View {
        let timed = model.lyricsMark != nil
        return HStack(spacing: 0) {
            CapoCell(ui: ui, chords: model.lyricsChords, enabled: model.lyricsChords.shown && model.hasLyricsChords)
            KeyStepRow(ui: ui, singing: true, cell: true)
            LyricsTimingStepper(cell: true, stepping: {
                let shift = model.lyricsTiming?.shift ?? 0
                ui.rowPressed { model.setLyricsShift(shift) }
            })
                .disabled(!timed)
                .opacity(timed ? 1 : 0.35)
        }
        .frame(height: Self.height)
    }
}

extension AppModel {
    /// The chords of the song that plays were found, and its lines have times that they can be placed over. Lines with
    /// estimated times get no chords, which would land on the wrong words.
    var hasLyricsChords: Bool {
        guard case let .ready(_, _, estimated) = lyrics, !estimated else { return false }
        return !lyricsChords.fitted(for: player.song).isEmpty
    }
}

/// The value of a control in the row under the lyrics, with its name under it.
struct LyricsCellValue<Value: View>: View {
    let name: Text
    var color: Color = Theme.muted
    var width: CGFloat = 52
    @ViewBuilder let value: Value

    var body: some View {
        VStack(spacing: 1) {
            value
                .frame(height: 20)
            name
                .font(Theme.font(11, .semibold))
                .foregroundStyle(color)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: width, height: LyricsControls.height)
        .contentShape(Rectangle())
    }
}

/// − or + of a control in the row under the lyrics.
struct LyricsCellGlyph: View {
    let systemImage: String
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(Theme.ink.opacity(enabled ? 0.85 : 0.3))
            .frame(minWidth: 24, idealWidth: 38, maxWidth: 38)
            .frame(height: LyricsControls.height)
            .contentShape(Rectangle())
    }
}

/// The capo of the song, dimmed while the chords that it moves are hidden or weren't found.
private struct CapoCell: View {
    let ui: PlayerUI
    let chords: LyricsChords
    let enabled: Bool

    var body: some View {
        let capo = chords.capo
        HStack(spacing: 0) {
            step("minus", label: "Capo down", identifier: "lyricsCapoDown", by: -1)
                .disabled(!enabled || capo == 0)
            LyricsCellValue(name: Text("Capo")) {
                Text("\(capo)")
                    .font(Theme.font(15, .bold))
                    .foregroundStyle(Theme.ink)
                    .contentTransition(.numericText(value: Double(capo)))
            }
            .onTapGesture(count: 2) {
                guard enabled, capo != 0 else { return }
                Haptics.tap()
                chords.capo = 0
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAction(named: "Reset capo") { if enabled { chords.capo = 0 } }
            .accessibilityLabel(capo == 0 ? "No capo" : "Capo \(capo)")
            .accessibilityIdentifier("lyricsCapo")
            step("plus", label: "Capo up", identifier: "lyricsCapoUp", by: 1)
                .disabled(!enabled || capo >= NotesCapoStore.highest)
        }
        .frame(maxWidth: .infinity)
        .opacity(enabled ? 1 : 0.35)
        .animation(.snappy(duration: 0.2), value: capo)
        .animation(.smooth(duration: 0.25), value: enabled)
    }

    private func step(_ symbol: String, label: String, identifier: String, by amount: Int) -> some View {
        PressButton(style: BareStyle(), action: {
            Haptics.tick()
            let capo = chords.capo
            ui.rowPressed { chords.capo = capo }
            chords.capo = max(0, min(NotesCapoStore.highest, chords.capo + amount))
        }) {
            LyricsCellGlyph(systemImage: symbol)
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// Chords in the top row while the lyrics show, in the place of Share: shows or hides the chords over the lines, for
/// every song. Dimmed for a song whose chords weren't found.
struct LyricsChordsButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let chords = model.lyricsChords
        let found = model.hasLyricsChords
        let on = chords.shown && found
        PressButton(style: BareStyle(), action: {
            Haptics.tap()
            withAnimation(.smooth(duration: 0.25)) { chords.shown.toggle() }
        }) {
            ChordsGlyph()
                .foregroundStyle(Theme.ink.opacity(on ? 1 : 0.55))
                .frame(width: 19, height: 20)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Theme.ink.opacity(on ? 0.2 : 0)))
                .contentShape(.circle)
        }
        .faceGlass(.regular.interactive(), in: .circle)
        .disabled(!found)
        .opacity(found ? 1 : 0.5)
        .animation(.smooth(duration: 0.2), value: on)
        .accessibilityLabel("Chords")
        .accessibilityValue(chords.shown ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("lyricsChords")
    }
}

/// A chord diagram: the nut, two frets, three strings and two fingers.
private struct ChordsGlyph: View {
    var body: some View {
        Canvas { context, size in
            let nut: CGFloat = 2.6, line: CGFloat = 1.4, dot: CGFloat = 5.2
            let left = dot / 2, right = size.width - dot / 2, top = nut / 2, bottom = size.height - line / 2
            let fret = (bottom - top) / 2
            var thin = Path()
            for x in [left, size.width / 2, right] {
                thin.move(to: CGPoint(x: x, y: top))
                thin.addLine(to: CGPoint(x: x, y: bottom))
            }
            for y in [top + fret, bottom] {
                thin.move(to: CGPoint(x: left, y: y))
                thin.addLine(to: CGPoint(x: right, y: y))
            }
            context.stroke(thin, with: .foreground, style: StrokeStyle(lineWidth: line, lineCap: .round))
            var thick = Path()
            thick.move(to: CGPoint(x: left, y: top))
            thick.addLine(to: CGPoint(x: right, y: top))
            context.stroke(thick, with: .foreground, style: StrokeStyle(lineWidth: nut, lineCap: .round))
            for (x, y) in [(size.width / 2, top + fret * 0.52), (left, top + fret * 1.5)] {
                context.fill(Path(ellipseIn: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot)), with: .foreground)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The first row of the open dock while the lyrics show: the 30 second skips for singing along, and Share, whose place
/// in the top row the chords have.
struct LyricsDockRow: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        HStack(spacing: 8) {
            skip("gobackward.30", label: "Back 30 seconds", identifier: "back30", by: -30)
            share
            skip("goforward.30", label: "Forward 30 seconds", identifier: "forward30", by: 30)
        }
        .disabled(model.player.song == nil)
    }

    private func skip(_ symbol: String, label: String, identifier: String, by seconds: Double) -> some View {
        Button {
            model.player.skip(seconds)
            Haptics.tick()
        } label: {
            capsule { Image(systemName: symbol).font(.system(size: 18, weight: .semibold)) }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private var share: some View {
        let failed = ui.share == .failed
        return Button {
            SongShare.start(ui: ui, player: model.player)
        } label: {
            capsule(tint: failed ? Theme.redTint : Theme.fill) {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 15, weight: .semibold))
                    Text(title).font(Theme.font(15, .bold)).monospacedDigit()
                }
                .foregroundStyle(failed ? Theme.redText : Theme.ink)
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityIdentifier("shareButton")
    }

    private var title: String {
        switch ui.share {
        case let .rendering(progress): "Share \(Int(progress * 100))%"
        case .failed: "Share failed"
        default: "Share"
        }
    }

    private func capsule(tint: Color = Theme.fill, @ViewBuilder content: () -> some View) -> some View {
        content()
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(tint, in: .capsule)
            .contentShape(.capsule)
    }
}
