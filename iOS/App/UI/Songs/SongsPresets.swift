import SwiftUI

/// The preset that the preset screen edits.
struct PresetDraft: Identifiable {
    let id = UUID()
    var preset: SongPreset
    var isNew = false
    /// A song to add once it is measured, from Add to preset in its menu.
    var adding: Song?
}

extension SongsState {
    /// Plays a new queue of a preset and turns the page to the record. The preset that plays only turns the page, as the
    /// album that plays does.
    func playPreset(_ preset: SongPreset) {
        if model.player.context == .preset(id: preset.id), model.player.song != nil, model.player.activity?.failed != true { return flipToPlayer() }
        guard model.playPreset(preset.id) else { return Haptics.warning() }
        model.face = .player
    }

    func editPreset(_ preset: SongPreset) {
        Haptics.tap()
        presetDraft = PresetDraft(preset: preset)
    }

    /// New preset, from the controls or with the song whose menu it was picked in.
    func newPreset(with song: Song? = nil) {
        Haptics.tap()
        presetDraft = PresetDraft(preset: SongPreset(name: ""), isNew: true, adding: song)
    }

    /// Add to preset in a song's menu. A song that isn't measured yet waits for it on the preset's screen.
    func add(_ song: Song, to preset: SongPreset) {
        guard let example = model.example(song) else {
            presetDraft = PresetDraft(preset: preset, adding: song)
            return
        }
        guard !preset.examples.contains(where: { $0.sound == example.sound }) else { return show(SongsToast(text: "Already in \(quotedName(preset.name))")) }
        var changed = preset
        changed.examples.append(example)
        model.presets.save(changed)
        Haptics.tap()
        show(SongsToast(text: "Added to \(quotedName(preset.name))"))
    }

    func deletePreset(_ id: String) {
        Haptics.tap()
        model.presets.remove(id)
    }
}

/// Add to preset in the menu of a song.
struct SongsPresetMenu: View {
    let song: Song
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Button { state.newPreset(with: song) } label: { Label("New preset", systemImage: "plus") }
            Divider()
            ForEach(model.presets.list.shown.reversed()) { preset in
                Button { state.add(song, to: preset) } label: { Text(verbatim: preset.name) }
            }
        } label: {
            Label("Add to preset", systemImage: "dial.medium")
        }
    }
}

/// A preset in the grid. A tap plays it, and a long press opens its screen.
struct SongsPresetTile: View {
    let preset: SongPreset
    let layout: SongsSleeveLayout
    let state: SongsState
    @Environment(AppModel.self) private var model
    @State private var longPressed = false

    var body: some View {
        let playing = model.player.context == .preset(id: preset.id) && model.player.song != nil
        Button {
            guard !longPressed else {
                longPressed = false
                return
            }
            state.playPreset(preset)
        } label: {
            PresetTileFace(preset: preset, layout: layout, playing: playing)
                .contentShape(Rectangle())
        }
        .buttonStyle(SongsPressStyle())
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
            // The tap that ends a long press doesn't play the preset.
            longPressed = true
            state.editPreset(preset)
            Task {
                try? await Task.sleep(for: .seconds(1))
                longPressed = false
            }
        })
        .accessibilityLabel(preset.name)
        .accessibilityValue("Preset")
        .accessibilityAddTraits(playing ? .isSelected : [])
        .accessibilityAction(named: "Edit preset") { state.editPreset(preset) }
        .accessibilityAction(named: "Delete preset") { state.deletePreset(preset.id) }
        .accessibilityIdentifier("preset-tile.\(preset.name)")
    }
}
