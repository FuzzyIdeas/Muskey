import SwiftUI

/// The row of controls under the title on the TV, which the focus reaches from the record and the waveform: the songs,
/// the lyrics, the vocals, the loop, and Key, Tempo and Instruments, which each open their row in its place until
/// Back. Every control is the iPhone's, drawn larger (`TVControl`).
struct TVControlStrip: View {
    @Environment(TVPlayer.self) private var player
    let remote: TVRemoteState
    var focus: FocusState<TVFocus?>.Binding
    let open: (TVSection) -> Void
    /// The song's title and artist, in the middle of the row while the lyrics are enlarged, between smaller controls.
    var names: AnyView?

    var body: some View {
        ZStack {
            switch remote.section {
            case nil: controls.transition(.opacity)
            case .key: TVKeyRow(remote: remote, focus: focus).transition(.opacity)
            case .tempo: tempoRow.transition(.opacity)
            case .timing: timingRow.transition(.opacity)
            case .instruments: instrumentsRow.transition(.opacity)
            }
        }
        .padding(.horizontal, names == nil ? 44 : 30)
        .padding(.vertical, names == nil ? 20 : 12)
        .faceGlass(.regular, in: Capsule())
        .focusSection()
        .animation(.snappy(duration: 0.25), value: remote.section)
    }

    // MARK: Row of controls

    private var controls: some View {
        let changes = player.changes
        let instrumentsChanged = changes.instrumentsChanged
        let recording = player.playsRecording
        let compact = names != nil
        let judges = player.playedPreset != nil
        // With Like, Dislike and Timing, the row only fits the screen with less space between its controls.
        let crowded = judges && player.showsLyrics && !compact
        let gap: CGFloat = compact || crowded ? 10 : 24
        return HStack(spacing: compact ? 16 : crowded ? 20 : 30) {
            control(.previous, "Previous song", action: { player.previousSong(restart: true) }) {
                RoundGlyph(systemImage: "backward.end")
            }
            control(.next, "Next song", action: { player.nextSong() }) {
                RoundGlyph(systemImage: "forward.end")
            }
            .disabled(!player.songsAround.hasNext)
            // Under the enlarged lyrics, Dislike and Like take the places of Shuffle and Loop, so each side of the title keeps
            // as many controls.
            if !compact || !judges {
                TVShuffleControl()
                    .focused(focus, equals: .shuffle)
            }
            if judges { judge(.excluded) }
            if judges, !compact { judge(.liked) }
            Spacer().frame(width: gap)
            // A recording has no lyrics, and the Mac separates no instruments from one.
            if !recording {
                control(.lyrics, "Lyrics", action: player.toggleLyrics) {
                    RoundGlyph(systemImage: "quote.bubble", lit: player.lyricsShown)
                }
                // A click up or down moves the lines a quarter of a second later or earlier here too.
                if player.showsLyrics {
                    control(.timing, "Timing", plate: .rounded(30), inset: -4, action: { open(.timing) }) {
                        TVTimingFace(shift: player.lyricsShift)
                    }
                }
                control(.vocals, "Vocals", action: player.toggleVocals) {
                    VocalsFace(off: player.vocalsOff, lit: player.vocalsOff && !player.instrumentsWaiting && !player.stemsFailed,
                               failed: player.stemsFailed, progress: player.separating)
                }
            }
            // The title and the artist in their own place, with as many controls on each side.
            if let names {
                names
                    .frame(width: Self.namesWidth)
                    .padding(.horizontal, 14)
            }
            if compact, judges {
                judge(.liked)
            } else {
                control(.loop, "Loop", action: player.pressLoop) {
                    LoopFace(on: changes.loopRange != nil, started: player.loopStart != nil)
                }
            }
            Spacer().frame(width: gap)
            // A click up or down changes the key a semitone and the tempo 5 BPM here too, and Key and Tempo open their
            // rows with their locks.
            TVKeyControl(caption: "Key", showsLock: true, shakes: remote.keyShakes) { open(.key) }
                .focused(focus, equals: .key)
            control(.tempo, "Tempo", plate: .rounded(30), action: { open(.tempo) }) {
                // Red while Lock tempo is on, as Key is while Lock key is on.
                TempoValueFace(speed: changes.speed, bpm: player.song?.bpm, lit: true, locked: player.locks.tempo)
                    .frame(width: 104, height: 48)
                    .modifier(TVStepArrows(atTop: changes.speed >= 1.5 - 0.001, atBottom: changes.speed <= 0.5 + 0.001))
            }
            if !recording {
                control(.instruments, "Instruments", action: { open(.instruments) }) {
                    RoundGlyph(systemImage: "slider.vertical.3", lit: instrumentsChanged, locked: player.locks.instruments)
                }
            }
        }
        .disabled(player.song == nil)
        .environment(\.tvControlScale, compact ? Self.compactScale : TVControlStyle.scale)
        // An album or an iPhone took over while Like or Dislike was focused: the focus goes to the control beside their place.
        .onChange(of: judges) { _, shown in
            guard !shown, remote.focus == .like || remote.focus == .dislike else { return }
            Task { @MainActor in
                // Shuffle and Loop are on the screen before the focus moves to one of them.
                try? await Task.sleep(for: .milliseconds(60))
                focus.wrappedValue = player.songsAround.canShuffle ? .shuffle : .loop
            }
        }
    }

    /// Like or Dislike for the song that plays in a preset, filled once it was pressed.
    private func judge(_ kind: SongPreset.Verdict.Kind) -> some View {
        let on = player.verdict == kind, name = kind == .liked ? "Like" : "Dislike"
        return control(kind == .liked ? .like : .dislike, name, action: { player.judge(kind) }) {
            RoundGlyph(systemImage: (kind == .liked ? "hand.thumbsup" : "hand.thumbsdown") + (on ? ".fill" : ""), tinted: on)
        }
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The controls' size while the lyrics are enlarged, and the room of the title between them.
    static let compactScale: CGFloat = 1.66
    static let namesWidth: CGFloat = 600

    // MARK: Tempo

    /// The iPhone's Tempo capsule, with steps of 1% and 5% on each side of the BPM, and Lock tempo. A click up or down
    /// on the BPM steps it by 1%, and a click on a changed tempo sets it back to the song's.
    private var tempoRow: some View {
        let speed = player.changes.speed
        let changed = abs(speed - 1) > 0.001
        return HStack(spacing: 34) {
            SectionLabel(text: "Tempo").magnified()
            TempoRow(scale: TVControlStyle.scale) {
                step(-5, "5% slower")
                step(-1, "1% slower")
                control(.tempoValue, changed ? "Reset tempo" : "Tempo", plate: .rounded(30), inset: -4, action: { if changed { player.setSpeed(1) } }) {
                    TempoValueFace(speed: speed, bpm: player.song?.bpm)
                }
                step(1, "1% faster")
                step(5, "5% faster")
            }
            .frame(width: 330 * TVControlStyle.scale)
            // Always in the row, and dimmed until the tempo changed, so the row keeps its width while the tempo passes
            // through the song's own.
            control(.lockTempo, nil, plate: .capsule, action: player.toggleKeepTempo) {
                LockLabel(title: "Lock tempo", isOn: player.locks.tempo)
            }
            .disabled(!changed && !player.locks.tempo)
        }
    }

    private func step(_ percent: Int, _ caption: String) -> some View {
        let speed = player.changes.speed
        let disabled = percent < 0 ? speed <= 0.5 + 0.001 : speed >= 1.5 - 0.001
        return control(.tempoStep(percent), caption, plate: .rounded(30), inset: -4, action: { player.setSpeed(speed + Double(percent) / 100) }) {
            TempoStepFace(percent: percent)
        }
        .disabled(disabled)
    }

    // MARK: Timing

    /// The seconds that the lyrics are moved by, between Earlier and Later. A click on a changed timing sets the lines back
    /// to their own times.
    private var timingRow: some View {
        let shift = player.lyricsShift
        return HStack(spacing: 34) {
            SectionLabel(text: "Timing").magnified()
            control(.earlier, "Earlier", action: { player.moveLyrics(by: -LyricsShift.step) }) {
                SingGlyph(systemImage: "minus", enabled: shift > -LyricsShift.limit)
            }
            control(.timingValue, shift != 0 ? "Reset timing" : "Timing", plate: .rounded(30), action: { player.setLyricsShift(0) }) {
                TVTimingFace(shift: shift)
            }
            control(.later, "Later", action: { player.moveLyrics(by: LyricsShift.step) }) {
                SingGlyph(systemImage: "plus", enabled: shift < LyricsShift.limit)
            }
        }
    }

    // MARK: Instruments

    /// The iPhone's instrument circles: a click mutes or plays one, and a click or a swipe up or down changes its volume.
    /// Play all and Lock instruments follow them once an instrument changed.
    private var instrumentsRow: some View {
        let changed = player.changes.instrumentsChanged
        return HStack(spacing: 30) {
            SectionLabel(text: "Instruments").magnified()
            ForEach(player.shownStems) { stem in
                let focused = focus.wrappedValue == .stem(stem)
                control(.stem(stem), nil, plate: .rounded(30), inset: -10, action: { player.toggleMute(stem) }) {
                    StemCircleFace(stem: stem, volume: player.volume(of: stem), waiting: player.instrumentsWaiting,
                                   adjusting: focused && remote.sliding) { color, volume in
                        StemGlow(color: color, volume: volume, live: player.playing) { player.stemLevel(stem) }
                    }
                }
                .accessibilityLabel(stem.name)
                .accessibilityValue("\(Int((player.volume(of: stem) * 100).rounded()))%")
            }
            if changed {
                control(.playAll, "Play all instruments", action: player.playAllInstruments) {
                    ResetGlyph()
                }
            }
            if changed || player.locks.instruments {
                control(.lockInstruments, nil, plate: .capsule, action: player.toggleKeepInstruments) {
                    LockLabel(title: "Lock instruments", isOn: player.locks.instruments)
                }
            }
        }
    }

    // MARK: Pieces

    private func control(_ target: TVFocus, _ caption: String?, plate: TVControlStyle.Plate = .circle, inset: CGFloat = -14,
                         action: @escaping () -> Void, @ViewBuilder face: () -> some View) -> some View {
        TVControl(caption: caption, plate: plate, inset: inset, action: action, face: face)
            .focused(focus, equals: target)
    }
}

/// The seconds that the lyrics are moved by, with arrows above and below them while the control is focused.
private struct TVTimingFace: View {
    let shift: Double

    var body: some View {
        Text(LyricsShift.label(shift))
            .font(Theme.font(17, .heavy))
            .monospacedDigit()
            .foregroundStyle(shift == 0 ? Theme.muted : Theme.ink)
            .contentTransition(.numericText(value: shift))
            .frame(width: 84, height: 48)
            .modifier(TVStepArrows(atTop: shift >= LyricsShift.limit, atBottom: shift <= -LyricsShift.limit))
            .animation(.snappy(duration: 0.2), value: shift)
    }
}

/// Shuffle: a click plays a smart-shuffled song of the album at once and lights the button for 3 seconds, and a honey
/// glyph shows after that while the songs play in the shuffled order. Each click shuffles again. A hold or a double
/// click puts the album's own order back, so a click waits a moment for a second one.
private struct TVShuffleControl: View {
    @Environment(TVPlayer.self) private var player
    @State private var lit = false
    @State private var unlight: Task<Void, Never>?
    /// The click that waits to see whether a second one makes it a double click.
    @State private var pending: Task<Void, Never>?
    /// The press was held, so its end doesn't click.
    @State private var held = false

    static let doubleClick = 0.3
    static let litFor = 3.0

    var body: some View {
        let around = player.songsAround
        TVControl(caption: "Shuffle", action: clicked) {
            RoundGlyph(systemImage: "shuffle", lit: lit, tinted: around.shuffled)
                .animation(.easeInOut(duration: 0.3), value: lit)
        }
        .disabled(!around.canShuffle && !around.shuffled)
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
            held = true
            inOrder()
        })
    }

    private func clicked() {
        if held {
            held = false
            return
        }
        if pending != nil {
            inOrder()
            return
        }
        pending = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.doubleClick))
            guard !Task.isCancelled else { return }
            pending = nil
            guard player.shuffle() else { return }
            lit = true
            unlight?.cancel()
            unlight = Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.litFor))
                if !Task.isCancelled { lit = false }
            }
        }
    }

    private func inOrder() {
        pending?.cancel()
        pending = nil
        unlight?.cancel()
        lit = false
        player.playInOrder()
    }
}
