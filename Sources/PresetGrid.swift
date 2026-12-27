import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// The drawn covers of the presets. A cover is drawn off the main thread, and a preset that changed keeps the cover it had
/// until the new one is drawn.
@MainActor final class PresetPictures: ObservableObject {
    static let shared = PresetPictures()

    private struct Key: Hashable {
        let id: String
        let pixels: Int
    }

    /// What a cover is drawn from.
    private struct Source: Equatable {
        let sounds: [String]
        let ranges: [SongTrait: SongPreset.Range]
        let art: String?
        /// A picture that came from another device after its preset draws the cover again.
        let arrivals: Int

        init(_ preset: SongPreset) {
            sounds = preset.examples.map(\.sound)
            ranges = preset.ranges
            art = preset.art?.id
            arrivals = art == nil ? 0 : PresetArt.arrivals
        }
    }

    @Published private var pictures: [Key: (source: Source, image: NSImage)] = [:]
    private var drawing: [Key: Source] = [:]
    private var watch: AnyCancellable?

    init() {
        watch = NotificationCenter.default.publisher(for: PresetArt.arrived).sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func picture(of preset: SongPreset, pixels: Int) -> NSImage? {
        let key = Key(id: preset.id, pixels: pixels), source = Source(preset)
        let kept = pictures[key]
        if kept?.source != source, drawing[key] != source {
            drawing[key] = source
            Task {
                let image = await Task.detached(priority: .userInitiated) { Self.draw(preset, pixels: pixels) }.value
                // The preset changed again while its cover was drawn.
                guard drawing[key] == source else { return }
                drawing[key] = nil
                // Covers of deleted presets, and of drafts that were cancelled.
                if pictures.count > 100 { pictures = [:] }
                if let image { pictures[key] = (source, CabinetCovers.image(image)) }
            }
        }
        return kept?.image
    }

    nonisolated private static func draw(_ preset: SongPreset, pixels: Int) -> CGImage? {
        PresetCover.draw(PresetCover.Look(preset), name: nil, pixels: pixels)
    }

    /// Draws the cover at once, for renders.
    func prepare(_ preset: SongPreset, pixels: Int) {
        guard let image = Self.draw(preset, pixels: pixels) else { return }
        pictures[Key(id: preset.id, pixels: pixels)] = (Source(preset), CabinetCovers.image(image))
    }
}

/// A preset's cover at a size in points, without its name.
struct PresetCoverView: View {
    let preset: SongPreset
    let side: CGFloat
    let palette: Palette
    @ObservedObject private var pictures = PresetPictures.shared

    /// Twice the points, for Retina screens.
    static func pixels(_ side: CGFloat) -> Int { Int(side * 2) }

    var body: some View {
        ZStack {
            palette.ink.opacity(0.08)
            if let image = pictures.picture(of: preset, pixels: Self.pixels(side)) {
                Image(nsImage: image).resizable().interpolation(.high)
            }
        }
        .overlay {
            if PresetPainting.shared.running.contains(preset.id) {
                ZStack {
                    Color.black.opacity(0.35)
                    ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// Presets in the library: the presets as covers in rows, the newest first, with Muskey's after them. A click plays a new
/// queue of songs that match. Until enough songs are measured, Analyze library takes their place.
struct PresetGrid: View {
    @ObservedObject var model: AlbumCabinetModel
    let palette: Palette
    @Environment(\.renderingPreview) private var renderingPreview
    @State private var hovered: String? = Self.previewHover
    /// The preset that Delete preset asks about, which keeps its name in the question while that closes.
    @State private var deleting: SongPreset?
    @State private var asking = false

    /// As many columns as fill the glass, which has no column of songs beside them.
    static let columns = 7
    /// The preset under the pointer in renders.
    static var previewHover: String?

    private var presets: LibraryPresets { model.presets }

    var body: some View {
        Group {
            if presets.ready, presets.newestFirst.isEmpty {
                Text("No presets")
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if presets.ready {
                grid
            } else if presets.wasRead {
                analyze
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("Delete \(quotedName(deleting?.name ?? ""))?", isPresented: $asking, presenting: deleting) { preset in
            Button("Delete preset", role: .destructive) { model.deletePreset(preset) }
            Button("Cancel", role: .cancel) {}
        }
        // The keys over the HUD are let go while the question shows, as they are for a menu.
        .onChange(of: asking) { model.menuShown(asking) }
    }

    private func askToDelete(_ preset: SongPreset) {
        deleting = preset
        asking = true
    }

    private var analyze: some View {
        VStack(spacing: 14) {
            Image(systemName: "dial.medium")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(palette.muted.opacity(0.6))
            Text("Presets compare how songs sound")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
            AnalyzeCard(palette: palette)
                .frame(width: 440)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var grid: some View {
        if renderingPreview {
            // ImageRenderer draws no scroll view.
            tiles.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
        } else {
            ScrollViewReader { reader in
                ScrollView(.vertical) { tiles }
                    .modifier(ReportsRowsUnderTitleRow())
                    .onChange(of: model.pickedPreset) { _, id in
                        if let id { scroll(reader, to: id, revealed: false) }
                    }
            }
            .keepsDrag()
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: gridColumns(Self.columns), alignment: .center, spacing: CabinetGrid.rowSpacing) {
            ForEach(presets.newestFirst) { tile($0).id($0.id) }
        }
        .padding(.vertical, 10)
    }

    private func tile(_ preset: SongPreset) -> some View {
        let over = hovered == preset.id
        let playing = model.playingPreset == preset.id
        return CabinetTile(on: model.pickedPreset == preset.id, over: over, plays: over, palette: palette) {
            PresetCoverView(preset: preset, side: CabinetGrid.cover, palette: palette)
                .overlay(alignment: .bottom) {
                    // Why New cover in the menu gave no picture, until the next click on the preset.
                    if let failure = PresetPainting.shared.failures[preset.id] {
                        Text(failure)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .frame(height: 20)
                            .background(Capsule().fill(.black.opacity(0.6)))
                            .padding(.bottom, 6)
                    }
                }
        } corner: {
            if over {
                EditPresetButton { model.editPreset(preset) }
            } else if playing {
                CabinetPlayingBars(playing: model.playerPlays, color: .white)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(.black.opacity(0.45)))
            }
        } names: {
            // Room for two lines under every cover, so the rows keep their height whatever the presets are called.
            Text(verbatim: preset.name)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
                .lineLimit(2, reservesSpace: true)
        }
        .onTapGesture { model.play(preset) }
        // The leave reads what is hovered now, since the pointer can enter and leave before the grid draws again.
        .onHover { hovered = $0 ? preset.id : hovered == preset.id ? nil : hovered }
        .overlay { if !renderingPreview { RightClick { event, view in menu(preset, event: event, in: view) } } }
        .help(preset.name)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(playing ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.play(preset) }
        .accessibilityAction(named: "Edit preset") { model.editPreset(preset) }
        .accessibilityAction(named: "New cover") { if PresetPainter.ready { presets.paint(preset) } }
        .accessibilityAction(named: "Delete preset") { askToDelete(preset) }
    }

    private func menu(_ preset: SongPreset, event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(TagMenuItem("Play") { model.play(preset) })
        let edit = TagMenuItem("Edit preset") { model.editPreset(preset) }
        edit.keyEquivalent = "i"
        edit.keyEquivalentModifierMask = .command
        menu.addItem(edit)
        if PresetPainter.ready {
            let paint = TagMenuItem("New cover") { presets.paint(preset) }
            paint.isEnabled = !PresetPainting.shared.running.contains(preset.id)
            menu.addItem(paint)
        }
        menu.addItem(.separator())
        menu.addItem(TagMenuItem("Delete preset") { askToDelete(preset) })
        model.menuShown(true)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        model.menuShown(false)
    }
}

/// Edit preset in the corner of a cover under the pointer, white on a dark circle like the play button in its middle.
private struct EditPresetButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Circle().fill(.black.opacity(hovering ? 0.6 : 0.45)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .help("Edit preset")
        .accessibilityLabel("Edit preset")
    }
}

/// Analyze library on a card, where presets have too few measured songs to pick from.
struct AnalyzeCard: View {
    let palette: Palette
    /// The controls go under the name in a narrow place.
    var stacked = false

    var body: some View {
        AnalyzeLibraryRow()
            .labeledContentStyle(Spread(stacked: stacked))
            .font(.system(size: 12.5, weight: .medium, design: .rounded))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.ink.opacity(0.06)))
    }

    /// The name and the controls at the two ends of the row, as a form lays them out.
    private struct Spread: LabeledContentStyle {
        let stacked: Bool

        func makeBody(configuration: Configuration) -> some View {
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                configuration.label.frame(maxWidth: stacked ? nil : .infinity, alignment: .leading)
                configuration.content.fixedSize(horizontal: !stacked, vertical: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: Actions

extension AlbumCabinetModel {
    /// A click on a preset, Play in its menu, or Return: a new queue of songs that match, also for the preset that plays.
    func play(_ preset: SongPreset) {
        PresetPainting.shared.forget(preset.id)
        pickedPreset = preset.id
        playPreset(preset)
    }

    func deletePreset(_ preset: SongPreset) {
        if pickedPreset == preset.id { pickedPreset = nil }
        log("presets: a preset was deleted")
        presets.change { $0.remove(preset.id) }
    }

    /// The preset that the arrows picked, or the one clicked last.
    var presetPicked: SongPreset? { presets.newestFirst.first { $0.id == pickedPreset } }

    /// The keys of Presets: the arrows pick a preset, a row at a time with ↑ and ↓, Home and End go to the first and the last,
    /// and Return plays the one picked.
    func handlePresetsKey(_ code: Int) -> Bool {
        let shown = presets.newestFirst
        func step(_ by: Int) {
            guard !shown.isEmpty else { return }
            // From no preset picked, the keys that go on pick the first one and the keys that go back the last.
            guard let at = shown.firstIndex(where: { $0.id == pickedPreset }) else { return pickedPreset = (by > 0 ? shown.first : shown.last)?.id }
            pickedPreset = shown[min(max(at + by, 0), shown.count - 1)].id
        }
        switch code {
        case kVK_LeftArrow: step(-1)
        case kVK_RightArrow: step(1)
        case kVK_UpArrow: step(-PresetGrid.columns)
        case kVK_DownArrow: step(PresetGrid.columns)
        case kVK_Home: pickedPreset = shown.first?.id
        case kVK_End: pickedPreset = shown.last?.id
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard let preset = presetPicked else { return false }
            play(preset)
        default: return false
        }
        return true
    }

    /// Add to preset in the menu of songs, as Add to Playlist is there. Songs that aren't measured yet open the preset in its
    /// editor, which measures them.
    func add(_ songs: [MacAlbum.Song], to preset: SongPreset) {
        let examples = songs.compactMap { presets.example($0.url.path) }
        guard examples.count == songs.count else { return editPreset(PresetDraft(preset), adding: songs.map(\.url.path)) }
        var draft = PresetDraft(preset)
        let added = examples.filter { draft.add($0) }
        if !added.isEmpty { presets.change { $0.save(draft.saved) } }
        log("presets: \(added.count) of \(songs.count) songs added to a preset")
        onPresetNote(Self.note(added.map(\.title), addedTo: preset.name))
    }

    /// `Added “Night Ferry” to “Sleep”`, `Added 3 songs to “Sleep”`, or `Already in “Sleep”`.
    static func note(_ titles: [String], addedTo preset: String) -> String {
        guard let first = titles.first else { return "Already in \(quotedName(preset))" }
        return "Added \(titles.count == 1 ? quotedName(first) : "\(titles.count) songs") to \(quotedName(preset))"
    }

    /// Add to preset in the menu of an album, whose songs all become examples.
    func presetItem(for album: MacAlbum) -> NSMenuItem {
        let menu = NSMenu()
        menu.addItem(TagMenuItem("New preset") { [weak self] in self?.newPreset(with: album.songs) })
        let shown = presets.newestFirst
        if !shown.isEmpty { menu.addItem(.separator()) }
        for preset in shown { menu.addItem(TagMenuItem(preset.name) { [weak self] in self?.add(album.songs, to: preset) }) }
        let item = NSMenuItem(title: "Add to preset", action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    func newPreset(with songs: [MacAlbum.Song] = []) {
        editPreset(PresetDraft(), adding: songs.map(\.url.path))
    }

    func editPreset(_ preset: SongPreset) { editPreset(PresetDraft(preset), adding: []) }

    private func editPreset(_ draft: PresetDraft, adding paths: [String]) {
        onEditPreset(PresetSheetModel(draft, adding: paths, presets: presets, cabinet: self))
    }
}
