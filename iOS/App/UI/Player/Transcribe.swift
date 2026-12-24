import os
import SwiftUI

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Notes")

/// Transcribe, at the bottom of the open dock: a staff (or a tab for guitar and bass) behind the label, whose notes light
/// up as the transcription passes them. It writes the notes of the one instrument that plays alone, so with several
/// playing it waits for a long press on one. While the instrument is still being separated it waits for it, and when
/// something it needs is missing, a red pill on the button says what, with the button that gets it. While it works, a
/// line names the device that does the work, and whether Muskey has to stay open for it. Notes that were transcribed
/// already for the instrument and the loop keep the button lit, and a tap opens them.
struct TranscribeButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let ui: PlayerUI
    @State private var wordsWidth: CGFloat = 0

    /// The instrument that Transcribe writes: the only one that plays, since its stem is already separated. Drums have
    /// no notes.
    private var target: Stem? { Stem.transcribeTarget(volumes: model.player.volumes, shown: model.player.shownStems) }

    /// The notes of the instrument and the part that Transcribe would write, when they were transcribed already.
    private func transcribed(_ target: Stem?, loop: ClosedRange<TimeInterval>?) -> [Note]? {
        guard let target else { return nil }
        return ui.transcriptions[TranscriptionKey(stem: target, range: loop)]
    }

    var body: some View {
        let target = target
        let loop = model.player.loop
        let state = ui.transcribe
        let tab = target.map { NotesView.preferred(for: $0) == .tab } ?? false
        let finished = state == .idle ? transcribed(target, loop: loop) : nil
        let place = place(state: state)
        let keepOpen = place == .here && !continues(state: state)
        ZStack(alignment: .topTrailing) {
            if case let .failed(failure) = state {
                failed(failure, tab: tab)
            } else {
                Button { tapped(target: target, finished: finished) } label: {
                    ZStack {
                        // While it waits for the stems or the model, the notes light in a sweep, as before the first progress.
                        TranscribeArt(tab: tab, state: state.busy && !isWorking(state) ? .working(0) : state, dark: scheme == .dark, lit: finished != nil, words: wordsWidth)
                        VStack(spacing: 2) {
                            HStack(spacing: 7) {
                                Text(label(target: target, looped: loop != nil, state: state, finished: finished != nil))
                                    .font(Theme.font(17, .heavy))
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                                if finished != nil {
                                    Pill(text: "Transcribed", tint: Theme.sageTint, textColor: Theme.sageText)
                                        .accessibilityIdentifier("transcribeDone")
                                }
                            }
                            if state.busy, let place {
                                placeLine(place, keepOpen: keepOpen)
                            } else if let sub = subtitle(target: target, state: state) {
                                Text(sub)
                                    .font(Theme.font(12.5, .semibold))
                                    .foregroundStyle(Theme.muted.opacity(0.85))
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { wordsWidth = $0 }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    }
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(Theme.fill, in: .rect(cornerRadius: 18, style: .continuous))
                    .clipShape(.rect(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(PressStyle())
                .disabled(target == nil && !state.busy)
                .opacity(target != nil || state.busy ? 1 : 0.5)
                .accessibilityLabel(label(target: target, looped: loop != nil, state: state, finished: finished != nil))
                .accessibilityValue([finished != nil ? "Transcribed" : nil, PlayerTestHooks.computeValue].compactMap(\.self).joined(separator: ", "))
                .accessibilityHint(hint(target: target, state: state, place: place, keepOpen: keepOpen))
                .accessibilityIdentifier("transcribe")
            }

            if case .failed = state {
                Button {
                    ui.transcribe = .idle
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 20, height: 20)
                        .background(Theme.card, in: .circle)
                        .overlay(Circle().strokeBorder(Theme.cardLine, lineWidth: 1))
                        .padding(12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: 12, y: -12)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("transcribeDismiss")
            }
        }
        .animation(.snappy(duration: 0.2), value: state)
        .animation(.snappy(duration: 0.2), value: finished != nil)
    }

    /// The device that does the step that runs: the one that separates while Transcribe waits for the stems, and the
    /// one that transcribes after.
    private func place(state: TranscribeState) -> WorkPlace? {
        switch state {
        case .separating: model.stemsPlace ?? ui.transcribePlace
        case .working: ui.transcribePlace
        // The model downloads to this device wherever the notes are transcribed after.
        case .downloading, .idle, .failed: nil
        }
    }

    /// The step goes on while Muskey is in the background (BackgroundWork).
    private func continues(state: TranscribeState) -> Bool {
        if case .separating = state, model.stemsPlace == .here { return model.background.continues(model.stemsJob) }
        return model.background.continues(ui.transcribeJob)
    }

    /// `[iphone] iPhone · tap to stop`, or `keep Muskey open` when the work stops once Muskey leaves the screen.
    private func placeLine(_ place: WorkPlace, keepOpen: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: place.symbol)
                .font(.system(size: 10.5, weight: .semibold))
            Text(place.name)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("·")
            Text(keepOpen ? "keep Muskey open" : "tap to stop")
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier(keepOpen ? "transcribeKeepOpen" : "transcribeStop")
        }
        .font(Theme.font(12.5, .semibold))
        .foregroundStyle(Theme.muted.opacity(0.85))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("transcribePlace")
    }

    /// The button after a failure: the staff faded, the reason in a red pill and the button that recovers from it.
    private func failed(_ failure: TranscribeFailure, tab: Bool) -> some View {
        ZStack {
            TranscribeArt(tab: tab, state: .idle, dark: scheme == .dark)
                .opacity(0.25)
            HStack(spacing: 8) {
                Pill(text: failure.text, tint: Theme.redTint, textColor: Theme.redText)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("transcribeFailure")
                if let action = failure.action {
                    SongsCapsuleButton(title: action, systemImage: failure == .modelMissing ? "arrow.down" : nil,
                                       tint: Theme.honeyTint, textColor: Theme.honeyText) { recover(failure) }
                        .accessibilityIdentifier("transcribeRecover")
                }
            }
            .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(Theme.fill, in: .rect(cornerRadius: 18, style: .continuous))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transcribe")
    }

    private func isWorking(_ state: TranscribeState) -> Bool {
        if case .working = state { return true }
        return false
    }

    private func label(target: Stem?, looped: Bool, state: TranscribeState, finished: Bool) -> String {
        switch state {
        case let .working(progress):
            return progress > 0 ? "\(Int((progress * 100).rounded()))%" : "Transcribing \((target?.name ?? "").lowercased())"
        case let .separating(progress):
            return "Separating \(Int((progress * 100).rounded()))%"
        case let .downloading(progress):
            return "Downloading \(Int((progress * 100).rounded()))%"
        case let .failed(failure):
            return failure.text
        case .idle:
            if finished, let target { return looped ? "\(target.name) notes in loop" : "\(target.name) notes" }
            let what = target.map { "Transcribe \($0.name.lowercased())" } ?? "Transcribe"
            guard looped else { return what }
            return target == nil ? "Transcribe loop" : "\(what) in loop"
        }
    }

    private func subtitle(target: Stem?, state: TranscribeState) -> String? {
        switch state {
        case .working, .separating, .downloading: "tap to stop"
        case .failed: nil
        case .idle: target == nil ? "long press an instrument to transcribe" : nil
        }
    }

    private func hint(target: Stem?, state: TranscribeState, place: WorkPlace?, keepOpen: Bool) -> String {
        guard state.busy, let place else { return subtitle(target: target, state: state) ?? "" }
        return "\(place.name), \(keepOpen ? "keep Muskey open" : "tap to stop")"
    }

    private func tapped(target: Stem?, finished: [Note]?) {
        if ui.transcribe.busy {
            ui.transcribeTask?.cancel()
            ui.transcribeTask = nil
            endJob()
            ui.transcribe = .idle
            Haptics.tick()
            return
        }
        guard let target else {
            ui.transcribe = .idle
            return
        }
        if let finished { return open(finished, of: target) }
        start(target)
    }

    /// The notes take the record's place, as when the transcription ends.
    private func open(_ notes: [Note], of stem: Stem) {
        withAnimation(.snappy(duration: 0.3)) { ui.notes = NotesSheet(stem: stem, notes: notes) }
        model.dockOpen = false
        Haptics.flip()
    }

    private func recover(_ failure: TranscribeFailure) {
        Haptics.tap()
        switch failure {
        case .modelMissing, .downloadFailed:
            download(then: target)
        case .notSeparated:
            model.player.separateStems()
            if let target { start(target) } else { ui.transcribe = .idle }
        case .notCopied, .unreadable, .macUnreachable, .memory, .failed:
            if let target { start(target) } else { ui.transcribe = .idle }
        }
    }

    private func endJob() {
        model.background.end(ui.transcribeJob)
        ui.transcribeJob = nil
        ui.transcribePlace = nil
    }

    private func start(_ stem: Stem) {
        let player = model.player
        guard let song = player.song else { return }
        // A song of a Mac's folders has no file on the iPhone while it plays on the Mac or streams ahead of its copy: a
        // Mac that has it transcribes it. A song of another app on the Mac has no file anywhere.
        let audio = model.fileOnPhone(of: song)
        if audio == nil {
            guard case .mac = song.source, model.macLink?.macs.isEmpty == false else { return fail(.notCopied, stem: stem) }
        }
        guard let transcriber = model.notes else { return fail(.failed, stem: stem, error: TranscriptionError(message: "no transcriber")) }
        let range = player.loop
        let ui = ui
        let model = model
        endJob()
        ui.transcribe = .working(0)
        Haptics.tap()
        ui.transcribeTask = Task { @MainActor in
            @MainActor func show(_ notes: [Note]) {
                guard !Task.isCancelled, model.player.song?.id == song.id else { return }
                ui.transcribeTask = nil
                endJob()
                ui.transcribe = .idle
                ui.transcriptions[TranscriptionKey(stem: stem, range: range)] = notes
                open(notes, of: stem)
            }
            // A paired Mac transcribes the notes when it gives them sooner, with its progress across the upload, the
            // separation and the transcription. When it fails, the iPhone transcribes them.
            let fromMac = await model.notesFromMac(song, stem: stem, range: range, audio: audio, placed: { mac in
                if ui.transcribe.busy { ui.transcribePlace = .mac(mac) }
            }, progress: { progress in
                if ui.transcribe.busy { ui.transcribe = .working(progress) }
            })
            if case let .done(notes) = fromMac { return show(notes) }
            guard !Task.isCancelled else { return }
            // Without a file the iPhone can't hear the song, unless the copy arrived while the Mac worked.
            guard let audio = audio ?? model.fileOnPhone(of: song) else {
                guard model.player.song?.id == song.id else { return }
                return fail(Self.failureWithoutFile(fromMac), stem: stem)
            }
            if ui.transcribe.busy { ui.transcribe = .working(0) }
            // The iPhone transcribes: a continued processing task keeps it going in the background where iOS gives one.
            ui.transcribePlace = .here
            let notesStep = "\(stem.name) notes"
            let job = model.background.begin(.notes, key: song.id, song: song.title, step: notesStep)
            ui.transcribeJob = job
            // While Transcribe waits, the iPhone separates the loop and the seconds around it before the rest of the song.
            let wanted = range.map(LiveNotesTranscriber.withContext)
            if let wanted { StemsLookup.separateFirst(wanted, of: audio) }
            defer {
                model.background.end(job)
                if ui.transcribeJob === job { ui.transcribeJob = nil }
                if let wanted { StemsLookup.forgetFirst(wanted, of: audio) }
            }
            // With a separation first, it takes the first half of the job's progress.
            var separated = false
            var askedForStems = false
            var stalled = 0
            var retriedInFront = false
            while !Task.isCancelled {
                do {
                    let notes = try await transcriber.transcribe(audio, stem: stem, range: range) { progress in
                        Task { @MainActor in
                            if ui.transcribe.busy { ui.transcribe = .working(progress) }
                            model.background.update(job, step: notesStep, progress: separated ? 0.5 + progress / 2 : progress)
                        }
                    }
                    return show(notes)
                } catch NotesError.notSeparated {
                    // The instrument isn't separated for what Transcribe hears yet: wait while the separation runs (a loop
                    // is heard as soon as its part is there), and start it when nothing asked for it.
                    guard !Task.isCancelled, model.player.song?.id == song.id else { return }
                    separated = true
                    switch model.player.stemsState {
                    case let .separating(progress):
                        stalled = 0
                        // A loop shows how far the iPhone got with the loop, which it separates first.
                        let shown = wanted.flatMap { StemsLookup.share(of: audio, covering: $0) } ?? progress
                        ui.transcribe = .separating(shown)
                        model.background.update(job, step: "Separating instruments", progress: shown / 2)
                    case .none where !askedForStems:
                        askedForStems = true
                        model.player.separateStems()
                        ui.transcribe = .separating(0)
                        model.background.update(job, step: "Separating instruments", progress: 0)
                    case .failed:
                        return fail(.notSeparated, stem: stem, error: NotesError.notSeparated)
                    case .none, .ready:
                        // Finished stems are found within a moment of the separation's end, so ten tries are enough.
                        stalled += 1
                        if stalled > 10 { return fail(.notSeparated, stem: stem, error: NotesError.notSeparated) }
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                } catch {
                    guard !Task.isCancelled else { return }
                    // An error in the background, where iOS refuses what the app may do in front: the transcription
                    // starts again once Muskey is in front, from where the stems are.
                    if SeparationLimits.background, !retriedInFront {
                        retriedInFront = true
                        log.notice("transcribe \(stem.name, privacy: .public): \(String(describing: error), privacy: .public) in the background, again once in front")
                        while SeparationLimits.background, !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(500))
                        }
                        continue
                    }
                    return fail(Self.failure(for: error), stem: stem, error: error)
                }
            }
        }
    }

    /// Downloads the Notes model with its progress on the button, then transcribes.
    private func download(then stem: Stem?) {
        guard let store = model.models else { return }
        let ui = ui
        ui.transcribePlace = .here
        ui.transcribe = .downloading(store.downloading[.notes] ?? 0)
        ui.transcribeTask = Task { @MainActor in
            let watch = Task { @MainActor in
                while !Task.isCancelled {
                    if let progress = store.downloading[.notes], ui.transcribe.busy { ui.transcribe = .downloading(progress) }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer { watch.cancel() }
            do {
                try await store.download(.notes)
            } catch {
                guard !Task.isCancelled else { return }
                return fail(.downloadFailed, stem: stem, error: error)
            }
            guard !Task.isCancelled else { return }
            if let stem { start(stem) } else {
                ui.transcribeTask = nil
                ui.transcribePlace = nil
                ui.transcribe = .idle
            }
        }
    }

    private func fail(_ failure: TranscribeFailure, stem: Stem?, error: Error? = nil) {
        // A missing Notes model is asked about first, instead of a failure.
        if failure == .modelMissing, model.models != nil {
            ui.transcribeTask = nil
            endJob()
            ui.transcribe = .idle
            model.modelRequest = ModelRequest(kind: .notes, accept: { download(then: stem) }, decline: {})
            return
        }
        let what = stem?.name ?? "song"
        let detail = error.map { String(describing: $0) } ?? "nothing thrown"
        log.error("transcribe \(what, privacy: .public): \(failure.text, privacy: .public) (\(detail, privacy: .public))")
        ui.transcribeTask = nil
        endJob()
        ui.transcribe = .failed(failure)
        Haptics.tick()
    }

    /// The pill for a song that has no file on the iPhone: Retry after a Mac failed or stopped answering, and the wait
    /// for the copy when no Mac could transcribe it.
    static func failureWithoutFile(_ work: MacWork<[Note]>) -> TranscribeFailure {
        switch work {
        case .unreachable: .macUnreachable
        case .failed: .failed
        case .notTaken, .done: .notCopied
        }
    }

    /// The pill for an error: one of the known reasons, or Transcribe failed. The error's own text only goes to the log,
    /// since a framework's text (Core ML's "Unable to compute the prediction using a neural network model") says
    /// nothing that helps on the button.
    static func failure(for error: Error) -> TranscribeFailure {
        switch error {
        case NotesError.modelMissing: return .modelMissing
        case NotesError.notSeparated: return .notSeparated
        case let error as TranscriptionError where error.message.hasPrefix("The song can't be decoded"): return .unreadable
        default:
            let error = error as NSError
            if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOMEM) { return .memory }
            if error.localizedDescription.localizedCaseInsensitiveContains("memory") { return .memory }
            return .failed
        }
    }
}

/// The made-up notes on the button, lit as the transcription passes them, with a glow that fades behind the front.
private struct TranscribeArt: View {
    let tab: Bool
    let state: TranscribeState
    let dark: Bool
    /// Every note lit and still, without the progress tint: the notes are transcribed.
    var lit = false
    /// The width of the words in the middle, where the staff and its notes are left out: a lit note is as dark as the words.
    var words: CGFloat = 0
    @State private var clock = ArtClock()

    private struct ArtNote {
        var x: Double
        var place: Int
        var string: Int
        var fret: Int
    }

    /// The same seeded notes as the web remote's button.
    private static let notes: [ArtNote] = {
        var seed: UInt64 = 7
        func next() -> Double {
            seed = (seed &* 1_103_515_245 &+ 12345) % 2_147_483_648
            return Double(seed) / 2_147_483_648
        }
        return (0 ..< 30).map { i in
            let x = (Double(i) + 0.5 + (next() - 0.5) * 0.4) / 30
            let place = Int(next() * 9)
            let string = Int(next() * 6)
            let fret = Int(next() * 13)
            return ArtNote(x: x, place: place, string: string, fret: fret)
        }
    }()

    var body: some View {
        let working = if case .working = state { true } else { false }
        TimelineView(.animation(paused: !working)) { timeline in
            Canvas { context, size in
                draw(in: &context, size: size, at: timeline.date)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, at date: Date) {
        let edge: CGFloat = 18
        let span = size.width - 2 * edge
        var progress: Double?
        if case let .working(value) = state { progress = value }
        let unknown = progress.map { $0 <= 0 } ?? false
        let sweep = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.6) / 2.6
        // The transcription reports its progress every few seconds, so the front glides between the reports instead of
        // jumping to each one.
        let shown = progress.flatMap { $0 > 0 ? clock.front(reported: $0, at: date) : nil }
        if progress == nil { clock.reset() } else if unknown { clock.wait(at: date) }
        let front: CGFloat = shown.map { edge + CGFloat($0) * span } ?? -1
        let tint = dark ? (l: 0.66, c: 0.13, h: 74.0) : (l: 0.74, c: 0.13, h: 74.0)
        if unknown {
            let x = edge + CGFloat(sweep) * span
            context.fill(Path(CGRect(x: x - 90, y: 0, width: 90, height: size.height)),
                         with: .linearGradient(Gradient(colors: [.clear, Color(Theme.oklch(tint.l, tint.c, tint.h, 0.2))]),
                                               startPoint: CGPoint(x: x - 90, y: 0), endPoint: CGPoint(x: x, y: 0)))
        } else if shown != nil {
            // The fill brightens towards a soft front, like the light of the line on the Mac's notes.
            let soft: CGFloat = 26
            context.fill(Path(CGRect(x: 0, y: 0, width: front + soft, height: size.height)),
                         with: .linearGradient(Gradient(stops: [
                             .init(color: Color(Theme.oklch(tint.l, tint.c, tint.h, 0.18)), location: 0),
                             .init(color: Color(Theme.oklch(tint.l, tint.c, tint.h, 0.2)), location: max(0, (front - soft * 2) / (front + soft))),
                             .init(color: Color(Theme.oklch(tint.l, tint.c, tint.h, 0.3)), location: max(0.001, front / (front + soft))),
                             .init(color: Color(Theme.oklch(tint.l, tint.c, tint.h, 0)), location: 1),
                         ]), startPoint: .zero, endPoint: CGPoint(x: front + soft, y: 0)))
        }

        let lines = tab ? 6 : 5
        let gap = min(tab ? 7 : 8, (size.height - 14) / CGFloat(lines - 1))
        let top = (size.height - gap * CGFloat(lines - 1)) / 2
        var staff = Path()
        for line in 0 ..< lines {
            let y = (top + CGFloat(line) * gap).rounded() + 0.5
            staff.move(to: CGPoint(x: edge, y: y))
            staff.addLine(to: CGPoint(x: size.width - edge, y: y))
        }
        /// A note under the words, or too close to them.
        func covered(_ x: CGFloat) -> Bool { words > 0 && abs(x - size.width / 2) < words / 2 + 5 + gap * 0.7 }
        // The numbers open gaps in the staff's own layer, so the progress tint and the glows under them stay whole.
        context.drawLayer { layer in
            layer.stroke(staff, with: .color(Theme.ink.opacity(0.12)), lineWidth: 1)
            layer.blendMode = .destinationOut
            if words > 0 {
                let fade: CGFloat = 14, width = words + 8 + 2 * fade, left = (size.width - width) / 2
                layer.fill(Path(CGRect(x: left, y: 0, width: width, height: size.height)),
                           with: .linearGradient(Gradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: fade / width),
                                                                  .init(color: .black, location: 1 - fade / width), .init(color: .clear, location: 1)]),
                                                 startPoint: CGPoint(x: left, y: 0), endPoint: CGPoint(x: left + width, y: 0)))
            }
            guard tab else { return }
            for note in Self.notes {
                let x = edge + 6 + CGFloat(note.x) * (span - 12)
                if covered(x) { continue }
                let y = top + CGFloat(note.string) * gap
                let textSize = layer.resolve(Text("\(note.fret)").font(Theme.font(gap * 1.35, .bold))).measure(in: size)
                layer.fill(Path(CGRect(x: x - textSize.width / 2 - 1.5, y: y - gap * 0.45, width: textSize.width + 3, height: gap * 0.9)), with: .color(.black))
            }
        }

        let accent = dark ? (l: 0.76, c: 0.18, h: 62.0) : (l: 0.58, c: 0.24, h: 16.0)
        let hot = dark ? (l: 0.86, c: 0.18, h: 76.0) : (l: 0.6, c: 0.26, h: 20.0)
        let glow = dark ? (l: 0.78, c: 0.19, h: 60.0) : (l: 0.7, c: 0.2, h: 16.0)
        var halos = context
        if dark { halos.blendMode = .plusLighter }
        for (index, note) in Self.notes.enumerated() {
            let x = edge + 6 + CGFloat(note.x) * (span - 12)
            if covered(x) { continue }
            let y = tab ? top + CGFloat(note.string) * gap : top + gap * 4 - CGFloat(note.place) * gap / 2
            let reached = self.lit || unknown || (shown != nil && x <= front)
            // Like phosphor on the Mac's notes: a note barely stirs as the front comes close, flashes a little past full
            // brightness when the front touches it, and keeps an afterglow that fades over about a second. With no
            // progress known, a sweep lights each note in turn.
            var level = 0.0
            if self.lit {
                // A faint, steady glow behind each note.
                level = 0.3
            } else if unknown {
                let behind = ((sweep - Double((x - edge) / span) + 1).truncatingRemainder(dividingBy: 1)) * 2.6
                level = Self.phosphor(age: behind)
            } else if reached {
                level = Self.phosphor(age: date.timeIntervalSince(clock.touch(index, at: date)))
            } else if shown != nil, x - front < 30 {
                level = 0.16 * pow(1 - Double(x - front) / 30, 3)
            }
            if level > 0.02 {
                let radius = gap * 2.4
                let alpha = (dark ? 0.34 : 0.3) * min(1.35, level)
                halos.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                           with: .radialGradient(Gradient(stops: [
                               .init(color: Color(Theme.oklch(glow.l, glow.c, glow.h, min(1, alpha * 1.8))), location: 0),
                               .init(color: Color(Theme.oklch(glow.l, glow.c, glow.h, alpha * 0.9)), location: 0.22),
                               .init(color: Color(Theme.oklch(glow.l, glow.c, glow.h, alpha * 0.35)), location: 0.55),
                               .init(color: Color(Theme.oklch(glow.l, glow.c, glow.h, 0)), location: 1),
                           ]), center: CGPoint(x: x, y: y), startRadius: 0, endRadius: radius))
            }
            // A passed note stays in the accent, and turns towards the hot colour while it flashes.
            let heat = min(1, level) * (dark ? 0.6 : 0.4)
            let lit = Color(Theme.oklch(accent.l + (hot.l - accent.l) * heat, accent.c + (hot.c - accent.c) * heat, accent.h + (hot.h - accent.h) * heat))
            let color: Color = unknown ? lit.opacity(min(1, 0.2 + level))
                : reached ? lit
                : level > 0 ? Theme.ink.opacity(0.2).mix(with: lit, by: min(1, level * 3))
                : Theme.ink.opacity(0.2)
            if tab {
                let text = context.resolve(Text("\(note.fret)").font(Theme.font(gap * 1.35, .bold)).foregroundStyle(color))
                context.draw(text, at: CGPoint(x: x, y: y + 0.5))
            } else {
                var head = Path(ellipseIn: CGRect(x: -gap * 0.62, y: -gap * 0.44, width: gap * 1.24, height: gap * 0.88))
                head = head.applying(CGAffineTransform(rotationAngle: -0.35).concatenating(CGAffineTransform(translationX: x, y: y)))
                context.fill(head, with: .color(color))
                var stem = Path()
                stem.move(to: CGPoint(x: x + gap * 0.56, y: y - 0.5))
                stem.addLine(to: CGPoint(x: x + gap * 0.56, y: y - gap * 2.6))
                context.stroke(stem, with: .color(color), lineWidth: 1.2)
            }
        }
    }

    /// The flash and the afterglow of a note, `age` seconds after the front touched it, as on the Mac's notes.
    private static func phosphor(age: Double) -> Double {
        guard age >= 0, age < 5 else { return 0 }
        return exp(-age / 1.1) * (1 + 0.45 * exp(-age / 0.09))
    }
}

/// Moves the front of the Transcribe button's progress smoothly between the reports of the transcription, at the pace
/// that the reports came at, and remembers when the front passed each note. Drawing reads and updates it on every frame,
/// so it's a plain class that SwiftUI doesn't observe.
private final class ArtClock {
    private var reported = 0.0
    private var reportedAt: Date?
    /// The progress per second, from the last reports.
    private var rate = 0.0
    /// How far one report usually moves the progress, which the front never runs further ahead than.
    private var step = 0.0
    private var shown = 0.0
    private var lastFrame: Date?
    /// The first frame, when the button showed with the progress already under way: the notes behind it don't flash.
    private var opened: Date?
    private var touched: [Int: Date] = [:]
    /// When the transcription started, before its first report, which gives the pace until the second report.
    private var waiting: Date?

    func reset() {
        guard reportedAt != nil || shown > 0 || waiting != nil else { return }
        reported = 0; reportedAt = nil; rate = 0; step = 0; shown = 0; lastFrame = nil; opened = nil; touched = [:]; waiting = nil
    }

    func wait(at date: Date) {
        if reportedAt != nil { reset() }
        if waiting == nil { waiting = date }
    }

    func front(reported value: Double, at date: Date) -> Double {
        // A lower report is a new transcription.
        if value < reported - 0.02 { reset() }
        if value > reported {
            if reportedAt == nil, let waiting, case let seconds = date.timeIntervalSince(waiting), seconds > 0.5 {
                rate = value / seconds
                step = value
            } else if let at = reportedAt, reported > 0, case let seconds = date.timeIntervalSince(at), seconds > 0.05 {
                let pace = (value - reported) / seconds
                rate = rate == 0 ? pace : rate * 0.6 + pace * 0.4
                step = step == 0 ? value - reported : step * 0.6 + (value - reported) * 0.4
            }
            reported = value
            reportedAt = date
        } else if reportedAt == nil {
            reportedAt = date
        }
        let ahead = rate > 0 ? min(rate * date.timeIntervalSince(reportedAt ?? date), max(step, 0.01)) : 0
        let target = min(0.995, reported + ahead)
        if lastFrame == nil {
            shown = max(shown, value)
            opened = date
        }
        let elapsed = lastFrame.map { min(0.1, max(0, date.timeIntervalSince($0))) } ?? 0
        lastFrame = date
        // Eases towards the target, so a late report doesn't make the front jump either, no faster than a few times the
        // pace of the reports, and never goes back.
        let fastest = max(rate * 3, 0.03) * elapsed
        shown = max(shown, shown + min(fastest, (target - shown) * (1 - exp(-elapsed / 0.35))))
        return shown
    }

    /// When the front passed the note, which is now for a note that it passes on this frame.
    func touch(_ index: Int, at date: Date) -> Date {
        if let date = touched[index] { return date }
        let touch = date == opened ? .distantPast : date
        touched[index] = touch
        return touch
    }
}

extension Stem {
    /// The instrument that Transcribe writes: the only one of the instruments row that plays. Drums have no notes.
    static func transcribeTarget(volumes: [Stem: Float], shown: [Stem] = displayOrder) -> Stem? {
        let playing = shown.filter { (volumes[$0] ?? 1) > 0.01 }
        guard playing.count == 1, let stem = playing.first, stem != .drums else { return nil }
        return stem
    }
}
