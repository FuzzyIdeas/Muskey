import AppKit
import Combine
import SwiftUI
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Presets")

/// A preset while it is made or edited, before Save puts it in the list.
struct PresetDraft: Equatable {
    var preset: SongPreset
    let isNew: Bool

    init(_ preset: SongPreset) {
        self.preset = preset
        isNew = false
    }

    /// A new one, without a name or songs.
    init() {
        preset = SongPreset(name: "")
        isNew = true
    }

    private var name: String { preset.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSave: Bool { !name.isEmpty && preset.hasWishes }

    var saved: SongPreset {
        var saved = preset
        saved.name = name
        return saved
    }

    func has(_ sound: String) -> Bool { preset.examples.contains { $0.mark == SongSound.mark(sound) } }

    /// False for a song that the preset has already. The first song names a new preset that has no name yet, so that it can
    /// be saved at once.
    @discardableResult
    mutating func add(_ example: SongPreset.Example) -> Bool {
        guard !has(example.sound) else { return false }
        preset.add(example)
        if isNew, name.isEmpty { preset.name = "Like \(quotedName(example.title))" }
        return true
    }
}

/// The preset that the sheet edits, the songs to add to it, and the songs that wait to be measured.
@MainActor final class PresetSheetModel: ObservableObject {
    struct Song: Identifiable, Equatable {
        /// The path of its file.
        let id: String
        let title: String
        let artist: String
        /// The album whose cover the row shows.
        var album: MacAlbum?

        static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.title == b.title && a.artist == b.artist && a.album?.id == b.album?.id }
    }

    struct Common: Identifiable, Equatable {
        let trait: SongTrait
        let range: SongPreset.Range
        var id: SongTrait { trait }
    }

    @Published private(set) var draft: PresetDraft
    @Published var query = "" {
        didSet { if query != oldValue { search() } }
    }
    /// The songs that match the search.
    @Published private(set) var found: [Song] = []
    /// The songs played last, to start a preset from.
    @Published private(set) var recent: [Song] = []
    @Published private(set) var common: [Common] = []
    /// How much of each instrument the preset wants, as its circles show it.
    @Published private(set) var instruments: [SongTrait: Double] = [:]
    let scroll = ScrollFeel()
    @Published private(set) var closest: [Song] = []
    /// Refresh has other songs to show.
    @Published private(set) var moreClosest = false
    /// The songs that Refresh took off the list, by the marks of their measures.
    private var passed: Set<String> = []
    /// Songs picked before they were measured, which join the preset once they are.
    @Published private(set) var waiting: [Song] = []
    /// The song of `waiting` that is measured now.
    @Published private(set) var measuring: String?
    /// The question before the download of the model that measures songs.
    @Published var asking = false
    /// Escape was pressed once over changes that aren't saved.
    @Published private(set) var warned = false

    let presets: LibraryPresets
    let covers: CabinetCovers
    var close: () -> Void = {}

    private let start: PresetDraft
    private var saved = false
    /// The songs that couldn't be measured, which a click tries again.
    private var refused: Set<String> = []
    private var measures: Task<Void, Never>?
    private var library: JumpLibrary?
    private var songs: [String: Song] = [:]
    /// The path of a song by the mark of its measures, which an example of a preset is known by.
    private var paths: [String: String] = [:]
    private var watches: Set<AnyCancellable> = []

    init(_ draft: PresetDraft, adding: [String], presets: LibraryPresets, cabinet: AlbumCabinetModel) {
        self.draft = draft
        start = draft
        self.presets = presets
        covers = cabinet.covers
        list(cabinet.libraryAlbums)
        presetsChanged()
        for path in adding { add(song(path)) }
        cabinet.$albums.removeDuplicates().sink { [weak self] albums in
            Task { @MainActor [weak self] in
                let library = await JumpLibrary.build { albums }
                self?.set(library, all: cabinet.libraryAlbums)
            }
        }.store(in: &watches)
        presets.$library.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.presetsChanged() }.store(in: &watches)
        ModelDownload.songSound.$installed.dropFirst().filter { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.measureWaiting() }.store(in: &watches)
    }

    var name: String {
        get { draft.preset.name }
        set { draft.preset.name = newValue }
    }

    // MARK: The library

    /// The albums for the search and the songs played last. `all` has the hidden albums too, whose songs can be examples.
    func set(_ library: JumpLibrary, all: [MacAlbum]) {
        self.library = library
        list(all)
        recent = library.index.recent(limit: 12).compactMap { song(library.targets[$0.index]) }
        search()
        refresh()
    }

    private func list(_ albums: [MacAlbum]) {
        songs = Dictionary(albums.flatMap { album in album.songs.map { ($0.url.path, Self.song($0, album)) } }, uniquingKeysWith: { first, _ in first })
    }

    private static func song(_ song: MacAlbum.Song, _ album: MacAlbum) -> Song {
        Song(id: song.url.path, title: song.title, artist: song.artist ?? album.artist, album: album)
    }

    private func song(_ target: JumpLibrary.Target) -> Song? {
        guard let library, case let .song(song, album) = target else { return nil }
        return Self.song(song, library.albums[album])
    }

    private func song(_ path: String) -> Song {
        if let song = songs[path] { return song }
        let known = presets.songs[path]
        return Song(id: path, title: known?.title ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, artist: known?.artist ?? "")
    }

    /// The song of the library that an example is, for its cover. Nil after the song was deleted.
    func song(of example: SongPreset.Example) -> Song? { paths[String(example.mark)].map { song($0) } }

    func isMeasured(_ song: Song) -> Bool { presets.songs[song.id] != nil }

    func isPicked(_ song: Song) -> Bool {
        waiting.contains { $0.id == song.id } || presets.songs[song.id].map { draft.has($0.sound) } == true
    }

    private func presetsChanged() {
        paths = Dictionary(presets.songs.map { (String(SongSound.mark($0.value.sound)), $0.key) }, uniquingKeysWith: min)
        let measured = waiting.filter { isMeasured($0) }
        waiting.removeAll { song in measured.contains { $0.id == song.id } }
        for song in measured { add(song) }
        refresh()
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { keepPreview() }
        guard let library, !text.isEmpty else { return found = [] }
        found = library.index.search(text, limits: JumpSearch.Limits(artists: 0, albums: 0, songs: 60, total: 60), sounds: library.sounds(presets)).compactMap { song(library.targets[$0.index]) }
    }

    /// What the songs have in common and the songs that sound the closest change with every song added or removed.
    private func refresh() {
        instruments = PresetMixer.instruments(of: draft.preset, in: presets.library)
        guard let library = presets.library, presets.ready, draft.preset.hasWishes else {
            common = []
            moreClosest = false
            return closest = []
        }
        common = PresetMixer.telling(draft.preset, in: library).map { Common(trait: $0.trait, range: $0.range) }
        let found = PresetMixer.closest(to: draft.preset, in: library, passed: &passed, names: presets.names(for: draft.preset)) { presets.songs[$0]?.sound }
        closest = found.songs.map { song($0) }
        moreClosest = found.more
        keepPreview()
    }

    /// The next songs that sound close, in place of the ones on the list.
    func refreshClosest() {
        passed.formUnion(closest.compactMap { presets.songs[$0.id].map { String(SongSound.mark($0.sound)) } })
        refresh()
    }

    // MARK: Previews

    /// Thirty seconds of a song, with the player paused meanwhile.
    let preview = SongPreview()

    func togglePreview(_ song: Song) {
        let url = URL(fileURLWithPath: song.id), known = presets.songs[song.id].flatMap { SongSound(text: $0.sound)?.loudness }
        let level = LoudnessCache.shared.level(for: song.id) ?? known.map { Float(pow(10, ReplayGain.playbackGain(loudness: $0, peak: nil) / 20)) } ?? 1
        preview.toggle(song.id, level: level) { url }
    }

    /// A preview of a song that left the lists ends, since nothing would stop it.
    private func keepPreview() {
        guard let id = preview.id, !closest.contains(where: { $0.id == id }), !found.contains(where: { $0.id == id }), !waiting.contains(where: { $0.id == id }),
              !(draft.preset.examples + draft.preset.songs(.excluded) + liked).contains(where: { song(of: $0)?.id == id }) else { return }
        preview.stop()
    }

    // MARK: Songs

    /// A song without measures waits, dimmed, and joins the preset once it is measured.
    func add(_ song: Song) {
        guard let example = presets.example(song.id) else {
            if !waiting.contains(where: { $0.id == song.id }) { waiting.append(song) }
            refused.remove(song.id)
            return
        }
        if draft.add(example) { refresh() }
    }

    /// A click on a song to add, or Return for the first song found.
    func pick(_ song: Song) {
        add(song)
        measureWaiting()
    }

    func pickFirst() {
        if let song = found.first(where: { !isPicked($0) }) { pick(song) }
    }

    func remove(_ example: SongPreset.Example) {
        draft.preset.examples.removeAll { $0.mark == example.mark }
        refresh()
    }

    func remove(_ song: Song) { waiting.removeAll { $0.id == song.id } }

    // MARK: Excluded and liked songs

    /// The liked songs that aren't examples, which are listed as such already.
    var liked: [SongPreset.Example] { draft.preset.songs(.liked).filter { !draft.has($0.sound) } }

    func isExcluded(_ song: Song) -> Bool { presets.songs[song.id].map { draft.preset.verdict(on: $0.sound) == .excluded } == true }

    /// The minus of a song to add: it never plays in the preset, and songs that sound like it play less.
    func exclude(_ song: Song) {
        guard let example = presets.example(song.id) else { return }
        draft.preset.judge(example, .excluded)
        refresh()
    }

    /// Lets an excluded song in again, or takes a like back.
    func forget(_ example: SongPreset.Example) {
        draft.preset.judge(example, nil)
        refresh()
    }

    /// A click on a song that waits.
    func retry(_ song: Song) {
        refused.remove(song.id)
        measureWaiting()
    }

    /// Measures the songs that wait, one after the other. Without the model, asks for its download first.
    func measureWaiting() {
        guard measures == nil, waiting.contains(where: { !refused.contains($0.id) }) else { return }
        guard SongListener.installed else {
            if !downloading { asking = true }
            return
        }
        measures = Task { [weak self] in
            while !Task.isCancelled, let self, let song = waiting.first(where: { !self.refused.contains($0.id) }) {
                measuring = song.id
                let example = await presets.measure(song.id)
                // Songs that were measured join the preset in `presetsChanged` too, and one that was removed meanwhile doesn't.
                guard waiting.contains(where: { $0.id == song.id }) else { continue }
                if let example {
                    remove(song)
                    if draft.add(example) { refresh() }
                } else {
                    refused.insert(song.id)
                }
            }
            self?.measuring = nil
            self?.measures = nil
        }
    }

    // MARK: Instruments

    /// The songs that sound the closest follow a slide a few times a second.
    private var following: Task<Void, Never>?
    private var tapped: (instrument: SongTrait, at: Date)?
    /// The scroll over a circle that goes on: the instrument, its value when it began, and the fingers' travel in points.
    private var scrolling: (instrument: SongTrait, start: Double, travel: CGFloat)?
    private var scrolledAt = Date.distantPast
    private var scrollEnd: DispatchWorkItem?

    /// Somebody set an instrument by hand.
    var hasOwnInstruments: Bool { draft.preset.instruments != draft.preset.ownInstruments }

    func set(_ instrument: SongTrait, to value: Double) {
        draft.preset.set(instrument, to: value)
        follow()
    }

    /// A click keeps the songs with an instrument out, or lets them in again. A second click right after it gives the
    /// instrument back to the songs of the preset.
    func click(_ instrument: SongTrait) {
        if let tapped, tapped.instrument == instrument, Date().timeIntervalSince(tapped.at) < NSEvent.doubleClickInterval {
            self.tapped = nil
            draft.preset.reset(instrument)
        } else {
            tapped = (instrument, Date())
            draft.preset.toggle(instrument, at: instruments[instrument] ?? 1)
        }
        follow()
    }

    func only(_ instrument: SongTrait) {
        draft.preset.only(instrument)
        follow()
    }

    func resetInstruments() {
        draft.preset.instruments = draft.preset.ownInstruments
        follow()
    }

    private func follow() {
        instruments = PresetMixer.instruments(of: draft.preset, in: presets.library)
        guard following == nil else { return }
        following = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            self?.following = nil
            self?.refresh()
        }
    }

    /// A scroll that begins over a circle changes its instrument by 1% for every 3 points, as over an instrument in the HUD,
    /// until the fingers lift. True for a scroll that it took.
    func scrolled(_ event: NSEvent, in view: NSView?) -> Bool {
        if !event.momentumPhase.isEmpty { return Date().timeIntervalSince(scrolledAt) < 0.5 }
        if event.phase == .ended || event.phase == .cancelled { return endScroll() }
        let wheel = event.phase.isEmpty
        if let view, event.phase == .began || event.phase == .mayBegin || wheel {
            let local = view.convert(event.locationInWindow, from: nil)
            let point = CGPoint(x: local.x, y: view.isFlipped ? local.y : view.bounds.height - local.y)
            let under = scroll.frames.values.lazy.compactMap { place -> SongTrait? in
                if case let .instrument(instrument) = place.region, place.frame.contains(point) { instrument } else { nil }
            }.first
            if !wheel || under != nil && scrolling?.instrument != under { scrolling = under.map { ($0, instruments[$0] ?? 1, 0) } }
        }
        guard var current = scrolling else { return false }
        current.travel += (event.isDirectionInvertedFromDevice ? -1 : 1) * event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 8)
        scrolling = current
        if current.travel != 0 {
            if scroll.region == nil { AppDelegate.hideToolTip() }
            scroll.region = .instrument(current.instrument)
            scroll.lift = tanh(current.travel / 60)
            set(current.instrument, to: SongPreset.caught(current.start + Double(current.travel) / 300))
        }
        if wheel {
            scrollEnd?.cancel()
            let end = DispatchWorkItem { [weak self] in _ = self?.endScroll() }
            scrollEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: end)
        }
        return true
    }

    private func endScroll() -> Bool {
        guard scrolling != nil else { return false }
        scrolling = nil
        scrolledAt = Date()
        scroll.region = nil
        scroll.lift = 0
        return true
    }

    // MARK: Cover

    /// Gemini paints from the name, so a preset without one waits for it.
    var canPaint: Bool { !draft.saved.name.isEmpty && !PresetPainting.shared.running.contains(draft.preset.id) }

    func paint() {
        guard canPaint else { return }
        let preset = draft.saved, library = presets.library, others = presets.list.arts(besides: preset.id)
        PresetPainting.shared.start(preset.id, { try await PresetPainter.paint(preset, in: library, besides: others) }) { [weak self] in self?.draft.preset.art = $0 }
    }

    func removeArt() { draft.preset.art = nil }

    var downloading: Bool { ModelDownload.songSound.state != .idle && ModelDownload.songSound.state != .failed }

    // MARK: Closing

    func save() {
        guard draft.canSave else { return }
        presets.change { $0.save(draft.saved) }
        // A cover that is still painted goes to the saved preset.
        saved = true
        PresetPainting.shared.hand(draft.preset.id) { [presets, id = draft.preset.id] in presets.take($0, for: id) }
        log.info("presets: saved a preset of \(self.draft.preset.examples.count) songs")
        close()
    }

    func delete() {
        presets.change { $0.remove(draft.preset.id) }
        log.info("presets: a preset was deleted in its editor")
        close()
    }

    /// Escape clears the search first, then closes the sheet. Over changes, it closes the second time, as in the tag sheet.
    func escape() {
        if !query.isEmpty { return query = "" }
        if !warned, draft != start || !waiting.isEmpty { return warned = true }
        close()
    }

    func closed() {
        if !saved { PresetPainting.shared.cancel(draft.preset.id) }
        PresetPainting.shared.forget(draft.preset.id)
        preview.stop()
        measures?.cancel()
        following?.cancel()
        watches = []
    }
}

/// New preset and Edit preset over the library window. It stays there until ⌘↩ saves or Escape closes it, and the HUD's keys
/// stay off while it shows.
@MainActor final class PresetSheet {
    static let shared = PresetSheet()

    var onShown: (Bool) -> Void = { _ in }

    static let size = CGSize(width: 720, height: 679)
    static let margin: CGFloat = 20

    private var panel: PresetSheetPanel?
    private weak var parent: NSWindow?

    func show(_ model: PresetSheetModel, over window: NSWindow?) {
        close()
        let panel = PresetSheetPanel(contentRect: NSRect(origin: .zero, size: CGSize(width: Self.size.width + Self.margin * 2, height: Self.size.height + Self.margin * 2)),
                                     styleMask: [.borderless], backing: .buffered, defer: false)
        panel.model = model
        // Only VoiceOver reads it, since the panel has no title bar.
        panel.title = model.draft.isNew ? "New blend" : "Edit blend"
        panel.contentView = FirstClickHostingView(rootView: PresetSheetView(model: model))
        model.close = { [weak self] in self?.close() }
        self.panel = panel
        parent = window
        panel.show(over: window, margin: Self.margin) { [weak self] in self?.panel === panel }
        onShown(true)
        model.measureWaiting()
        log.info("preset sheet: \(model.draft.isNew ? "new" : "edit", privacy: .public)")
    }

    /// The library under the sheet gets the keyboard back, unless it closes itself.
    func close(refocus: Bool = true) {
        guard let panel else { return }
        panel.model?.closed()
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        onShown(false)
        if refocus { parent?.makeKeyAndOrderFront(nil) }
    }
}

/// Takes the keyboard as a borderless panel, with ⌘↩ and Escape in its fields too.
private final class PresetSheetPanel: NSPanel {
    var model: PresetSheetModel?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        // Escape in a field with an unfinished character of an input method takes that character back.
        if event.type == .keyDown, event.keyCode == 53, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            return MainActor.assumeIsolated { model?.escape() } ?? ()
        }
        if event.type == .scrollWheel, MainActor.assumeIsolated({ model?.scrolled(event, in: contentView) }) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.isCommandReturn {
            MainActor.assumeIsolated { model?.save() }
            return true
        }
        if firstResponder is NSTextView, let action = event.editingAction, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: The view

/// The name over two columns: the songs that the preset was made from with what they have in common, and the songs to add,
/// found by a search, played last, or the closest to the ones in it.
struct PresetSheetView: View {
    @ObservedObject var model: PresetSheetModel
    @ObservedObject private var download = ModelDownload.songSound
    @State private var deleting = false
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.renderingPreview) private var renderingPreview

    static let cover: CGFloat = 92

    private var palette: Palette { Palette.of(colorScheme) }
    private var preset: SongPreset { model.draft.preset }

    var body: some View {
        VStack(spacing: 0) {
            heading
            line
            PresetInstrumentsRow(model: model, palette: palette)
            line
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    songs
                    if !model.presets.ready, model.presets.wasRead {
                        AnalyzeCard(palette: palette, stacked: true).padding(.horizontal, 16).padding(.bottom, 14)
                    } else if !model.common.isEmpty {
                        line
                        common
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                Rectangle().fill(palette.ink.opacity(0.08)).frame(width: 1)
                suggestions
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity)
            line
            footer
        }
        .frame(width: PresetSheet.size.width, height: PresetSheet.size.height)
        .modifier(HUDBackground(tint: .current, scheme: colorScheme))
        .padding(PresetSheet.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { searching = true }
        .asksForSongModel($model.asking) { ModelDownload.songSound.start() }
        .alert("Delete \(quotedName(preset.name))?", isPresented: $deleting) {
            Button("Delete blend", role: .destructive) { model.delete() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var line: some View { Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 1) }

    private var heading: some View {
        HStack(spacing: 14) {
            PresetCoverView(preset: preset, side: Self.cover, palette: palette)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .shadow(color: .black.opacity(0.22), radius: 3, y: 1.5)
            VStack(alignment: .leading, spacing: 10) {
                field("Name", text: $model.name, size: 18, weight: .semibold)
                if PresetPainter.ready || renderingPreview { painting }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 120)
    }

    /// New cover, and what became of the last one.
    private var painting: some View {
        let running = PresetPainting.shared.running.contains(preset.id)
        return HStack(spacing: 6) {
            SheetButton(title: "New cover", enabled: model.canPaint, palette: palette) { model.paint() }
            if preset.art != nil, !running { RowButton(symbol: "eraser", label: "Remove painted cover", palette: palette) { model.removeArt() } }
            if let failure = PresetPainting.shared.failures[preset.id] { SheetNotice(text: failure, palette: palette) }
        }
    }

    /// A plain field. A render, which draws no AppKit view, gets the text it would hold.
    @ViewBuilder private func field(_ prompt: String, text: Binding<String>, size: CGFloat, weight: Font.Weight) -> some View {
        let font = Font.system(size: size, weight: weight, design: .rounded)
        if renderingPreview {
            Text(verbatim: text.wrappedValue.isEmpty ? prompt : text.wrappedValue)
                .font(font)
                .foregroundStyle(text.wrappedValue.isEmpty ? palette.muted.opacity(0.6) : palette.ink)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            TextField(prompt, text: text, prompt: Text(prompt).foregroundStyle(palette.muted.opacity(0.6)))
                .textFieldStyle(.plain)
                .font(font)
                .foregroundStyle(palette.ink)
        }
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(palette.muted.opacity(0.8))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: The songs of the preset

    private var songs: some View {
        list {
            title("Songs").padding(.horizontal, 8).padding(.bottom, 4)
            ForEach(preset.examples, id: \.sound) { example in
                let song = model.song(of: example)
                PresetSongRow(title: example.title, artist: example.artist, album: song?.album, song: song, model: model, covers: model.covers, palette: palette) {
                    RowButton(symbol: "minus.circle", label: "Remove \(quotedName(example.title))", palette: palette) { model.remove(example) }
                }
            }
            ForEach(model.waiting) { song in
                PresetSongRow(title: song.title, artist: song.artist, album: song.album, dimmed: true, song: song, model: model, covers: model.covers, palette: palette) {
                    if model.measuring == song.id || model.downloading {
                        ProgressView().controlSize(.mini)
                    } else {
                        notAnalyzed
                    }
                    RowButton(symbol: "minus.circle", label: "Remove \(quotedName(song.title))", palette: palette) { model.remove(song) }
                } action: {
                    model.retry(song)
                }
            }
            if !preset.isStarter, preset.examples.count + model.waiting.count < 3 {
                Text("3 to 5 songs work best")
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted.opacity(0.8))
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
            }
            judged("Excluded", preset.songs(.excluded), symbol: "arrow.uturn.backward", verb: "Allow")
            judged("Liked", model.liked, symbol: "minus.circle", verb: "Remove")
        }
    }

    /// The songs that were excluded or liked, the newest first, with a button that takes that back.
    @ViewBuilder private func judged(_ name: String, _ songs: [SongPreset.Example], symbol: String, verb: String) -> some View {
        if !songs.isEmpty {
            title(name).padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 4)
            ForEach(songs, id: \.sound) { example in
                let song = model.song(of: example)
                PresetSongRow(title: example.title, artist: example.artist, album: song?.album, song: song, model: model, covers: model.covers, palette: palette) {
                    RowButton(symbol: symbol, label: "\(verb) \(quotedName(example.title))", palette: palette) { withAnimation(.easeOut(duration: 0.2)) { model.forget(example) } }
                }
            }
        }
    }

    private var notAnalyzed: some View { state("Not analyzed") }

    /// Why a song isn't in the preset, before its buttons.
    private func state(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(palette.muted.opacity(0.8))
            .fixedSize()
    }

    private var common: some View {
        VStack(alignment: .leading, spacing: 9) {
            title("In common")
            ForEach(model.common) { row in PresetTraitBar(trait: row.trait, range: row.range, palette: palette) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .animation(.easeOut(duration: 0.2), value: model.common)
    }

    // MARK: The songs to add

    private var suggestions: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.muted)
                field("Add songs", text: $model.query, size: 12.5, weight: .medium)
                    .focused($searching)
                    .onSubmit { model.pickFirst() }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.ink.opacity(colorScheme == .light ? 0.05 : 0.06)))
            .padding(.horizontal, 12)
            .padding(.top, 12)
            list {
                if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    if model.found.isEmpty {
                        Text("No songs match")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    }
                    let first = model.found.first { !model.isPicked($0) }?.id
                    ForEach(model.found) { row($0, first: $0.id == first) }
                } else if !model.closest.isEmpty {
                    HStack(spacing: 8) {
                        title("Closest songs")
                        Spacer(minLength: 0)
                        if model.moreClosest {
                            Button("Refresh") { withAnimation(.easeOut(duration: 0.2)) { model.refreshClosest() } }
                                .buttonStyle(PillButtonStyle(palette: palette))
                                .focusable(false)
                        }
                    }
                    .frame(height: 18)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 4)
                    ForEach(model.closest) { row($0) }
                } else if !model.recent.isEmpty {
                    title("Recent").padding(.horizontal, 8).padding(.bottom, 4)
                    ForEach(model.recent) { row($0) }
                }
            }
        }
    }

    /// A song to add. `first` is the one that Return adds.
    private func row(_ song: PresetSheetModel.Song, first: Bool = false) -> some View {
        let picked = model.isPicked(song), measured = model.isMeasured(song), excluded = model.isExcluded(song)
        return PresetSongRow(title: song.title, artist: song.artist, album: song.album, dimmed: !measured && !picked || excluded, song: song, model: model, covers: model.covers, palette: palette) {
            if first { Keycap(text: "↩", palette: palette, small: true) }
            if picked {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.muted)
                    .frame(width: RowButton.size, height: RowButton.size)
            } else {
                if !measured { notAnalyzed } else if excluded { state("Excluded") }
                RowButton(symbol: "plus.circle", label: "Add \(quotedName(song.title))", palette: palette) { model.pick(song) }
                if measured, !excluded {
                    RowButton(symbol: "minus.circle.fill", label: "Exclude \(quotedName(song.title))", red: true, palette: palette) {
                        withAnimation(.easeOut(duration: 0.2)) { model.exclude(song) }
                    }
                }
            }
        } action: {
            if !picked { model.pick(song) }
        }
    }

    @ViewBuilder private func list(@ViewBuilder _ rows: () -> some View) -> some View {
        let stack = VStack(alignment: .leading, spacing: 1) { rows() }
            .padding(.horizontal, 8)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        if renderingPreview {
            // ImageRenderer draws no scroll view.
            stack.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
        } else {
            ScrollView(.vertical) { stack }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if !model.draft.isNew { SheetButton(title: "Delete blend", deletes: true, palette: palette) { deleting = true } }
            Spacer(minLength: 0)
            if model.warned { SheetNotice(text: "Unsaved changes", palette: palette) }
            SheetButton(title: "Cancel", key: "esc", palette: palette) { model.close() }
            SheetButton(title: "Save", key: "⌘↩", primary: true, enabled: model.draft.canSave, palette: palette) { model.save() }
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
    }
}

/// The instruments of the preset as circles, which work as the ones of a song in the HUD: a click keeps the songs with the
/// instrument out, an Option-click keeps only it, and a scroll or a drag up and down sets how much of it the songs have.
private struct PresetInstrumentsRow: View {
    @ObservedObject var model: PresetSheetModel
    let palette: Palette

    /// Room for a name on two lines, such as the ones of the guitars.
    static let height: CGFloat = 132

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("Instruments")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.muted.opacity(0.8))
                    .accessibilityAddTraits(.isHeader)
                if model.hasOwnInstruments {
                    Button("Reset") { model.resetInstruments() }
                        .buttonStyle(PillButtonStyle(palette: palette))
                        .focusable(false)
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 18)
            .padding(.horizontal, 16)
            HStack(alignment: .top, spacing: 0) {
                ForEach(SongTrait.instruments, id: \.self) { instrument in
                    ScrollLifted(region: .instrument(instrument), scroll: model.scroll, scale: 1.1, depth: 3.5) { lift, scrolling in
                        PresetInstrumentCircle(instrument: instrument, value: model.instruments[instrument] ?? 1, scrolling: scrolling, lift: lift, model: model, palette: palette)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 8)
        }
        .padding(.top, 11)
        .frame(height: Self.height, alignment: .top)
        .animation(.easeOut(duration: 0.15), value: model.hasOwnInstruments)
    }
}

private struct PresetInstrumentCircle: View {
    let instrument: SongTrait
    let value: Double
    let scrolling: Bool
    let lift: CGFloat
    let model: PresetSheetModel
    let palette: Palette
    /// The value that a drag began at. The click that ends a drag does nothing.
    @State private var dragged: Double?
    @State private var dragEnded = Date.distantPast

    var body: some View {
        let name = instrument.name.lowercased(), on = value > 0.005
        StemHalo(stem: instrument.stem, look: (instrument.short, instrument.symbol, "\(on ? "Skip" : "Allow") songs with \(name) · Only \(name) (⌥-click) · Reset (double-click)"),
                 key: 0, on: on, level: value <= 1 ? 0.3 * value : 0.3 + (value - 1), volume: value, adjusting: scrolling || dragged != nil, lift: lift,
                 palette: palette, compact: false) { only in
            guard dragged == nil, Date().timeIntervalSince(dragEnded) > 0.1 else { return }
            if only { model.only(instrument) } else { model.click(instrument) }
        }
        .focusable(false)
        .simultaneousGesture(DragGesture(minimumDistance: 4)
            .onChanged { drag in
                if dragged == nil { dragged = value }
                model.set(instrument, to: SongPreset.caught((dragged ?? value) - Double(drag.translation.height) / 150))
            }
            .onEnded { _ in
                dragged = nil
                dragEnded = Date()
            })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(instrument.name)
        .accessibilityValue("\(Int((value * 100).rounded()))%")
        .accessibilityAdjustableAction { model.set(instrument, to: SongPreset.caught(value + ($0 == .increment ? 0.1 : -0.1))) }
        .accessibilityAction { model.click(instrument) }
    }
}

/// A song of the sheet, with its cover and what can be done with it at the end of the row.
private struct PresetSongRow<Trailing: View>: View {
    let title: String
    let artist: String
    let album: MacAlbum?
    var dimmed = false
    /// The song that a click on the cover previews. Nil for one that isn't in the library.
    let song: PresetSheetModel.Song?
    let model: PresetSheetModel
    @ObservedObject var covers: CabinetCovers
    let palette: Palette
    @ViewBuilder let trailing: Trailing
    /// A click anywhere on the row. Nil for a row that only has its button.
    var action: (() -> Void)?
    @State private var hovering = false

    /// As tall as the two lines beside it.
    private static var cover: CGFloat { 30 }

    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 9) {
                cover
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink)
                    let failure = song.flatMap { song in model.preview.failure.flatMap { $0.id == song.id ? $0.text : nil } }
                    Text(verbatim: failure ?? artist)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.muted)
                }
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .opacity(dimmed ? 0.5 : 1)
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.ink.opacity(hovering && action != nil ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { action?() }
        .onHover { hovering = $0 }
        .onAppear { if let album { covers.requestTile(album) } }
    }

    /// The cover, with a play glyph while the pointer is over the row. A click on it previews the song.
    @ViewBuilder private var cover: some View {
        let plain = picture
            .frame(width: Self.cover, height: Self.cover)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        if let song {
            let on = model.preview.id == song.id, label = "\(on ? "Stop preview of" : "Preview") \(quotedName(title))"
            Button { model.togglePreview(song) } label: {
                plain
                    .overlay {
                        SongPreviewMark(preview: model.preview, id: song.id, side: Self.cover, idle: hovering)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(label)
            .accessibilityLabel(label)
        } else {
            plain
        }
    }

    @ViewBuilder private var picture: some View {
        if let album, let image = covers.tiles[album.id] ?? covers.clean[album.id] {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                palette.ink.opacity(0.08)
                Image(systemName: "music.note").font(.system(size: 11, weight: .regular)).foregroundStyle(palette.muted.opacity(0.5))
            }
        }
    }
}

/// The round button at the end of a song's row.
private struct RowButton: View {
    static let size: CGFloat = 22

    let symbol: String
    let label: String
    /// The filled minus that excludes a song.
    var red = false
    let palette: Palette
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let red = StripColors.solid(.red, colorScheme).fill
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(self.red ? AnyShapeStyle(red.opacity(hovering ? 1 : 0.8)) : AnyShapeStyle(hovering ? palette.ink : palette.muted.opacity(0.7)))
                .frame(width: Self.size, height: Self.size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Where the songs of a preset stand in a trait: a bar as wide as the library, with their range on it.
private struct PresetTraitBar: View {
    let trait: SongTrait
    let range: SongPreset.Range
    let palette: Palette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let from = max(range.middle - range.spread, 0), to = min(range.middle + range.spread, 1)
        HStack(spacing: 12) {
            Text(verbatim: trait.name)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .frame(width: 104, alignment: .leading)
            GeometryReader { room in
                Capsule().fill(palette.ink.opacity(0.08))
                    .overlay(alignment: .leading) {
                        let width = max(room.size.width * (to - from), 6)
                        Capsule().fill(StripColors.solid(.honey, colorScheme).fill.opacity(0.75))
                            .frame(width: width)
                            .offset(x: min(room.size.width * from, room.size.width - width))
                    }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(trait.name)
        .accessibilityValue(range.middle < 0.34 ? "Low" : range.middle > 0.66 ? "High" : "Medium")
    }
}
