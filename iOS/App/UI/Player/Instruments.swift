import SwiftUI
import UIKit

/// Instruments, as the HUD's circles with a volume ring like its halo: a slide up or down sets the volume from 0 to
/// 150%, a tap mutes or plays, a double tap sets 100%, and a long press plays that instrument alone.
struct InstrumentsSection: View {
    @Environment(AppModel.self) private var model
    /// Run more accurate separation is a button at the right end of the row instead of an item of a menu behind the name.
    @Environment(\.accurateButton) private var accurateButton
    let ui: PlayerUI
    /// The question before the accurate separation starts, with the time that it takes.
    @State private var asking: AccurateQuestion?
    /// The width of the row of circles.
    @State private var width: CGFloat = 0

    /// The circles as wide as a cell of the row lets them be, with room between their volume rings, which are 45 points
    /// wide in a circle of 48. Seven of them only fit at their full size from a 402 point iPhone up.
    static func side(width: CGFloat, columns: Int) -> CGFloat {
        guard width > 0 else { return 48 }
        return min(48, max(28, (width / CGFloat(columns) - 4.4) * 48 / 45))
    }

    var body: some View {
        let player = model.player
        let changed = player.volumes.values.contains { abs($0 - 1) > 0.001 }
        let stems = player.shownStems
        // The Mac's rule for its halos: one row up to seven instruments, then two rows of at least six columns, the
        // second one centred under the first.
        let columns = stems.count > 7 ? max(6, (stems.count + 1) / 2) : max(1, stems.count)
        VStack(spacing: 8) {
            // Beside Play all and Lock instruments, a 402 point iPhone has room for the pill's name only with the
            // gaps a little narrower, and a 375 point one has none: there the pill shows its glyph alone.
            ViewThatFits(in: .horizontal) {
                header(changed: changed, named: true, spacing: 10)
                header(changed: changed, named: true, spacing: 6)
                header(changed: changed, named: false, spacing: 8)
                header(changed: changed, named: false, runNamed: false, spacing: 10)
            }
            .animation(.snappy(duration: 0.2), value: changed)
            .animation(.snappy(duration: 0.2), value: player.keepInstruments)
            .animation(.snappy(duration: 0.28), value: ui.transcribeWide(volumes: model.player.volumes, shown: model.player.shownStems))
            .animation(.easeOut(duration: 0.2), value: player.instrumentsWaiting)
            .frame(minHeight: 30)
            .padding(.horizontal, 2)
            StemRows(columns: columns) {
                ForEach(stems) { stem in
                    StemCircle(stem: stem, side: Self.side(width: width, columns: columns))
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .animation(.snappy(duration: 0.3), value: stems)
        }
        .task(id: accurateCheck) {
            if let song = player.song { model.accurate.refresh(for: song) }
        }
        .alert("Run more accurate stem separation?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
               presenting: asking) { question in
            Button("Cancel", role: .cancel) {}
            Button("Separate") {
                model.accurate.run(question.song, on: question.mac)
                Haptics.tick()
            }
            .accessibilityIdentifier("runAccurate")
        } message: { question in
            Text(question.message)
        }
    }

    /// The song and whether its Mac answers: the Mac is asked again about the accurate model when either changes.
    private var accurateCheck: String {
        guard let song = model.player.song else { return "" }
        let answers = model.accurate.mac(for: song).map { model.macAnswers($0.id) } ?? false
        return "\(song.id)|\(answers)"
    }

    /// The name of the section, with a menu behind it while the paired Mac offers the accurate separation.
    @ViewBuilder
    private var name: some View {
        if !accurateButton, let song = model.player.song, !model.player.streaming, let offer = model.accurate.offer(for: song) {
            Menu {
                switch offer {
                case let .run(mac):
                    Button("Run more accurate stem separation", systemImage: "wand.and.sparkles") { ask(song, on: mac) }
                        .accessibilityIdentifier("accurateRun")
                case let .busy(other):
                    Button {} label: {
                        Label("Run more accurate stem separation", systemImage: "wand.and.sparkles")
                        Text("Busy with \(quotedName(other))")
                    }
                    .disabled(true)
                case .stop:
                    Button("Stop accurate stem separation", systemImage: "stop.fill") {
                        model.accurate.stop()
                        Haptics.tick()
                    }
                    .accessibilityIdentifier("accurateStop")
                case .paused:
                    Button("Resume accurate stem separation", systemImage: "play.fill") {
                        model.accurate.resume()
                        Haptics.tick()
                    }
                    .accessibilityIdentifier("accurateResume")
                    Button("Stop accurate stem separation", systemImage: "stop.fill") {
                        model.accurate.stop()
                        Haptics.tick()
                    }
                    .accessibilityIdentifier("accurateStop")
                }
            } label: {
                HStack(spacing: 3) {
                    SectionLabel(text: "Instruments")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Theme.muted.opacity(0.6))
                }
                .padding(.vertical, 8)
                .contentShape(.rect)
                .padding(.vertical, -8)
            }
            .fixedSize()
            .accessibilityLabel("Instruments menu")
            .accessibilityIdentifier("instrumentsMenu")
        } else {
            SectionLabel(text: "Instruments")
                .fixedSize()
        }
    }

    private func ask(_ song: Song, on mac: MacInfo) {
        let sends = model.accurate.sends(song, to: mac)
        // A Mac without the model downloads it before it separates.
        let size = model.accurate.modelSize(on: mac).map { "\(Int((Double($0) / 1_000_000).rounded())) MB" }
        let after = size.map { ", once \(mac.name) has downloaded the separation model (\($0))" } ?? ""
        let time = model.accurate.estimate(for: song, on: mac).map {
            "It will take about \(AccurateTime.words($0)) on \(mac.name) to \(sends ? "send and separate" : "separate") the whole song\(after)."
        } ?? size.map { "Muskey will first download the separation model (\($0)) on \(mac.name)." }
        let message = [time, "The separation keeps going while Muskey is closed."]
            .compactMap(\.self).joined(separator: " ")
        asking = AccurateQuestion(song: song, mac: mac, message: message)
    }

    /// The name with Transcribe or the separation's progress after it, then Play all and Lock instruments at the end. With
    /// `accurateButton`, Run more accurate separation closes the row on the right, with its words while `runNamed`.
    private func header(changed: Bool, named: Bool, runNamed: Bool = true, spacing: CGFloat) -> some View {
        let player = model.player
        return HStack(spacing: spacing) {
            HStack(spacing: spacing) {
                name
                // The progress sits in the header, apart from the volume rings, which it would look like. It needs
                // the room while it runs, and Transcribe waits for it anyway.
                if player.instrumentsWaiting {
                    let place = model.stemsPlace
                    SeparatingBar(progress: player.separationProgress ?? 0, place: place,
                                  keepOpen: place == .here && !model.background.continues(model.stemsJob))
                        .transition(.opacity)
                } else if let song = player.song, !player.streaming, let phase = model.accurate.phase(of: song) {
                    AccurateStatus(phase: phase, mac: model.accurate.mac(for: song), unreachable: model.accurate.unreachable)
                        .transition(.opacity)
                } else if !ui.transcribeWide(volumes: model.player.volumes, shown: model.player.shownStems) {
                    transcribePill(named: named)
                        .transition(.scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if changed {
                ResetButton(label: "Play all instruments") {
                    player.playAllInstruments()
                    Haptics.tick()
                }
                .accessibilityIdentifier("playAllInstruments")
                .transition(.scale.combined(with: .opacity))
            }
            // Only for changed instruments, or while it is on, so it can be turned off with every instrument playing.
            if changed || player.keepInstruments {
                LockToggle(title: "Lock instruments", isOn: player.keepInstruments, small: true) {
                    player.toggleKeepInstruments()
                    Haptics.tick()
                }
                .fixedSize()
                .accessibilityIdentifier("keepInstruments")
                .transition(.scale.combined(with: .opacity))
            }
            // At the right end of the row, where it stays whether Play all and Lock instruments show or not.
            if accurateButton, let song = player.song, !player.streaming, case let .run(mac) = model.accurate.offer(for: song) {
                runButton(named: runNamed) { ask(song, on: mac) }
                    .transition(.opacity)
            }
        }
    }
}

extension InstrumentsSection {
    /// Transcribe after the wide button was seen three times: a pill that opens the wide button again, whose line says
    /// what it needs when no instrument plays alone.
    private func transcribePill(named: Bool) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.28)) { ui.transcribePill = false }
            Haptics.tick()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "music.quarternote.3")
                    .font(.system(size: 9, weight: .bold))
                if named {
                    Text("Transcribe")
                        .font(Theme.font(11, .bold))
                }
            }
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Theme.fill, in: .capsule)
            .padding(.vertical, 10)
            .contentShape(.capsule)
            .padding(.vertical, -10)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Transcribe")
        .accessibilityIdentifier("transcribePill")
    }
}

extension InstrumentsSection {
    /// Run more accurate separation, at the right end of the row of the name: a pill like Transcribe's, which asks first,
    /// as the menu's item does. Its glyph alone where the row has no room for its name.
    private func runButton(named: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
            Haptics.tick()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "wand.and.sparkles")
                    .font(.system(size: 9, weight: .bold))
                if named {
                    Text("Run more accurate separation")
                        .font(Theme.font(11, .bold))
                }
            }
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Theme.fill, in: .capsule)
            .padding(.vertical, 10)
            .contentShape(.capsule)
            .padding(.vertical, -10)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Run more accurate separation")
        .accessibilityIdentifier("accurateRun")
    }
}

extension EnvironmentValues {
    /// Run more accurate separation shows as a button in the row of Instruments, where a card has the room for it.
    @Entry var accurateButton = false
}

/// The question before the accurate separation starts.
private struct AccurateQuestion {
    let song: Song
    let mac: MacInfo
    let message: String
}

/// The circles in rows of `columns` equal columns, each row centred, so a shorter last row sits in the middle.
private struct StemRows: Layout {
    var columns: Int
    var spacing: CGFloat = 8

    private func cell(_ width: CGFloat) -> CGFloat { width / CGFloat(max(1, columns)) }

    private func rowHeight(_ subviews: Subviews, cell: CGFloat) -> CGFloat {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? CGFloat(columns) * 52
        let rows = (subviews.count + columns - 1) / max(1, columns)
        let height = rowHeight(subviews, cell: cell(width))
        return CGSize(width: width, height: CGFloat(rows) * height + CGFloat(max(0, rows - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cell = cell(bounds.width)
        let height = rowHeight(subviews, cell: cell)
        for (i, subview) in subviews.enumerated() {
            let row = i / columns, column = i % columns
            let inRow = min(columns, subviews.count - row * columns)
            let start = bounds.minX + (bounds.width - CGFloat(inRow) * cell) / 2
            subview.place(at: CGPoint(x: start + (CGFloat(column) + 0.5) * cell, y: bounds.minY + CGFloat(row) * (height + spacing)),
                          anchor: .top, proposal: ProposedViewSize(width: cell, height: height))
        }
    }
}

/// Run More Accurate Stem Separation in the Instruments header: a bar while the song is sent, separated on the Mac or
/// downloaded, with Stop after it, and with Resume before Stop while it is paused. A failure, a busy Mac or a Mac that
/// doesn't answer is a coloured status, with Retry where trying again helps.
private struct AccurateStatus: View {
    @Environment(AppModel.self) private var model
    let phase: AccurateStems.Phase
    let mac: MacInfo?
    let unreachable: Bool

    var body: some View {
        HStack(spacing: 6) {
            switch phase {
            case let .failed(message):
                status(["Accurate separation failed", "Failed"], label: "Accurate separation failed, \(message)")
                retry
            case let .busy(other):
                status(["Busy with \(quotedName(other))", "Busy"])
                retry
            default:
                if unreachable {
                    status([mac.map { "\($0.name) not reachable" }, "Not reachable"].compactMap(\.self))
                } else {
                    AccurateBar(phase: phase, mac: mac)
                    if case .paused = phase { resume }
                    stop
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A dot and red words, the longest that fit.
    private func status(_ texts: [String], label: String? = nil) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Theme.redText)
                .frame(width: 6, height: 6)
            ViewThatFits(in: .horizontal) {
                ForEach(texts, id: \.self) { text in
                    Text(text)
                        .font(Theme.font(11, .bold))
                        .foregroundStyle(Theme.redText)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? texts[0])
        .accessibilityIdentifier("accurateStatus")
    }

    private var retry: some View {
        Button {
            model.accurate.retry()
            Haptics.tick()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 9, weight: .bold))
                Text("Retry")
                    .font(Theme.font(11, .bold))
            }
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Theme.redText)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Theme.redTint, in: .capsule)
            .padding(.vertical, 10)
            .contentShape(.capsule)
            .padding(.vertical, -10)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Retry")
        .accessibilityIdentifier("accurateRetry")
    }

    private var resume: some View {
        Button {
            model.accurate.resume()
            Haptics.tick()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "play.fill")
                    .font(.system(size: 9, weight: .bold))
                Text("Resume")
                    .font(Theme.font(11, .bold))
            }
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Theme.honeyText)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(Theme.honeyTint, in: .capsule)
            .padding(.vertical, 10)
            .contentShape(.capsule)
            .padding(.vertical, -10)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Resume accurate stem separation")
        .accessibilityIdentifier("accurateResumeButton")
    }

    private var stop: some View {
        Button {
            model.accurate.stop()
            Haptics.tick()
        } label: {
            Image(systemName: "stop.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: 30, height: 22)
                .background(Theme.fill, in: .capsule)
                .padding(.vertical, 10)
                .contentShape(.capsule)
                .padding(.vertical, -10)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Stop accurate stem separation")
        .accessibilityIdentifier("accurateStopButton")
    }
}

/// How far the Mac got with the accurate separation, as a bar like the live separation's, with the words that fit.
private struct AccurateBar: View {
    let phase: AccurateStems.Phase
    let mac: MacInfo?

    var body: some View {
        let progress = phase.progress
        // A paused separation doesn't move, so its fill rests instead of pulsing.
        let paused = if case .paused = phase { true } else { false }
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                Capsule()
                    .fill(Theme.honeyTint)
                    .frame(width: max(proxy.size.height, proxy.size.width * min(1, max(0, progress))))
                    .phaseAnimator([false, true]) { fill, bright in
                        fill.opacity(bright && !paused ? 1 : 0.55)
                    } animation: { _ in .easeInOut(duration: 1.4) }
                    .animation(.linear(duration: 0.3), value: progress)
                ViewThatFits(in: .horizontal) {
                    ForEach(texts, id: \.self) { text in
                        Text(text)
                            .font(Theme.font(11, .bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .foregroundStyle(Theme.honeyText)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 22)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Accurate stem separation")
        .accessibilityValue([percent, left].compactMap(\.self).joined(separator: ", "))
        .accessibilityIdentifier("accurateBar")
    }

    private var percent: String { "\(Int((phase.progress * 100).rounded()))%" }

    private var left: String? {
        guard case let .separating(_, seconds?) = phase else { return nil }
        return "\(AccurateTime.words(seconds)) left"
    }

    /// From the whole line down to the percentage.
    private var texts: [String] {
        let count = "\(AccurateStems.instruments) instruments"
        switch phase {
        case .separating:
            guard let left else { return ["Separating \(count)", "Separating", percent] }
            return ["Separating \(count) · \(left)", "\(count) · \(left)", left, percent]
        case .waiting:
            return [mac.map { "Waiting on \($0.name)" }, "Waiting", percent].compactMap(\.self)
        case .paused:
            return ["Paused at \(percent)", "Paused", percent]
        case .sending:
            return [mac.map { "Sending to \($0.name)" }, "Sending", percent].compactMap(\.self)
        case .model:
            return ["Downloading the separation model", "Downloading the model", percent]
        case .downloading:
            return ["Downloading \(count)", "Downloading", percent]
        case .failed, .busy:
            return []
        }
    }
}

/// How far the separation got toward the moment that the changed instruments play from, as a bar with "Separating" in
/// it, after the symbol of the device that separates. The fill pulses slowly, so a separation that moves the bar slowly
/// never looks stalled. When the separation stops once Muskey leaves the screen, the bar says to keep it open.
private struct SeparatingBar: View {
    let progress: Double
    var place: WorkPlace?
    var keepOpen = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.fill)
                Capsule()
                    .fill(Theme.honeyTint)
                    .frame(width: max(proxy.size.height, proxy.size.width * min(1, max(0, progress))))
                    .phaseAnimator([false, true]) { fill, bright in
                        fill.opacity(bright ? 1 : 0.55)
                    } animation: { _ in .easeInOut(duration: 1.4) }
                    .animation(.linear(duration: 0.3), value: progress)
                // The header leaves the bar little room beside Lock instruments on a small iPhone: the words that
                // fit, from the whole line down to the bare name. The Transcribe button, which waits for the
                // separation, has the room for the whole line.
                ViewThatFits(in: .horizontal) {
                    if keepOpen { words("Separating · keep Muskey open", symbol: true) }
                    words("Separating", symbol: true)
                    words("Separating", symbol: false)
                }
                .foregroundStyle(Theme.honeyText)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 22)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(["Separating", place?.name, keepOpen ? "keep Muskey open" : nil].compactMap(\.self).joined(separator: ", "))
        .accessibilityValue("\(Int((progress * 100).rounded()))%")
        .accessibilityIdentifier("separatingBar")
    }

    private func words(_ text: String, symbol: Bool) -> some View {
        HStack(spacing: 4) {
            if symbol, let place {
                Image(systemName: place.symbol)
                    .font(.system(size: 9.5, weight: .bold))
            }
            Text(text)
                .font(Theme.font(11, .bold))
                .lineLimit(1)
        }
        .fixedSize()
    }
}

private struct StemCircle: View {
    @Environment(AppModel.self) private var model
    let stem: Stem
    let side: CGFloat

    var body: some View {
        let player = model.player
        let volume = player.volumes[stem] ?? 1
        InstrumentSlide(volume: volume, set: { player.setVolume($0, of: stem) }, tap: tap, reset: { player.setVolume(1, of: stem) }, hold: { player.solo(stem) }) { sliding, pressed in
            StemCircleFace(stem: stem, volume: volume, waiting: player.instrumentsWaiting, adjusting: sliding, pressed: pressed, side: side) { color, volume in
                // The levels only run while the dock is open, since the closed dock keeps the circles out of sight.
                LevelGlow(stem: stem, color: color, volume: volume, live: player.isPlaying && model.dockOpen)
            }
        }
        .accessibilityLabel(stem.name)
        .accessibilityIdentifier("stem-\(stem.name.lowercased())")
    }

    /// False when nothing changed.
    private func tap() -> Bool {
        let player = model.player
        if player.volumes[stem] ?? 1 < 0.01 {
            player.setVolume(1, of: stem)
        } else {
            // Every instrument muted plays nothing, so the last one stays on.
            let others = player.shownStems.filter { $0 != stem && (player.volumes[$0] ?? 1) > 0.01 }
            guard !others.isEmpty else { return false }
            player.setVolume(0, of: stem)
        }
        return true
    }
}

/// The touches of an instrument's circle: a slide up or down sets its volume from 0 to 150%, a tap mutes it or plays it
/// again, a second tap resets it, and a hold plays only it. The instruments of a preset work the same way.
struct InstrumentSlide<Face: View>: View {
    let volume: Float
    /// The circle is in a list, which scrolls under a quick swipe.
    var inList = false
    let set: (Float) -> Void
    /// False when the tap changed nothing.
    let tap: () -> Bool
    let reset: () -> Void
    let hold: () -> Void
    @ViewBuilder let face: (_ sliding: Bool, _ pressed: Bool) -> Face
    @State private var press: Press?
    @State private var holding: Task<Void, Never>?
    @State private var tappedAt: Date?

    private struct Press {
        var y: CGFloat
        var volume: Float
        var sliding = false
        var held = false
    }

    var body: some View {
        face(press?.sliding == true, press != nil)
            .contentShape(Rectangle())
            // A drag of SwiftUI's only hears of a still finger once it lifts, in a list and in the player of the iPad.
            .gesture(InstrumentTouch(scrolls: inList, moved: moved) { lifted in
                if lifted { ended() } else { cancelled() }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityValue("\(Int((volume * 100).rounded()))%")
            .accessibilityAdjustableAction { direction in set(min(max(volume + (direction == .increment ? 0.1 : -0.1), 0), 1.5)) }
    }

    private func moved(from start: CGFloat, to y: CGFloat) {
        if press == nil {
            press = Press(y: start, volume: volume)
            holding?.cancel()
            holding = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, var current = press, !current.sliding else { return }
                current.held = true
                press = current
                hold()
                Haptics.flip()
            }
        }
        guard var current = press, !current.held else { return }
        if !current.sliding {
            guard abs(y - start) >= 8 else { return }
            current.sliding = true
            current.y = y
            holding?.cancel()
        }
        press = current
        // 150 points of travel for 100%, and a catch at 100% on the way through.
        var next = (max(0, min(1.5, current.volume + Float(current.y - y) / 150)) * 100).rounded() / 100
        if abs(next - 1) < 0.03 { next = 1 }
        guard abs(next - volume) > 0.001 else { return }
        let crossed = Int((volume * 20).rounded(.down)) != Int((next * 20).rounded(.down)) || next == 1
        set(next)
        if crossed { Haptics.tick() }
    }

    private func cancelled() {
        holding?.cancel()
        press = nil
    }

    private func ended() {
        holding?.cancel()
        let tapped = press.map { !$0.sliding && !$0.held } ?? false
        press = nil
        guard tapped else { return }
        // A second tap within 350 ms resets the instrument. The first tap still works at once, since waiting to tell the two
        // apart would delay every tap.
        if let tappedAt, Date().timeIntervalSince(tappedAt) < 0.35 {
            self.tappedAt = nil
            reset()
            Haptics.tick()
            return
        }
        tappedAt = Date()
        if tap() { Haptics.tick() }
    }
}

/// A touch on a circle, and on Play with its volume ring. Nothing scrolls or turns under it while it lasts.
struct InstrumentTouch: UIGestureRecognizerRepresentable {
    /// A quick swipe is left to the list that the circle is in.
    let scrolls: Bool
    /// The size of the circle, for one that leaves the touches around it to what it lies on. A touch counts for a control
    /// from a few points away, which would take a drag of the dock that starts right above Play.
    var circle: CGFloat?
    let moved: (_ start: CGFloat, _ y: CGFloat) -> Void
    /// The finger lifted, or the touch was taken away.
    let ended: (_ lifted: Bool) -> Void

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var began = false
        var circle: CGFloat?
        private let converter: CoordinateSpaceConverter

        init(converter: CoordinateSpaceConverter) { self.converter = converter }

        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let circle else { return true }
            let place = converter.convert(globalPoint: touch.location(in: nil))
            return hypot(place.x - circle / 2, place.y - circle / 2) <= circle / 2
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(converter: converter) }

    func makeUIGestureRecognizer(context: Context) -> CircleTouch {
        let touch = CircleTouch()
        touch.scrolls = scrolls
        context.coordinator.circle = circle
        touch.delegate = context.coordinator
        return touch
    }

    func handleUIGestureRecognizerAction(_ touch: CircleTouch, context: Context) {
        switch touch.state {
        case .began, .changed:
            context.coordinator.began = true
            moved(touch.start.y, touch.location(in: nil).y)
        case .ended:
            // A quick tap lifts before the touch began.
            if !context.coordinator.began { moved(touch.start.y, touch.start.y) }
            context.coordinator.began = false
            ended(true)
        case .cancelled, .failed:
            context.coordinator.began = false
            ended(false)
        default: break
        }
    }
}

/// A finger has the circle as soon as it lands. In a list, a finger that rests or moves slowly has it a moment later, and a
/// quick swipe that starts there scrolls the list.
final class CircleTouch: UIGestureRecognizer {
    private static let rest: TimeInterval = 0.08
    private static let swipe: CGFloat = 16
    var scrolls = false
    private(set) var start = CGPoint.zero
    private var timer: Timer?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard timer == nil, state == .possible, numberOfTouches <= 1, let touch = touches.first else { return touches.forEach { ignore($0, for: event) } }
        start = touch.location(in: nil)
        guard scrolls else { return state = .began }
        timer = Timer.scheduledTimer(withTimeInterval: Self.rest, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state == .possible else { return }
                self.state = .began
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        let now = location(in: nil)
        if state == .possible {
            if hypot(now.x - start.x, now.y - start.y) > Self.swipe { state = .failed }
        } else {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .ended }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = state == .possible ? .failed : .cancelled }

    override func reset() {
        timer?.invalidate()
        timer = nil
    }
}

/// The glow of the instrument's orb (`StemGlow`), with the level that the iPhone's engine hears.
private struct LevelGlow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageCovered) private var covered
    let stem: Stem
    let color: Color
    let volume: Float
    let live: Bool

    var body: some View {
        StemGlow(color: color, volume: volume, live: live && !covered) { model.player.engine.stemLevel(stem) }
    }
}
