import SwiftUI

/// The albums in the iPhone's grid of sleeves, with the row of controls above them, as the iPhone's grid has the order
/// on its first heading. The sections are the iPhone's (SongsAlbumGroup): the Recordings box and the presets first, then
/// the top shelf with its albums newest first, then the albums in the order picked, under letters in A–Z, and the
/// hidden albums last. Each sleeve is the iPhone's (SongsSleeveTileFace), drawn larger. The Siri Remote's focus moves
/// from sleeve to sleeve, which lifts the sleeve and slides its record out: a click opens the album in the vinyl cabinet,
/// turned over to its tracks, and Play/Pause plays it. A click on a preset plays it.
struct TVAlbumGrid<Controls: View>: View {
    @Environment(TVLibrary.self) private var library
    var tile: FocusState<String?>.Binding
    /// The sleeve to scroll into sight and focus, as a sleeve further down the grid isn't drawn until it is in sight.
    @Binding var reveal: String?
    let playingID: String?
    let playingPresetID: String?
    let spinning: Bool
    let open: (String) -> Void
    let play: (Album) -> Void
    /// A click on a preset, which plays it and shows Now Playing.
    let openPreset: (SongPreset) -> Void
    /// Play/Pause on a preset.
    let playPreset: (SongPreset) -> Void
    /// A change from the menu that a held click opens on a sleeve.
    let change: (Album, TVShelfChange) -> Void
    @ViewBuilder let controls: () -> Controls

    static var columns: Int { 6 }
    static var gutter: CGFloat { 48 }
    /// The space at the screen's sides, which the focused sleeve grows into.
    static var margin: CGFloat { 96 }

    var body: some View {
        GeometryReader { box in
            let layout = SongsSleeveLayout(width: box.size.width - 2 * Self.margin, columns: Self.columns, gutter: Self.gutter)
            let groups = SongsAlbumGroup.sections(shelf: Array(library.shelfAlbums), albums: Array(library.orderedAlbums),
                                                  hidden: Array(library.hiddenAlbums), box: library.recordingsBox, presets: library.presets.shown,
                                                  alphabetical: library.order == .alphabetical)
            ScrollViewReader { scroller in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        controls()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, 12)
                        ForEach(groups) { group in
                            SongsHeader(group.title, size: 30)
                                .padding(.top, 40)
                                .padding(.bottom, 20)
                            ForEach(group.rows(of: Self.columns), id: \.scrollID) { row in
                                HStack(alignment: .top, spacing: Self.gutter) {
                                    if let box = row.box {
                                        Button { open(RecordingsBox.flipID) } label: {
                                            SongsRecordingsTileFace(box: box, layout: layout, countFont: Theme.font(26, .semibold), countGap: 14)
                                        }
                                        .buttonStyle(TVTileStyle())
                                        .focused(tile, equals: RecordingsBox.flipID)
                                        .accessibilityLabel("Recordings")
                                        .accessibilityValue(box.countText)
                                    }
                                    ForEach(row.presets) { preset in
                                        let playing = preset.id == playingPresetID
                                        Button { openPreset(preset) } label: {
                                            PresetTileFace(preset: preset, layout: layout, playing: playing, titleFont: Theme.font(26, .semibold),
                                                           textGap: 14)
                                        }
                                        .buttonStyle(TVTileStyle())
                                        .focused(tile, equals: preset.id)
                                        .onPlayPauseCommand { playPreset(preset) }
                                        .accessibilityLabel(preset.name)
                                        .accessibilityValue("Preset")
                                        .accessibilityAddTraits(playing ? .isSelected : [])
                                    }
                                    ForEach(row.albums) { album in
                                        Button { open(album.id) } label: {
                                            TVGridTile(album: album, layout: layout, playing: album.id == playingID,
                                                       spinning: spinning && album.id == playingID)
                                        }
                                        .buttonStyle(TVTileStyle())
                                        .focused(tile, equals: album.id)
                                        .onPlayPauseCommand { play(album) }
                                        .contextMenu { TVShelfButtons(album: album) { change(album, $0) } }
                                        .accessibilityLabel(album.title)
                                        .accessibilityValue(SleeveFlowCaption.subtitle(album))
                                    }
                                }
                                .padding(.bottom, 40)
                            }
                        }
                    }
                    .padding(.horizontal, Self.margin)
                    .padding(.top, 50)
                    .padding(.bottom, 90)
                }
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                .onChange(of: reveal, initial: true) { _, id in
                    // The lazy grid knows its rows before it draws them, and a sleeve only once its row is drawn.
                    guard let id, let row = groups.lazy.flatMap({ $0.rows(of: Self.columns) })
                        .first(where: { row in
                            id == RecordingsBox.flipID ? row.box != nil : row.albums.contains { $0.id == id } || row.presets.contains { $0.id == id }
                        })
                    else { return reveal = nil }
                    scroller.scrollTo(row.scrollID, anchor: .center)
                    Task {
                        try? await Task.sleep(for: .seconds(0.3))
                        tile.wrappedValue = id
                        reveal = nil
                    }
                }
            }
        }
    }
}

/// An album's sleeve in the grid, with its record further out while it has the focus or plays.
private struct TVGridTile: View {
    let album: Album
    let layout: SongsSleeveLayout
    let playing: Bool
    let spinning: Bool
    @Environment(\.isFocused) private var focused

    var body: some View {
        SongsSleeveTileFace(album: album, layout: layout, subtitle: SleeveFlowCaption.subtitle(album), open: false, pulled: playing || focused,
                            spinning: spinning, titleFont: Theme.font(26, .semibold), subtitleFont: Theme.font(22, .medium), textGap: 14)
    }
}

/// A sleeve of the grid lifts while it has the focus, and presses in a little under a click.
private struct TVTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TVTileLift(configuration: configuration)
    }
}

private struct TVTileLift: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var focused

    var body: some View {
        configuration.label
            .scaleEffect(focused ? 1.08 : configuration.isPressed ? 0.97 : 1)
            .zIndex(focused ? 1 : 0)
            .animation(.spring(duration: 0.3, bounce: 0.2), value: focused)
    }
}
