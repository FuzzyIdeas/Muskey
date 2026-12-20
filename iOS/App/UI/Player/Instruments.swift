import SwiftUI

extension Stem {
    /// The instrument's orb in OKLCH (lightness, chroma, hue) in dark and light mode. The web remote (`Web/remote.js`)
    /// and the Mac HUD (`Sources/StemsView.swift`) use the same values.
    var tone: (dark: (l: Double, c: Double, h: Double), light: (l: Double, c: Double, h: Double)) {
        switch self {
        case .bass: ((0.515, 0.217, 42.7), (0.865, 0.1996, 42.7))
        case .drums: ((0.61, 0.126, 36), (0.96, 0.1159, 36))
        case .guitar: ((0.49, 0.136, 119.2), (0.84, 0.1251, 119.2))
        case .piano: ((0.415, 0.15, 275.2), (0.765, 0.138, 275.2))
        case .vocals: ((0.68, 0.193, 7.5), (1, 0.1776, 7.5))
        case .winds: ((0.53, 0.152, 95.2), (0.88, 0.1398, 95.2))
        case .other: ((0.56, 0.043, 7.5), (0.91, 0.0396, 7.5))
        // The finer stems of the Mac's accurate separation, with hues between the ones above, close to the stem they split.
        case .acousticGuitar: ((0.52, 0.12, 140), (0.87, 0.11, 140))
        case .electricGuitar: ((0.49, 0.136, 119.2), (0.84, 0.1251, 119.2))
        case .keys: ((0.45, 0.13, 300), (0.8, 0.12, 300))
        case .strings: ((0.52, 0.11, 65), (0.87, 0.1, 65))
        case .mallets: ((0.55, 0.1, 205), (0.9, 0.09, 205))
        case .sitar: ((0.52, 0.11, 165), (0.87, 0.1, 165))
        case .effects: ((0.5, 0.1, 245), (0.85, 0.09, 245))
        }
    }

    /// The hue of the instrument, for its orb, its ring and its lane in the waveform.
    var hue: Double { tone.dark.h }

    /// The volume ring: at 100% the palette's ring (lightness 0.67, chroma 0.1), towards a dim grey at 0% (0.45, 0.05)
    /// and towards white with no chroma at 150%, in a straight line between those. Light mode mirrors the lightness, so
    /// a louder ring gets darker on the light background, up to near black at 150%.
    func ring(volume: Double, dark: Bool) -> UIColor {
        let v = min(1.5, max(0, volume))
        let lightness = v <= 1 ? 0.45 + 0.22 * v : 0.67 + 0.33 * (v - 1) / 0.5
        let chroma = v <= 1 ? 0.05 + 0.05 * v : 0.1 * (1 - (v - 1) / 0.5)
        return Theme.oklch(dark ? lightness : 1.12 - lightness, chroma, hue)
    }

    var symbol: String {
        switch self {
        case .bass: "hifispeaker.fill"
        case .drums: "metronome.fill"
        case .guitar: "guitars.fill"
        case .piano: "pianokeys"
        case .vocals: "music.mic"
        case .winds: "wind"
        case .other: "music.quarternote.3"
        case .acousticGuitar: "guitars"
        case .electricGuitar: "guitars.fill"
        case .keys: "pianokeys.inverse"
        case .strings: "tuningfork"
        case .mallets: "bell.fill"
        case .sitar: "music.note"
        case .effects: "sparkles"
        }
    }
}

/// Instruments, as the HUD's circles with a volume ring like its halo: a slide up or down sets the volume from 0 to
/// 150%, a tap mutes or plays, a double tap sets 100%, and a long press plays that instrument alone.
struct InstrumentsSection: View {
    @Environment(AppModel.self) private var model
    /// Run more accurate separation is a button at the right end of the row instead of an item of a menu behind the name.
    @Environment(\.accurateButton) private var accurateButton
    let ui: PlayerUI
    /// The question before the accurate separation starts, with the time that it takes.
    @State private var asking: AccurateQuestion?

    var body: some View {
        let player = model.player
        let changed = player.volumes.values.contains { abs($0 - 1) > 0.001 }
        let stems = player.shownStems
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
            // The Mac's rule for its halos: one row up to seven instruments, then two rows of at least six columns,
            // the second one centred under the first.
            StemRows(columns: stems.count > 7 ? max(6, (stems.count + 1) / 2) : max(1, stems.count)) {
                ForEach(stems) { stem in
                    StemCircle(stem: stem)
                }
            }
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
    @Environment(\.colorScheme) private var scheme
    let stem: Stem
    @State private var press: Press?
    @State private var hold: Task<Void, Never>?
    @State private var tappedAt: Date?

    private struct Press {
        var y: CGFloat
        var volume: Float
        var sliding = false
        var solo = false
    }

    var body: some View {
        let player = model.player
        let volume = player.volumes[stem] ?? 1
        // A changed instrument still plays as it was until its stem is separated, so a muted one keeps the look of one
        // that plays until it stops for real. The progress shows in the Instruments header.
        let waiting = abs(volume - 1) > 0.001 && player.instrumentsWaiting
        let muted = volume < 0.01 && !waiting
        let adjusting = press?.sliding == true
        let dark = scheme == .dark
        let arc = Color(stem.ring(volume: Double(volume), dark: dark))
        VStack(spacing: 3) {
            ZStack {
                // The glow sits under the volume ring, so the ring stays crisp, and moves with the orb.
                if !muted {
                    // The levels only run while the dock is open, since the closed dock keeps the circles out of sight.
                    LevelGlow(stem: stem, color: tone(dark: dark), volume: waiting && volume < 0.01 ? 1 : volume, live: player.isPlaying && model.dockOpen)
                        .frame(width: 35, height: 35)
                        .scaleEffect(adjusting ? 1.06 : 1)
                        .offset(y: adjusting ? -2 : 0)
                }
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(Theme.ink.opacity(0.1), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle()
                    .trim(from: 0, to: 0.75 * CGFloat(min(1.5, volume) / 1.5))
                    .stroke(muted ? Theme.failed.opacity(0.4) : arc, style: StrokeStyle(lineWidth: adjusting ? 4.5 : 3, lineCap: .round))
                    .rotationEffect(.degrees(135))
                    .animation(.snappy(duration: 0.15), value: volume)
                HundredTick()
                    .stroke(Theme.ink.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                disc(volume: waiting && volume < 0.01 ? 1 : volume, muted: muted, dark: dark)
                    .scaleEffect(adjusting ? 1.06 : 1)
                    .offset(y: adjusting ? -2 : 0)
            }
            .animation(.easeOut(duration: 0.15), value: muted)
            .padding(3)
            .frame(width: 48, height: 48)
            Text(name(volume: volume, muted: muted, adjusting: adjusting))
                .font(Theme.font(11, adjusting ? .heavy : .semibold))
                .monospacedDigit()
                .foregroundStyle(adjusting ? Theme.honeyText : muted ? Theme.muted.opacity(0.55) : Theme.ink)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: 48)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged(changed).onEnded(ended))
        .animation(.snappy(duration: 0.15), value: adjusting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stem.name)
        .accessibilityValue("\(Int((volume * 100).rounded()))%")
        .accessibilityIdentifier("stem-\(stem.name.lowercased())")
        .accessibilityAdjustableAction { direction in
            let step: Float = direction == .increment ? 0.1 : -0.1
            player.setVolume(volume + step, of: stem)
        }
    }

    private func name(volume: Float, muted: Bool, adjusting: Bool) -> String {
        if !muted, adjusting || abs(volume - 1) > 0.001 { return "\(Int((volume * 100).rounded()))%" }
        return stem.short
    }

    /// The orb's tone of the instrument, lit from inside while it plays.
    private func tone(dark: Bool) -> Color {
        let tone = dark ? stem.tone.dark : stem.tone.light
        return Color(Theme.oklch(tone.l, tone.c, tone.h))
    }

    /// An instrument that plays is a lit orb, dimmer the more it is turned down and brighter above 100%. One that is
    /// off is an unlit disc with red stripes.
    private func disc(volume: Float, muted: Bool, dark: Bool) -> some View {
        let glyph = Color(dark ? Theme.oklch(0.97, 0.015, stem.hue) : Theme.oklch(0.36, 0.07, stem.hue))
        return ZStack {
            if muted {
                Circle().fill(Theme.fill)
                Canvas { context, size in
                    var stripes = Path()
                    var x: CGFloat = -size.height
                    while x < size.width {
                        stripes.move(to: CGPoint(x: x, y: size.height))
                        stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                        x += 5.5
                    }
                    context.stroke(stripes, with: .color(Theme.failed.opacity(0.3)), lineWidth: 1.5)
                }
                .clipShape(.circle)
                Circle().strokeBorder(Theme.failed.opacity(0.28), lineWidth: 2)
            } else {
                Orb(color: tone(dark: dark), light: Double(volume), pressed: press != nil)
                    .animation(.snappy(duration: 0.15), value: volume)
            }
            Image(systemName: stem.symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(muted ? Theme.muted.opacity(0.5) : glyph)
        }
        .frame(width: 35, height: 35)
    }

    private func changed(_ value: DragGesture.Value) {
        let player = model.player
        if press == nil {
            press = Press(y: value.startLocation.y, volume: player.volumes[stem] ?? 1)
            hold?.cancel()
            hold = Task {
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, var current = press, !current.sliding else { return }
                current.solo = true
                press = current
                player.solo(stem)
                Haptics.flip()
            }
        }
        guard var current = press, !current.solo else { return }
        if !current.sliding {
            guard abs(value.translation.height) >= 8 else { return }
            current.sliding = true
            current.y = value.location.y
            hold?.cancel()
        }
        press = current
        // 150 points of travel for 100%, and a catch at 100% on the way through.
        var next = (max(0, min(1.5, current.volume + Float(current.y - value.location.y) / 150)) * 100).rounded() / 100
        if abs(next - 1) < 0.03 { next = 1 }
        let volume = player.volumes[stem] ?? 1
        guard abs(next - volume) > 0.001 else { return }
        let crossed = Int((volume * 20).rounded(.down)) != Int((next * 20).rounded(.down)) || next == 1
        player.setVolume(next, of: stem)
        if crossed { Haptics.tick() }
    }

    private func ended(_ value: DragGesture.Value) {
        hold?.cancel()
        let tapped = press.map { !$0.sliding && !$0.solo } ?? false
        press = nil
        guard tapped else { return }
        let player = model.player
        // A second tap within 350 ms sets the instrument back to 100% and playing. The first tap still mutes at once,
        // since waiting to tell the two apart would delay every tap.
        if let tappedAt, Date().timeIntervalSince(tappedAt) < 0.35 {
            self.tappedAt = nil
            player.setVolume(1, of: stem)
            Haptics.tick()
            return
        }
        tappedAt = Date()
        let volume = player.volumes[stem] ?? 1
        if volume < 0.01 {
            player.setVolume(1, of: stem)
        } else {
            // Every instrument muted plays nothing, so the last one stays on.
            let others = player.shownStems.filter { $0 != stem && (player.volumes[$0] ?? 1) > 0.01 }
            guard !others.isEmpty else { return }
            player.setVolume(0, of: stem)
        }
        Haptics.tick()
    }
}

/// The mark at 100% on the volume ring.
private struct HundredTick: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = rect.width / 2
        let angle = (135 + 270 / 1.5) * Double.pi / 180
        var path = Path()
        path.move(to: CGPoint(x: center.x + cos(angle) * (radius - 2.5), y: center.y + sin(angle) * (radius - 2.5)))
        path.addLine(to: CGPoint(x: center.x + cos(angle) * (radius + 2.5), y: center.y + sin(angle) * (radius + 2.5)))
        return path
    }
}

/// The glow of the instrument's orb, as bright as its volume. While the song plays, it breathes with the instrument's
/// live level.
private struct LevelGlow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.pageCovered) private var covered
    let stem: Stem
    let color: Color
    let volume: Float
    let live: Bool

    var body: some View {
        let live = live && !covered
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !live)) { _ in
            let level = live ? Double(model.player.engine.stemLevel(stem)) : 0.7
            // The palette doubles the glow of the other orbs.
            OrbGlow(color: color, light: Double(volume) * (0.5 + 0.7 * level), radius: 9, strength: 2)
        }
        .allowsHitTesting(false)
    }
}
