import SwiftUI

/// The cover of the album that the tag editor shows. A tap opens the covers of its songs when they carry several, and
/// the menu of new images otherwise.
struct AlbumCoverTile: View {
    @Bindable var editor: TagEditor
    let size: CGFloat
    @State private var picking = false

    var body: some View {
        TagCoverTile(song: editor.coverSong, pending: editor.pendingCover, picked: editor.pickedCover, size: size, badge: true,
                     removable: editor.removesCover, choose: editor.picksCover ? { picking = true } : nil) { editor.setCover($0) }
            // Over the whole screen, since a drag down riffles through the covers, and would close a sheet.
            .fullScreenCover(isPresented: $picking) { AlbumCoverPicker(editor: editor) }
    }
}

/// The different covers of an album's songs as the sleeves of the vinyl cabinet. A tap on the front one makes it the
/// album's cover, and so does the button under it. Nothing is written until the tag editor saves.
struct AlbumCoverPicker: View {
    let editor: TagEditor
    @State private var shelf: CoverShelf
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Wider than tall, where the title stands under the front cover, above the button.
    @State private var wide = false

    init(editor: TagEditor) {
        self.editor = editor
        _shelf = State(initialValue: CoverShelf(covers: editor.covers))
    }

    var body: some View {
        NavigationStack {
            // The flow lays out under the status bar and the home indicator, so it goes over the screen's own frame, which
            // the button stands in.
            Color.clear
                .overlay {
                    SongsSleeveFlow(albums: shelf.albums, state: shelf.state, motion: model.settings.riffles ? .riffle : .scroll,
                                    pick: { use(shelf.cover(of: $0)) })
                        .environment(shelf.silent.model).environment(\.covers, shelf.silent.model)
                        .padding(.bottom, wide ? 64 : 0)
                }
                .overlay(alignment: .bottom) { button.padding(.bottom, 12) }
                .background(Theme.background.ignoresSafeArea())
                .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { wide = $0 }
                .navigationTitle("Album cover")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("Close album cover")
                            .accessibilityIdentifier("album-cover-close")
                            .keyboardShortcut(.cancelAction)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        CoverSourceMenu(removable: editor.removesCover) { jpeg in
                            editor.setCover(jpeg)
                            dismiss()
                        } label: {
                            Image(systemName: "photo.badge.plus")
                        }
                        .accessibilityLabel("Other images")
                        .accessibilityIdentifier("album-cover-images")
                    }
                }
        }
        .tint(Theme.honeyText)
        .onAppear {
            let front = editor.covers.firstIndex { $0.id == editor.albumCover?.id } ?? 0
            shelf.stand(at: front)
        }
        .onDisappear { shelf.silent.remove() }
    }

    private var front: AlbumCover? {
        let index = shelf.state.albumFlow.front
        return editor.covers.indices.contains(index) ? editor.covers[index] : nil
    }

    /// The front cover is the album's already, with no new image over it.
    private var current: Bool { front?.id == editor.albumCover?.id && editor.draft.rows.first?.cover == nil && !editor.hasPicture }

    @ViewBuilder private var button: some View {
        if current {
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                Text("Current cover")
            }
            .font(Theme.font(16, .medium))
            .foregroundStyle(Theme.muted)
            .frame(height: 48)
            .accessibilityElement(children: .combine)
        } else {
            Button { use(front) } label: {
                Text("Use cover")
                    .font(Theme.font(16, .semibold))
                    .foregroundStyle(Color(Theme.honeyInk))
                    .padding(.horizontal, 28)
                    .frame(height: 48)
                    .background(Color(Theme.honey), in: Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("album-cover-use")
        }
    }

    private func use(_ cover: AlbumCover?) {
        guard let cover else { return }
        editor.pickCover(cover)
        Haptics.tap()
        dismiss()
    }
}

/// The covers as made-up albums of a silent model, each named by the songs that carry it.
@MainActor
final class CoverShelf {
    let silent = SilentModel(name: "cover-picker")
    let state: SongsState
    let albums: [Album]
    private let covers: [String: AlbumCover]

    init(covers: [AlbumCover]) {
        silent.model.face = .songs
        state = SongsState(model: silent.model)
        var made: [Album] = [], byID: [String: AlbumCover] = [:]
        for (i, cover) in covers.enumerated() {
            let id = "cover-\(i + 1)"
            let song = Song(id: id, source: .local(path: "\(id).m4a"), title: id, artist: id, album: id, trackNumber: 1, discNumber: 1, duration: 0, size: 0)
            let titles = cover.songs.map(\.title)
            made.append(Album(id: id, title: titles.count == 1 ? titles[0] : "\(titles.count) songs",
                              artist: titles.count == 1 ? cover.songs[0].artist : titles.prefix(4).joined(separator: ", "), songs: [song]))
            silent.model.artwork.give(cover.image, for: song)
            byID[id] = cover
        }
        albums = made
        self.covers = byID
    }

    func cover(of album: Album) -> AlbumCover? { covers[album.id] }

    /// The flow opens on the album's cover, with no riffle to it.
    func stand(at index: Int) {
        state.albumFlow.setCount(albums.count)
        state.albumFlow.draw = state.draws
        state.albumFlow.jump(to: index)
    }
}
