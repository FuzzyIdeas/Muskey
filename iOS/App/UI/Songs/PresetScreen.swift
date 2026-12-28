import SwiftUI

/// New preset and Edit preset: the preset's name, the songs that it was made from, what they have in common, and the songs of
/// the library that sound the closest to them, each of which can join them or be excluded. The ranges and the closest songs
/// change with every song added, removed or excluded. Under them are the songs that were excluded and the ones that were liked
/// while they played.
struct PresetScreen: View {
    let state: SongsState
    let isNew: Bool
    @State private var preset: SongPreset
    /// Songs picked before they were measured.
    @State private var waiting: [Song] = []
    @State private var found = Found()
    @State private var deleting = false
    @State private var saved = false
    @FocusState private var naming: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private struct Found: Equatable {
        struct Row: Equatable {
            let trait: SongTrait
            let range: SongPreset.Range
        }

        var common: [Row] = []
        var closest = PresetMixer.Closest()
    }

    /// The songs that Refresh took off Closest songs, by the marks of their measures.
    @State private var passed: Set<String> = []

    /// How much of each instrument the preset wants, as its circles show it.
    @State private var instruments: [SongTrait: Double] = [:]
    /// The songs that sound the closest follow a slide a few times a second.
    @State private var following: Task<Void, Never>?

    init(draft: PresetDraft, state: SongsState) {
        self.state = state
        isNew = draft.isNew
        _preset = State(initialValue: draft.preset)
        _waiting = State(initialValue: draft.adding.map { [$0] } ?? [])
    }

    private var name: String { preset.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !name.isEmpty && preset.hasWishes }

    var body: some View {
        NavigationStack {
            List {
                heading
                songs
                if model.sounds.ready {
                    circles
                    if !found.common.isEmpty { common }
                    if !found.closest.songs.isEmpty { closest }
                } else {
                    analyze
                }
                if !excluded.isEmpty { judged(excluded, .excluded) }
                if !liked.isEmpty { judged(liked, .liked) }
                if !isNew { delete }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isNew ? "New blend" : "Edit blend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                        .accessibilityIdentifier("preset-save")
                }
            }
        }
        .tint(Theme.honeyText)
        .onDisappear {
            model.preview.stop()
            if !saved { PresetPainting.shared.cancel(preset.id) }
            PresetPainting.shared.forget(preset.id)
        }
        .onAppear {
            measureWaiting()
            refresh()
        }
        .onChange(of: preset.examples) { refresh() }
        .onChange(of: preset.verdicts) { refresh() }
        .onChange(of: preset.instruments) { follow() }
        .onChange(of: model.sounds.library?.count) {
            measureWaiting(asks: false)
            refresh()
        }
        .accessibilityIdentifier("preset-screen")
    }

    private func save() {
        var saved = preset
        saved.name = name
        model.presets.save(saved)
        // A cover that is still painted goes to the saved preset.
        self.saved = true
        PresetPainting.shared.hand(preset.id) { [presets = model.presets, id = preset.id] in presets.take($0, for: id) }
        Haptics.tap()
        dismiss()
    }

    // MARK: Sections

    private var heading: some View {
        Section {
            HStack(spacing: 16) {
                PresetCoverView(preset: preset, side: model.canPaintCovers ? 116 : 72, radius: model.canPaintCovers ? 14 : 10)
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Name", text: $preset.name)
                        .font(Theme.font(20, .semibold))
                        .foregroundStyle(Theme.ink)
                        .focused($naming)
                        .submitLabel(.done)
                        .accessibilityIdentifier("preset-name")
                    if model.canPaintCovers { painting }
                }
            }
            .padding(.vertical, 6)
            .listRowBackground(Theme.card)
        }
    }

    /// New cover, and what became of the last one.
    private var painting: some View {
        let running = PresetPainting.shared.running.contains(preset.id), failure = PresetPainting.shared.failures[preset.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                SongsCapsuleButton(title: "New cover", systemImage: "paintbrush.fill", height: 34) {
                    Haptics.tap()
                    var draft = preset
                    draft.name = name
                    model.paintCover(draft) { art in withAnimation(.easeOut(duration: 0.3)) { preset.art = art } }
                }
                .disabled(running || name.isEmpty)
                .accessibilityValue(running ? "Painting" : "")
                .accessibilityIdentifier("preset-new-cover")
                if preset.art != nil, !running {
                    Button {
                        Haptics.tap()
                        withAnimation(.easeOut(duration: 0.3)) { preset.art = nil }
                    } label: {
                        Image(systemName: "eraser")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 40, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove painted cover")
                    .accessibilityIdentifier("preset-remove-cover")
                }
            }
            if let failure {
                Text(verbatim: failure)
                    .font(Theme.font(13, .medium))
                    .foregroundStyle(Theme.failedText)
            }
        }
    }

    private var songs: some View {
        Section {
            ForEach(Array(preset.examples.enumerated()), id: \.offset) { index, example in
                PresetSongRow(song: song(of: example), title: example.title, artist: example.artist) {
                    Button {
                        Haptics.tap()
                        withAnimation { _ = preset.examples.remove(at: index) }
                    } label: {
                        Image(systemName: "minus.circle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Theme.muted.opacity(0.7))
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(example.title)")
                }
                .swipeActions(edge: .trailing) {
                    Button("Remove", role: .destructive) { withAnimation { _ = preset.examples.remove(at: index) } }
                        .tint(SongsTints.remove)
                }
            }
            ForEach(waiting) { song in
                PresetSongRow(song: song, title: song.title, artist: song.artist) {
                    if model.keys.isQueued(song.id) || model.analysisModelComing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Not analyzed")
                            .font(Theme.font(13, .medium))
                            .foregroundStyle(Theme.muted.opacity(0.7))
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button("Remove", role: .destructive) { waiting.removeAll { $0.id == song.id } }
                        .tint(SongsTints.remove)
                }
            }
            NavigationLink {
                PresetSongPicker(preset: $preset, add: { add($0) }, exclude: { exclude($0) })
            } label: {
                Label("Add songs", systemImage: "plus")
                    .font(Theme.font(16, .medium))
                    .foregroundStyle(Theme.honeyText)
            }
            .listRowBackground(Theme.card)
            .accessibilityIdentifier("preset-add-songs")
        } header: {
            SongsHeader("Songs")
        } footer: {
            if !preset.isStarter, preset.examples.count + waiting.count < 3 {
                Text("3 to 5 songs work best")
                    .font(Theme.font(13, .medium))
                    .foregroundStyle(Theme.muted.opacity(0.8))
            }
        }
    }

    /// The instruments as the circles of the player, five in a row. A tap keeps the songs with an instrument out, a slide up
    /// or down sets how much of it the songs have, and a hold keeps only it.
    private var circles: some View {
        let own = preset.instruments != preset.ownInstruments
        return Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5), spacing: 14) {
                ForEach(SongTrait.instruments, id: \.self) { instrument in
                    let value = instruments[instrument] ?? 1
                    InstrumentSlide(volume: Float(value), inList: true, set: { preset.set(instrument, to: SongPreset.caught(Double($0))) }, tap: {
                        preset.toggle(instrument, at: value)
                        return true
                    }, reset: { preset.reset(instrument) }, hold: { preset.only(instrument) }) { sliding, pressed in
                        StemCircleFace(stem: instrument.stem, look: (instrument.short, instrument.symbol), volume: Float(value), adjusting: sliding, pressed: pressed) { _, _ in
                            EmptyView()
                        }
                    }
                    .accessibilityLabel(instrument.name)
                    .accessibilityIdentifier("preset-instrument-\(instrument.rawValue)")
                }
            }
            .padding(.vertical, 8)
            .listRowInsets(EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
            .listRowBackground(Theme.card)
        } header: {
            SongsHeader("Instruments") {
                Button("Reset") {
                    Haptics.tap()
                    preset.instruments = preset.ownInstruments
                }
                .font(Theme.font(13, .semibold))
                .foregroundStyle(Theme.honeyText)
                .opacity(own ? 1 : 0)
                .disabled(!own)
                .accessibilityHidden(!own)
                .accessibilityIdentifier("preset-instruments-reset")
            }
        }
    }

    private var common: some View {
        Section {
            VStack(spacing: 12) {
                ForEach(found.common, id: \.trait) { row in PresetTraitBar(trait: row.trait, range: row.range) }
            }
            .padding(.vertical, 8)
            .listRowBackground(Theme.card)
        } header: {
            SongsHeader("In common")
        }
    }

    private var closest: some View {
        Section {
            ForEach(found.closest.songs.compactMap { model.library.song(id: $0) }) { song in
                PresetSongRow(song: song, title: song.title, artist: song.artist) {
                    Button { add(song) } label: {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Theme.honeyText)
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add \(song.title) to blend")
                    PresetExcludeButton(title: song.title) { exclude(song) }
                }
            }
        } header: {
            SongsHeader("Closest songs") {
                if found.closest.more {
                    Button("Refresh") {
                        Haptics.tap()
                        passed.formUnion(found.closest.songs.compactMap(mark))
                        refresh()
                    }
                    .font(Theme.font(13, .semibold))
                    .foregroundStyle(Theme.honeyText)
                    .accessibilityIdentifier("preset-closest-refresh")
                }
            }
        }
    }

    private var excluded: [SongPreset.Example] { preset.songs(.excluded) }

    /// A liked song that became an example is under Songs.
    private var liked: [SongPreset.Example] { preset.songs(.liked).filter { song in !preset.examples.contains { $0.mark == song.mark } } }

    /// The excluded songs or the liked ones, the newest first, each with a button that takes that back.
    private func judged(_ songs: [SongPreset.Example], _ kind: SongPreset.Verdict.Kind) -> some View {
        let excluded = kind == .excluded
        return Section {
            ForEach(songs, id: \.sound) { example in
                let label = excluded ? "Allow" : "Remove"
                PresetSongRow(song: song(of: example), title: example.title, artist: example.artist) {
                    Button {
                        Haptics.tap()
                        withAnimation { preset.judge(example, nil) }
                    } label: {
                        Image(systemName: excluded ? "arrow.uturn.backward" : "minus.circle")
                            .font(.system(size: excluded ? 17 : 20, weight: .medium))
                            .foregroundStyle(Theme.muted.opacity(0.7))
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(label) \(example.title)")
                    .accessibilityIdentifier("preset-\(excluded ? "allow" : "unlike").\(example.title)")
                }
                .swipeActions(edge: .trailing) {
                    Button(label, role: excluded ? nil : .destructive) { withAnimation { preset.judge(example, nil) } }
                        .tint(excluded ? SongsTints.keep : SongsTints.remove)
                }
            }
        } header: {
            SongsHeader(excluded ? "Excluded" : "Liked")
        }
    }

    /// Takes the place of what the songs have in common until the library is measured.
    private var analyze: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                AnalyzeLibraryRow()
                Text("Blends compare how songs sound")
                    .font(Theme.font(13, .medium))
                    .foregroundStyle(Theme.muted.opacity(0.8))
            }
            .padding(.vertical, 4)
            .listRowBackground(Theme.card)
        }
    }

    private var delete: some View {
        Section {
            Button(role: .destructive) { deleting = true } label: {
                Text("Delete blend")
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(Theme.failedText)
            }
            .listRowBackground(Theme.card)
            .confirmationDialog("Delete \(quotedName(preset.name))?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Delete blend", role: .destructive) {
                    state.deletePreset(preset.id)
                    dismiss()
                }
            }
            .accessibilityIdentifier("preset-delete")
        }
    }

    // MARK: Songs

    private func add(_ song: Song) {
        guard let example = model.example(song) else {
            if !waiting.contains(where: { $0.id == song.id }) { waiting.append(song) }
            return measureWaiting()
        }
        guard !preset.examples.contains(where: { $0.mark == example.mark }) else { return }
        Haptics.tap()
        withAnimation { preset.add(example) }
        // The first song names a preset that has no name yet, so that it can be saved at once.
        if name.isEmpty, isNew { preset.name = "Like \(quotedName(song.title))" }
    }

    /// Keeps a song out of the preset. It goes to Excluded, and another song takes its place under Closest songs.
    private func exclude(_ song: Song) {
        guard let example = model.example(song) else { return }
        Haptics.tap()
        withAnimation { preset.judge(example, .excluded) }
    }

    /// Adds the songs that were measured meanwhile, and measures the others.
    private func measureWaiting(asks: Bool = true) {
        let measured = waiting.filter { model.example($0) != nil }
        waiting.removeAll { song in measured.contains { $0.id == song.id } }
        for song in measured { add(song) }
        if asks, !waiting.isEmpty { model.analyze(waiting, asksAgain: true) }
    }

    /// The song of the library that an example is, for its cover.
    private func song(of example: SongPreset.Example) -> Song? {
        model.library.artists.first { $0.name == example.artist }?.albums.lazy.flatMap(\.songs).first { $0.title == example.title }
            ?? model.library.artists.lazy.flatMap(\.albums).flatMap(\.songs).first { $0.title == example.title && $0.artist == example.artist }
    }

    /// The circles change at once, and the songs a moment later.
    private func follow() {
        instruments = PresetMixer.instruments(of: preset, in: model.sounds.library)
        guard following == nil else { return }
        following = Task {
            try? await Task.sleep(for: .milliseconds(200))
            following = nil
            refresh()
        }
    }

    private func refresh() {
        instruments = PresetMixer.instruments(of: preset, in: model.sounds.library)
        guard let library = model.sounds.library, model.sounds.ready, preset.hasWishes else { return found = Found() }
        var new = Found()
        new.common = PresetMixer.telling(preset, in: library).map { Found.Row(trait: $0.trait, range: $0.range) }
        new.closest = PresetMixer.closest(to: preset, in: library, passed: &passed, names: model.names(for: preset.id)) { id in
            model.library.song(id: id).flatMap(model.sounds.sound)
        }
        withAnimation(.easeOut(duration: 0.25)) { found = new }
        // A preview of a song that left the lists ends, since nothing would stop it.
        if let heard = model.preview.id, !new.closest.songs.contains(heard), !waiting.contains(where: { $0.id == heard }),
           !(preset.examples + excluded + liked).contains(where: { song(of: $0)?.id == heard }) { model.preview.stop() }
    }

    private func mark(_ id: String) -> String? {
        model.library.song(id: id).flatMap(model.sounds.sound).map { String(SongSound.mark($0)) }
    }
}

/// The red minus at the end of a song's row, which keeps the song out of the preset.
private struct PresetExcludeButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .font(.system(size: 20, weight: .medium))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color(.systemBackground), Theme.redText)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Exclude \(title)")
        .accessibilityIdentifier("preset-exclude.\(title)")
    }
}

/// A song of the preset screen, with a control on the right. A tap on the song previews it, or only a tap on its cover where
/// the rest of the row picks the song.
private struct PresetSongRow<Trailing: View>: View {
    let song: Song?
    let title: String
    let artist: String
    var picked = false
    var pick: (() -> Void)?
    /// Keeps the song out of the preset, from a button after the part of the row that picks it.
    var exclude: (() -> Void)?
    @ViewBuilder let trailing: Trailing
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            if let song, pick == nil {
                previews(song) { HStack(spacing: 12) { cover; words } }
                trailing
            } else {
                if let song { previews(song) { cover } } else { cover }
                Button { pick?() } label: {
                    HStack(spacing: 0) { words.padding(.leading, 12); trailing }
                        .contentShape(Rectangle())
                }
                .buttonStyle(SongsPressStyle())
                .allowsHitTesting(pick != nil)
                .accessibilityAddTraits(picked ? .isSelected : [])
                .accessibilityIdentifier(pick == nil ? "" : "preset-pick.\(title)")
                if let exclude { PresetExcludeButton(title: title, action: exclude) }
            }
        }
        .listRowBackground(Theme.card)
    }

    private func previews(_ song: Song, @ViewBuilder _ label: () -> some View) -> some View {
        Button {
            Haptics.tap()
            model.togglePreview(song)
        } label: { label().contentShape(Rectangle()) }
            .buttonStyle(SongsPressStyle())
            .accessibilityLabel(pick == nil ? "\(title), \(artist)" : "Preview \(title)")
            .accessibilityValue(model.preview.id == song.id ? "Preview playing" : "")
            .accessibilityHint(pick == nil ? "Preview" : "")
            .accessibilityIdentifier("preset-preview.\(title)")
    }

    private var cover: some View {
        SongsCover(song: song, size: 40, radius: 9)
            .overlay {
                if let song {
                    SongPreviewMark(preview: model.preview, id: song.id, side: 40).clipShape(.rect(cornerRadius: 9, style: .continuous))
                }
            }
    }

    private var words: some View {
        let failure = song.flatMap { song in model.preview.failure.flatMap { $0.id == song.id ? $0.text : nil } }
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(Theme.font(16, .medium))
                .foregroundStyle(Theme.ink)
            Text(verbatim: failure ?? artist)
                .font(Theme.font(14, .medium))
                .foregroundStyle(failure == nil ? Theme.muted.opacity(0.8) : Theme.failedText)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 8)
    }
}

/// Where the songs of a preset stand in a trait: a bar as wide as the library, with their range on it.
private struct PresetTraitBar: View {
    let trait: SongTrait
    let range: SongPreset.Range

    var body: some View {
        let from = max(range.middle - range.spread, 0), to = min(range.middle + range.spread, 1)
        HStack(spacing: 14) {
            Text(verbatim: trait.name)
                .font(Theme.font(15, .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .frame(width: 128, alignment: .leading)
            GeometryReader { room in
                Capsule().fill(Theme.fill)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Theme.honeyBar)
                            .frame(width: max(room.size.width * (to - from), 8))
                            .offset(x: room.size.width * from)
                    }
            }
            .frame(height: 8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(trait.name)
        .accessibilityValue(range.middle < 0.34 ? "Low" : range.middle > 0.66 ? "High" : "Medium")
    }
}

/// Add songs: the library's songs with a search bar, where each tap adds one, also one that was excluded, and the red minus
/// excludes one.
private struct PresetSongPicker: View {
    @Binding var preset: SongPreset
    let add: (Song) -> Void
    let exclude: (Song) -> Void
    @State private var query = ""
    @State private var added: Set<String> = []
    @Environment(AppModel.self) private var model

    private var songs: [Song] {
        let found = query.trimmingCharacters(in: .whitespaces).isEmpty ? model.library.recents
            : model.find(query).compactMap { if case let .song(song) = $0.hit { song } else { nil } }
        var seen = Set<String>()
        return found.filter { !$0.isStream && seen.insert($0.id).inserted }.prefix(200).map { $0 }
    }

    var body: some View {
        List {
            ForEach(songs) { song in
                let sound = model.sounds.sound(of: song)
                let excluded = sound.flatMap(preset.verdict) == .excluded
                // A song that isn't measured yet joins the preset later.
                let on = sound.map { sound in preset.examples.contains { $0.mark == SongSound.mark(sound) } } ?? added.contains(song.id)
                PresetSongRow(song: song, title: song.title, artist: song.artist, picked: on, pick: {
                    guard !on else { return }
                    added.insert(song.id)
                    add(song)
                }, exclude: on || excluded || sound == nil ? nil : { exclude(song) }) {
                    if on {
                        Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.honeyText)
                    } else if excluded {
                        HStack(spacing: 8) {
                            Text("Excluded").font(Theme.font(13, .medium)).foregroundStyle(Theme.muted.opacity(0.7))
                            Image(systemName: "plus.circle").font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.honeyText)
                        }
                    } else if sound == nil {
                        Text("Not analyzed").font(Theme.font(13, .medium)).foregroundStyle(Theme.muted.opacity(0.7))
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("Add songs")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs")
        .autocorrectionDisabled()
        .onDisappear { model.preview.stop() }
    }
}

/// Analyze library: how many songs are measured, and the button that measures the rest, on the Mac or on this device.
struct AnalyzeLibraryRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let running = model.analyzingLibrary
        let mac = model.macAnalysis
        // The Mac counts its own library, which holds the songs that sync with it, and has more to measure in them when it can
        // separate their instruments.
        let more = model.sounds.measured >= model.sounds.total && mac.map { $0.installed && $0.done < $0.total } == true
        let counts = mac.flatMap { $0.running || more ? $0 : nil }
        let done = counts?.done ?? model.sounds.measured
        let total = counts?.total ?? model.sounds.total
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Analyze library")
                    .foregroundStyle(Theme.ink)
                if total > 0 {
                    Text(verbatim: "\(spacedCount(done)) of \(spacedCount(total)) songs")
                        .font(Theme.font(13, .medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted.opacity(0.8))
                }
            }
            Spacer(minLength: 8)
            if running { ProgressView().controlSize(.small) }
            if running || total == 0 || done < total {
                Button(running ? "Stop" : "Analyze") {
                    Haptics.tap()
                    if running { model.stopAnalyzingLibrary() } else { model.analyzeLibrary() }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(Theme.honeyText)
                .accessibilityIdentifier("analyze-library")
            }
        }
        .task { await model.checkMacAnalysis() }
    }
}
