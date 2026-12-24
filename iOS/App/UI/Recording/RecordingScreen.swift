import SwiftUI
import UIKit

/// A pill at the bottom of the recording screen after an action that can't be seen otherwise: Layer deleted and
/// Recording deleted with Undo.
struct RecordingToast: Identifiable {
    let id = UUID()
    var text: String
    var actionLabel: String?
    /// Layer deleted: the studio can undo it only until the next change to the recording, so the pill goes then.
    var endsWithChange = false
    var action: (@MainActor () -> Void)?
}

/// How the recording screen opens next: on the field, or turned over to the recordings after a long press on Record.
/// Mock launches can also open the Input sheet or the session view with it (`RecordingHooks`).
@MainActor
enum RecordingEntry {
    static var onList = false
    static var opensInput = false
    /// The session view opens with a group's sheet (`--session-sheet=parts`, `record` or `layers`), with the sensitivity
    /// bars (`--session-sensitivity`), or on an iPad held upright with its column open (`--session-inspector`), for
    /// screenshots.
    static var opensSessionSheet: SessionSheet?
    static var opensSensitivity = false
    static var opensInspector = false
    static var opensSession = false
    /// Edit parts asked for the session view: the next screen opens with it, and later screens open without it.
    static var sessionNext = false
    /// The file of a track of the recording's album, whose parts the session view marks when it opens: the ↗ button of
    /// a session track opens its recording this way.
    static var revealTrack: String?
    static var armsDiscard = false
}

extension AppModel {
    /// Record on the songs face: the player pauses, the screen opens and a new recording starts at once. A long press
    /// opens the screen paused, with the field turned over to the recordings.
    func openRecordingScreen(onList: Bool) {
        guard let studio, !recordingScreen else { return }
        #if APPSTORE
            guard !carPlayConnected else { return }
        #endif
        // The studio leaves the player alone, and the microphone would hear the song.
        player.pause()
        RecordingEntry.onList = onList
        if onList {
            if studio.recordingID == nil { studio.newRecording() }
        } else {
            studio.newRecording()
            studio.record()
        }
        recordingScreen = true
    }

    /// Edit parts under a session album: the recording screen opens on that recording, with the session view over it.
    /// While another recording is running, the screen opens on that one instead, so nothing recorded stops. `track` is
    /// the file of one of the album's tracks, whose parts the session view marks.
    func openSession(_ id: String, track: String? = nil) {
        guard let studio, !recordingScreen else { return }
        #if APPSTORE
            guard !carPlayConnected else { return }
        #endif
        player.pause()
        RecordingEntry.onList = false
        guard studio.state != .recording else {
            recordingScreen = true
            return
        }
        Task { @MainActor in
            if studio.recordingID != id { try? await studio.open(id) }
            RecordingEntry.revealTrack = studio.recordingID == id ? track : nil
            RecordingEntry.sessionNext = true
            recordingScreen = true
        }
    }

    /// Save changes under a session album: the album's recording and the album written again with the settings of the
    /// last Save, without the recording screen. The recording is loaded without the microphone when another one is
    /// open. False while the recording screen is up or a recording runs, and when the save failed.
    func saveSessionChanges(_ id: String) async -> Bool {
        guard let studio, !recordingScreen, studio.state != .recording, studio.state != .preRoll else { return false }
        // The album's files are written again, so a track of it that plays stops.
        if player.song?.session == id { player.pause() }
        if studio.recordingID != id {
            do {
                try await studio.load(id)
            } catch {
                return false
            }
        }
        guard studio.recordingID == id else { return false }
        let format = SessionFormat.effective(settings.sessionFormat)
        let result = await SessionSave.changes(studio, name: studio.name, format: format) { name in
            (try? await studio.save(name: name)) != nil
        }
        if case .failed = result { return false }
        return true
    }
}

#if APPSTORE
    extension AppModel {
        /// CarPlay connected while the recording screen was up: the recording stops and the screen closes, as Close does.
        func closeRecordingForCarPlay() {
            studio?.close()
            recordingScreen = false
        }
    }
#endif

/// What the recording screen shows and does, apart from the studio's own state.
@MainActor @Observable
final class RecordingScreenState {
    let model: AppModel
    let studio: RecordingStudio
    let wave = StudioWaveModel()

    /// The field is turned over to the recordings.
    var flipped: Bool
    var showInput = false
    /// The Session screen: the recording as lines of waveform, where it is named, saved, shared, discarded or recorded
    /// on. It shows after Stop and for a recording opened from the list, and only a recording started from it (or from
    /// the Lock Screen) brings the recording screen back.
    var showSession = false {
        didSet {
            guard showSession, !oldValue else { return }
            sessionFromList = flipped
            // Nothing shows or changes a trim since the Done panel went, so a trim from an older recording would cut
            // Save without a trace. Turned-off parts leave out the quiet start and end instead.
            if studio.trim != nil { studio.trim = nil }
        }
    }
    /// The session view opened over the list, so it closes back onto the list.
    @ObservationIgnored private(set) var sessionFromList = false
    /// Record in the session view: where the recording screen records once the session view has closed.
    @ObservationIgnored private var recordAfterSession: SessionRecord?
    /// ✕ turned into the Discard pill, for three seconds.
    var discardArmed = false
    var toast: RecordingToast?
    var saving = false
    /// Save changes in the session view: while it writes, for 2 seconds once it wrote, then Open in library until the
    /// next change when it wrote an album, or after it failed.
    var quickSave: QuickSave?

    enum QuickSave: Equatable {
        case saving, saved, failed
        /// The album was written again, and Save opens it in the library.
        case written
    }
    /// The lane whose volume ring a finger slides, which shows its volume in place of its name.
    var adjustingLane: UUID?
    /// How the recording that runs started: over earlier audio with Overdub or Replace, or at the end (nil).
    private(set) var over: StudioMode?

    @ObservationIgnored private var discardTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    init(model: AppModel, studio: RecordingStudio, onList: Bool) {
        self.model = model
        self.studio = studio
        flipped = onList
        if studio.state != .paused { stateChanged(from: .paused, to: studio.state) }
        // A tap or an edge drag on the waveform is a change to the recording, like a volume change.
        wave.onEdit = { [weak self] in self?.recordingChanged() }
        wave.onRemoveMarker = { [weak self] marker in self?.removeMarker(marker) }
    }

    /// Mark works while the recording runs or plays.
    var canMark: Bool { studio.state != .paused }

    /// Mark: a marker at the playhead.
    func mark() {
        guard canMark else { return }
        Haptics.tick()
        studio.addMarker(at: studio.position)
    }

    /// A long press on a marker's number on the waveform: the marker goes, and Undo puts it back.
    func removeMarker(_ marker: StudioMarker) {
        Haptics.tap()
        withAnimation(.snappy(duration: 0.2)) { studio.removeMarker(marker.id) }
        show(RecordingToast(text: "Marker removed", actionLabel: "Undo") { [weak self] in
            withAnimation(.snappy(duration: 0.2)) { _ = self?.studio.addMarker(at: marker.time) }
        })
    }

    /// The recording has something that Discard would throw away.
    var hasChanges: Bool { studio.unsaved && !studio.lanes.isEmpty }

    var recording: Bool { studio.state == .recording || studio.state == .preRoll }

    /// Nothing is recorded and no recording is open: the Record button shows alone, without the clock, the status and
    /// the dock around it. They come in around the button once it records, so it never moves.
    var idle: Bool { studio.lanes.isEmpty && !recording }

    /// A Record that failed: the microphone isn't allowed or didn't start. A failed save shows on Save instead.
    var recordFailure: StudioFailure? {
        guard let failure = studio.failure else { return nil }
        if case .saveFailed = failure { return nil }
        return failure
    }

    /// The takes that the chips pick from: those over the loop, or the newest.
    var takes: StudioTakes? { Self.shownTakes(studio) }

    /// The takes that the chips of the recording screen and of the session view pick from.
    static func shownTakes(_ studio: RecordingStudio) -> StudioTakes? {
        let takes = studio.takes
        if let loop = studio.loop, let group = takes.last(where: { $0.range == loop }) { return group }
        return takes.last
    }

    /// Notes how a recording started, whether from the screen or from the Live Activity. A recording that a control or
    /// a quick action started over the list or the session view shows on the field.
    func stateChanged(from old: StudioState, to new: StudioState) {
        if new == .recording || new == .preRoll {
            if showSession { showSession = false }
            if flipped { withAnimation(.spring(duration: 0.5, bounce: 0)) { flipped = false } }
        }
        switch new {
        case .preRoll:
            over = studio.mode
            recordingChanged()
        case .recording:
            recordingChanged()
            if old != .preRoll {
                over = studio.loop != nil || studio.position < studio.duration - 0.05 ? studio.mode : nil
            }
        case .paused, .playing:
            over = nil
        }
    }

    // MARK: Transport

    /// The big red button: records from the playhead, or pauses the recording.
    func record() {
        Haptics.tap()
        if recording {
            studio.pause()
            return
        }
        studio.dismissFailure()
        if studio.recordingID == nil { studio.newRecording() }
        if flipped { flip(false) }
        studio.record()
    }

    func togglePlay() {
        Haptics.tap()
        studio.state == .playing ? studio.pause() : studio.play()
    }

    /// Stop: pauses and opens the session view, whatever the length, where the recording is named and saved.
    func stop() {
        Haptics.tap()
        if studio.state != .paused { studio.pause() }
        studio.dismissFailure()
        RecordingActivity.shared.finishedFromScreen()
        showSession = true
    }

    /// Record in the session view: closes it, and records once it has gone.
    func record(after how: SessionRecord) {
        recordAfterSession = how
        // The field is under the session view when it goes, as the recording shows there.
        flipped = false
        showSession = false
    }

    /// Recordings in the session view: the session view closes on the field turned over to the recordings.
    func openRecordingsFromSession() {
        flipped = true
        showSession = false
    }

    /// ✕ in the session view: back to the list when the session opened from it, or out of the recording screen. The
    /// recording stays in Recordings as it is, saved or not, until it is discarded.
    func closeSession() {
        guard sessionFromList else { return close() }
        if studio.state != .paused { studio.pause() }
        showSession = false
    }

    /// The trash in the session view, once its alert was confirmed: the recording is deleted (a saved one with its file,
    /// as a swipe in the list deletes it) and the screen closes, or the list shows again when the session opened from it. A recording that isn't listed yet is discarded, which
    /// deletes a recording that was never saved.
    func deleteFromSession() {
        Haptics.flip()
        discardTask?.cancel()
        if let id = studio.recordingID, let listed = studio.recordings.first(where: { $0.id == id }) {
            if sessionFromList {
                showSession = false
                return delete(listed)
            }
            studio.delete(id)
        } else {
            studio.discard()
        }
        close()
    }

    /// The session view closed: the screen records as the session view's Record asked. At the end moves the playhead
    /// to the end first, since a Record before the end would record over the song. Every other way out of the session
    /// view closes the recording screen too, or comes from a recording that already started.
    func sessionClosed() {
        guard let how = recordAfterSession else { return }
        recordAfterSession = nil
        switch how {
        case .end: studio.seek(to: studio.duration)
        case .overdub: studio.mode = .overdub
        case .replace: studio.mode = .replace
        }
        // Overdub and Replace record over earlier audio from the playhead. Without a loop, a playhead at the end has
        // nothing after it to record over, and Record would only continue the selected layer at the end as At the end
        // does, so the playhead goes back to the start. A loop records its takes from the loop's start anyway.
        if how != .end, studio.loop == nil, studio.position >= studio.duration - 0.05 { studio.seek(to: 0) }
        wave.seek(studio, to: studio.position)
        record()
    }

    func retry() {
        studio.dismissFailure()
        record()
    }

    func openSettings() {
        studio.dismissFailure()
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    func deleteLane(_ lane: UUID) {
        Haptics.tap()
        withAnimation(.snappy(duration: 0.25)) { studio.deleteLane(lane) }
        show(RecordingToast(text: "Layer deleted", actionLabel: "Undo", endsWithChange: true) { [weak self] in
            withAnimation(.snappy(duration: 0.25)) { self?.studio.undoDeleteLane() }
        })
    }

    func chooseTake(_ group: UUID, _ index: Int) {
        recordingChanged()
        studio.chooseTake(group, index)
    }

    func setVolume(_ volume: Float, of lane: UUID) {
        recordingChanged()
        studio.setVolume(volume, of: lane)
    }

    /// Takes away the Layer deleted pill once its Undo can't work any more: the studio forgets the deleted lane at the
    /// next recording, take, volume change, Save, or when another recording opens. A tap or an edge drag on the
    /// waveform counts as a change too, since the engine may forget it then.
    func recordingChanged() {
        guard toast?.endsWithChange == true else { return }
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { toast = nil }
    }

    // MARK: The field

    /// Turns the field over to the recordings, or back. A recording that runs pauses first, as the list is no place to
    /// record from.
    func flip(_ toList: Bool) {
        guard toList != flipped else { return }
        if toList, recording { studio.pause() }
        Haptics.flip()
        withAnimation(.spring(duration: 0.5, bounce: 0)) { flipped = toList }
    }

    // MARK: Closing

    /// ✕: closes at once without changes or on the list, or turns into Discard for three seconds.
    func cancel() {
        Haptics.tap()
        guard hasChanges, !flipped else { return close() }
        withAnimation(.snappy(duration: 0.25)) { discardArmed = true }
        discardTask?.cancel()
        guard !RecordingEntry.armsDiscard else { return }
        discardTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.25)) { self.discardArmed = false }
        }
    }

    /// Drops the changes since the last Save (a recording never saved is deleted) and closes the screen.
    func discard() {
        Haptics.flip()
        discardTask?.cancel()
        studio.discard()
        close()
    }

    func close() {
        toastTask?.cancel()
        discardTask?.cancel()
        studio.close()
        // The session view goes with this screen in one move. Closed first, it would show the field for a moment.
        model.recordingScreen = false
    }

    // MARK: Saving

    /// Save in the Session screen's sheet: writes the recording into Recordings, and says whether that worked. The
    /// Session screen stays, since the sheet shows what was saved.
    func save(name: String) async -> Bool {
        guard !saving else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        saving = true
        defer { saving = false }
        recordingChanged()
        studio.dismissFailure()
        do {
            // The studio puts the file in the songs itself, with its key and tempo, and takes out an earlier save
            // under another name. A name that another recording has gets a number, which `studio.name` then shows.
            _ = try await studio.save(name: trimmed.isEmpty ? studio.name : trimmed)
            return true
        } catch {
            // The studio's failure turns Save red, with Retry, once the sheet closes.
            return false
        }
    }

    /// The recording was saved before and has changes since: Save in the session view writes it and its album again
    /// with the settings of the last Save, without the Save sheet.
    var hasUnsavedChanges: Bool { studio.hasSave && studio.unsaved && !studio.lanes.isEmpty }

    /// Save changes: the recording and its album written again with the settings of the last Save. `name` names a
    /// recording that has no album.
    func saveChanges(name: String) {
        guard !saving, quickSave != .saving else { return }
        quickSave = .saving
        Task { @MainActor in
            let format = SessionFormat.effective(model.settings.sessionFormat)
            let result = await SessionSave.changes(studio, name: name, format: format) { await self.save(name: $0) }
            if case .failed = result {
                Haptics.tap()
                quickSave = .failed
                return
            }
            Haptics.flip()
            quickSave = .saved
            try? await Task.sleep(for: .seconds(2))
            guard quickSave == .saved else { return }
            if case .album = result { quickSave = .written } else { quickSave = nil }
        }
    }

    /// The ✕ on Retry after a failed Save changes.
    func dismissSaveFailure() {
        quickSave = nil
        studio.dismissFailure()
    }

    // MARK: The list

    /// A row of the list: a recording with audio opens in the Session screen, where it is named, saved and recorded
    /// on. An empty one opens on the field, ready to record.
    func open(_ recording: StudioRecording) {
        Haptics.tap()
        if recording.id == studio.recordingID {
            showOpened()
            return
        }
        recordingChanged()
        Task { @MainActor in
            // A recording from before the screen opens as a new project, so `studio.recordingID` and the list's row
            // for it change to that project's id once it is read.
            try? await studio.open(recording.id)
            wave.seek(studio, to: studio.position)
            showOpened()
        }
    }

    /// The session view over the list, or the field for a recording with nothing in it.
    private func showOpened() {
        if studio.duration > 0 { showSession = true } else { flip(false) }
    }

    /// Closes the recording screen, with the session view over it, then shows the album of a recording on the songs face
    /// once the library lists its tracks.
    func showAlbum(of id: String, named name: String) {
        close()
        Task { @MainActor [model] in
            // The covers close first, so the songs face is on screen when the album opens.
            try? await Task.sleep(for: .milliseconds(500))
            model.face = .songs
            // The album of that name first, since a separate album holds the same recording.
            let albums = model.library.artists.flatMap(\.albums).filter { found in found.songs.contains { $0.session == id } }
            guard let found = albums.first(where: { $0.title == name }) ?? albums.first else { return }
            SongsState.shared(model: model).reveal(found)
        }
    }

    /// Review: opens a long recording in the screen and the session view over it.
    func review(_ recording: StudioRecording) {
        Haptics.tap()
        guard recording.id != studio.recordingID else {
            showSession = true
            return
        }
        recordingChanged()
        Task { @MainActor in
            try? await studio.open(recording.id)
            wave.seek(studio, to: studio.position)
            showSession = true
        }
    }

    func delete(_ recording: StudioRecording) {
        Haptics.tap()
        // The studio takes the file out of the songs and puts it back on Undo. Its Undo works until the screen closes
        // or another recording is deleted, which is when this pill goes too.
        withAnimation(.snappy(duration: 0.25)) { studio.delete(recording.id) }
        show(RecordingToast(text: "Recording deleted", actionLabel: "Undo") { [weak self] in
            withAnimation(.snappy(duration: 0.25)) { self?.studio.undoDelete() }
        })
    }

    func share(_ recording: StudioRecording) {
        guard let file = recording.file else { return }
        Haptics.tap()
        ShareSheet.present([file])
    }

    /// What happens in the player after a saved recording starts there.
    enum AfterPlay { case nothing, notes, stems }

    /// Closes the screen and plays a saved recording in the player, then opens the dock where Transcribe is, or starts
    /// separating its instruments.
    func play(_ recording: StudioRecording, then after: AfterPlay) {
        guard let file = recording.file else { return }
        let model = self.model
        close()
        Task { @MainActor in
            let library = model.library
            var song = library.song(atFile: file)
            if song == nil { song = await library.importFile(file) }
            guard let song else { return }
            model.face = .player
            await model.player.play(song, context: .folder(id: model.player.folderID(of: song)))
            switch after {
            case .nothing: break
            case .notes: model.dockOpen = true
            case .stems: model.player.separateStems()
            }
        }
    }

    // MARK: Pills

    func show(_ next: RecordingToast) {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.35)) { toast = next }
        let id = next.id
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled, self.toast?.id == id else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        }
    }

    func runToastAction() {
        guard let toast else { return }
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        toast.action?()
    }
}

/// The recording screen, full screen over the songs and the player: the top row, the field of dots that turns over to
/// the recordings, the clock, and the dock with the recording's waveform and the transport.
struct RecordingScreen: View {
    @Environment(AppModel.self) private var model
    let studio: RecordingStudio
    @State private var state: RecordingScreenState?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let state {
                RecordingContent(state: state)
            }
        }
        .onAppear {
            guard state == nil else { return }
            let state = RecordingScreenState(model: model, studio: studio, onList: RecordingEntry.onList)
            if RecordingEntry.opensInput { state.showInput = true }
            if RecordingEntry.opensSession || RecordingEntry.sessionNext { state.showSession = true }
            RecordingEntry.sessionNext = false
            if RecordingEntry.armsDiscard { state.cancel() }
            self.state = state
            if let press = RecordingHooks.frozenPress {
                // Once the dock has laid out its waveform, which the finger's place is read against.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    let lanes = studio.lanes
                    guard press.lane >= 1, press.lane <= lanes.count else { return }
                    state.wave.showPress(lane: lanes[press.lane - 1].id, time: press.time, studio: studio)
                }
            }
        }
    }
}

private struct RecordingContent: View {
    @Bindable var state: RecordingScreenState

    var body: some View {
        GeometryReader { space in
            let safeBottom = space.safeAreaInsets.bottom
            VStack(spacing: 0) {
                RecordingTopRow(state: state)
                    .padding(.horizontal, 16)
                FieldStage(state: state)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                ZStack {
                    if !state.idle {
                        RecordingClock(state: state)
                            .transition(.opacity)
                    }
                }
                .frame(height: 92)
                StudioDock(state: state)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12 + safeBottom * 0.6)
                    .overlay(alignment: .top) {
                        RecordingToastView(state: state)
                            .offset(y: -58)
                    }
            }
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(edges: .bottom)
            .animation(.snappy(duration: 0.3), value: state.idle)
        }
        .sheet(isPresented: $state.showInput) {
            RecordingInputSheet(studio: state.studio).testAnimationsOff()
        }
        .fullScreenCover(isPresented: $state.showSession, onDismiss: state.sessionClosed) {
            SessionScreen(screen: state)
                .testAnimationsOff()
        }
        .onChange(of: state.studio.state) { old, new in state.stateChanged(from: old, to: new) }
        .onChange(of: state.studio.stoppedBySilence) { _, stopped in
            if stopped { state.show(RecordingToast(text: "Stopped after 10 minutes of silence")) }
        }
        .accessibilityAction(.escape) { state.cancel() }
        .tint(Theme.honeyText)
    }
}

/// ✕ on the left, or the Discard pill in its place for three seconds, with Session beside it once something is
/// recorded; the status in the middle; Input and Recordings on the right.
private struct RecordingTopRow: View {
    let state: RecordingScreenState

    var body: some View {
        ZStack {
            if !state.idle {
                RecordingStatus(state: state.studio.state)
                    .transition(.opacity)
            }
            HStack(spacing: 10) {
                ZStack(alignment: .leading) {
                    if state.discardArmed {
                        Button(action: state.discard) {
                            Text("Discard")
                                .font(Theme.font(15, .heavy))
                                .foregroundStyle(Theme.redText)
                                .padding(.horizontal, 16)
                                .frame(height: 44)
                                .background(Theme.redTint, in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("rec-discard")
                        .transition(.scale(scale: 0.6, anchor: .leading).combined(with: .opacity))
                    } else {
                        GlassRoundButton(systemImage: "xmark", label: "Cancel") { state.cancel() }
                            .accessibilityIdentifier("rec-cancel")
                            .transition(.opacity)
                    }
                }
                if state.studio.duration > 0, state.studio.state == .paused || state.studio.state == .playing {
                    GlassRoundButton(systemImage: "text.alignleft", label: "Session") {
                        Haptics.tap()
                        state.showSession = true
                    }
                    .accessibilityIdentifier("rec-session")
                    .transition(.opacity)
                }
                Spacer(minLength: 0)
                GlassRoundButton(systemImage: "mic", label: "Input") {
                    Haptics.tap()
                    state.showInput = true
                }
                .accessibilityIdentifier("rec-input")
                GlassRoundButton(systemImage: "list.bullet", label: "Recordings",
                                 tint: state.flipped ? Theme.honeyTint : nil) {
                    state.flip(!state.flipped)
                }
                .accessibilityAddTraits(state.flipped ? .isSelected : [])
                .accessibilityIdentifier("rec-list")
            }
        }
        .frame(height: 52)
    }
}

/// Recording with a pulsing red dot, or Paused, Playing, Pre-roll.
private struct RecordingStatus: View {
    let state: StudioState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let recording = state == .recording
        HStack(spacing: 7) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !recording || reduceMotion)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                Circle()
                    .fill(Theme.failed)
                    .frame(width: 9, height: 9)
                    .opacity(recording ? (reduceMotion ? 1 : 0.3 + 0.7 * (0.5 + 0.5 * cos(t * 2 * .pi / 1.1))) : 0.3)
            }
            .frame(width: 9, height: 9)
            Text(text)
                .font(Theme.font(14, .heavy))
                .foregroundStyle(recording ? Theme.redText : Theme.muted)
                .contentTransition(.opacity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier("rec-status")
    }

    private var text: String {
        switch state {
        case .recording: "Recording"
        case .paused: "Paused"
        case .playing: "Playing"
        case .preRoll: "Pre-roll"
        }
    }
}

/// The field, which a slide up or the Recordings button turns over to the recordings like the player's disc.
private struct FieldStage: View {
    let state: RecordingScreenState

    var body: some View {
        let progress = RecordingHooks.frozenFlip ?? (state.flipped ? 1.0 : 0.0)
        StudioField(studio: state.studio, live: progress < 0.5)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onEnded { value in
                        let dx = value.translation.width, dy = value.translation.height
                        guard dy < 0, abs(dy) > abs(dx) * 1.2, -dy > 40 || -value.predictedEndTranslation.height > 120 else { return }
                        state.flip(true)
                    }
            )
            .accessibilityAction(named: "Recordings") { state.flip(true) }
            .modifier(DiscFlip(progress: progress, back: RecordingsList(state: state)))
    }
}

/// The playhead's time, large, with the tenths smaller after it, and under it the pill of what the recording does:
/// Overdub or Replace over earlier audio, or Take 3 over a loop. The pill's room is kept, so nothing moves when it
/// shows.
private struct RecordingClock: View {
    let state: RecordingScreenState

    var body: some View {
        let studio = state.studio
        let wave = state.wave
        VStack(spacing: 6) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: studio.state == .paused)) { context in
                let _ = context.date
                let clock = RecordingText.clock(wave.position(studio))
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(clock.main)
                        .font(Theme.font(46, .heavy))
                        .foregroundStyle(Theme.ink)
                    Text(clock.tenths)
                        .font(Theme.font(24, .bold))
                        .foregroundStyle(Theme.muted.opacity(0.8))
                }
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(clock.main + clock.tenths)
                .accessibilityIdentifier("rec-clock")
            }
            // Mark sits at the right end of the row and leaves the time centred. The line's middle is within a point
            // of the digits' middle at this size, so the centre alignment lines the flag up with them.
            .frame(maxWidth: .infinity)
            .overlay(alignment: .trailing) {
                ClockMarkButton(state: state)
                    .padding(.trailing, 16)
            }
            ZStack {
                if let text = pill {
                    Text(text)
                        .font(Theme.font(13, .heavy))
                        .foregroundStyle(Theme.redText)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Theme.redTint, in: .capsule)
                        .accessibilityIdentifier("rec-over")
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .frame(height: 24)
            .animation(.snappy(duration: 0.2), value: pill)
        }
    }

    private var pill: String? {
        guard state.recording else { return nil }
        if state.studio.loop != nil, let takes = state.takes { return "Take \(takes.count)" }
        return switch state.over {
        case .overdub: "Overdub"
        case .replace: "Replace"
        case nil: nil
        }
    }
}

/// Mark at the right end of the clock row: a bare flag, its right edge in line with the field above, in a 44-point
/// tap target.
private struct ClockMarkButton: View {
    let state: RecordingScreenState

    var body: some View {
        let enabled = state.canMark
        // The mark lands where the finger lands.
        PressButton(style: PressStyle()) { state.mark() } label: {
            Image(systemName: "flag.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .opacity(enabled ? 1 : 0.4)
                .frame(width: 44, height: 44, alignment: .trailing)
                .contentShape(.rect)
        }
        .disabled(!enabled)
        .accessibilityLabel("Mark")
        .accessibilityIdentifier("rec-mark")
    }
}

/// The pill over the top of the dock: Layer deleted and Recording deleted with Undo.
private struct RecordingToastView: View {
    let state: RecordingScreenState

    var body: some View {
        ZStack {
            if let toast = state.toast {
                HStack(spacing: 14) {
                    Text(toast.text)
                        .font(Theme.font(15, .semibold))
                        .foregroundStyle(Theme.ink)
                        .accessibilityIdentifier("rec-toast")
                    if let label = toast.actionLabel {
                        Button(label) { state.runToastAction() }
                            .font(Theme.font(15, .bold))
                            .foregroundStyle(Theme.honeyText)
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .accessibilityIdentifier("rec-undo")
                    }
                }
                .padding(.horizontal, 20)
                .frame(height: 48)
                .glassEffect(.regular, in: .capsule)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(toast.id)
            }
        }
        .animation(.spring(duration: 0.35), value: state.toast?.id)
    }
}

/// With mocks, `--recording-screen` opens the recording screen at launch, on the studio's `--studio=` state, and
/// `--recording-list`, `--recording-input` and `--recording-discard` open it turned over to the recordings, with the
/// Input sheet, or with the Discard pill up. `--recording-record` presses
/// Record as it opens. `--recording-flip=0.4` holds the field's turn there for a screenshot, and
/// `--recording-press=45:2` holds a still finger at 0:45 on the second lane, which outlines what a tap would change.
@MainActor
enum RecordingHooks {
    private static let arguments = ProcessInfo.processInfo.arguments
    private static let mock = arguments.contains("--mock")

    static let frozenFlip: Double? = mock ? arguments.first { $0.hasPrefix("--recording-flip=") }.flatMap { Double($0.dropFirst(17)) } : nil

    static let frozenPress: (time: TimeInterval, lane: Int)? = {
        guard mock, let value = arguments.first(where: { $0.hasPrefix("--recording-press=") })?.dropFirst(18) else { return nil }
        let parts = value.split(separator: ":")
        guard let time = parts.first.flatMap({ Double($0) }) else { return nil }
        return (time, parts.count > 1 ? Int(parts[1]) ?? 1 : 1)
    }()

    static func apply(_ model: AppModel) async {
        guard mock, model.studio != nil else { return }
        let flags = ["--recording-screen", "--recording-list", "--recording-input", "--recording-discard", "--recording-record",
                     "--recording-session"]
        guard arguments.contains(where: flags.contains) || frozenFlip != nil else { return }
        RecordingEntry.onList = arguments.contains("--recording-list")
        RecordingEntry.opensInput = arguments.contains("--recording-input")
        RecordingEntry.opensSession = arguments.contains("--recording-session")
        RecordingEntry.opensSessionSheet = arguments.first { $0.hasPrefix("--session-sheet=") }
            .flatMap { SessionSheet(rawValue: String($0.dropFirst(16))) }
        RecordingEntry.opensSensitivity = arguments.contains("--session-sensitivity")
        RecordingEntry.opensInspector = arguments.contains("--session-inspector")
        RecordingEntry.armsDiscard = arguments.contains("--recording-discard")
        model.player.pause()
        // Presses Record as the screen opens, which shows a failure pill together with --fail=record or mic-denied.
        if arguments.contains("--recording-record") { model.studio?.record() }
        // The cover is presented once the root view is on screen.
        try? await Task.sleep(for: .milliseconds(300))
        model.recordingScreen = true
    }
}
