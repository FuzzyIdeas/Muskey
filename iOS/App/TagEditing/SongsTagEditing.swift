import SwiftUI
import UIKit

extension SongsState {
    /// The Edit sheet of a song, with the songs of `list` (its album when none is given) for ↑ and ↓.
    func editTags(_ song: Song, in list: [Song]? = nil) {
        guard !song.isStream else { return }
        let album = list == nil ? model.library.album(id: model.library.albumID(of: song)) : nil
        let songs = list ?? album?.songs ?? [song]
        present(TagEditor.song(song, in: songs.filter { !$0.isStream }, shelf: album?.shelf, backend: model.tags))
    }

    func editTags(_ album: Album) {
        present(TagEditor.album(album, backend: model.tags))
    }

    /// A window wider than it is tall, on an iPad, which has room for the table's columns.
    static var wideWindow: Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return false }
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
        guard let size = window?.bounds.size else { return false }
        return size.width > size.height && size.width >= 900
    }

    /// After the editor closed with a save: a pill with Undo, while the save can be taken back.
    func tagsClosed(_ saved: Bool) {
        guard saved, model.tags.canUndo else { return }
        show(SongsToast(text: "Tags saved", actionLabel: "Undo", action: { [weak self] in self?.undoTags() }))
    }

    func undoTags() {
        Task { @MainActor in
            _ = await model.tags.undo()
            version += 1
        }
    }
}

extension View {
    /// The Edit sheet, the iPad's tag table and the shake that undoes a tag edit, from the songs face or from the
    /// album's sheet over the vinyl cabinet, whichever is `active`.
    func songsTagEditor(state: SongsState, active: Bool = true) -> some View {
        modifier(SongsTagEditor(state: state, active: active))
    }
}

private struct SongsTagEditor: ViewModifier {
    let state: SongsState
    let active: Bool
    @Environment(AppModel.self) private var model

    private var sheet: Binding<TagEditor?> {
        Binding(get: { active ? state.tagSheet : nil }, set: { if $0 == nil { state.tagSheet = nil } })
    }

    private var table: Binding<TagEditor?> {
        Binding(get: { active ? state.tagTable : nil }, set: { if $0 == nil { state.tagTable = nil } })
    }

    private var shaken: Binding<Bool> {
        Binding(get: { active && state.tagShaken }, set: { state.tagShaken = $0 })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: sheet) { editor in
                TagSheet(editor: editor) { saved in state.tagsClosed(saved) }
                    .environment(model).environment(\.covers, model)
                    .testAnimationsOff()
            }
            .fullScreenCover(item: table) { editor in
                PadTagTable(editor: editor) { saved in state.tagsClosed(saved) }
                    .environment(model).environment(\.covers, model)
                    .testAnimationsOff()
            }
            .onReceive(NotificationCenter.default.publisher(for: .muskeyShake)) { _ in
                guard active, state.tagSheet == nil, state.tagTable == nil, model.tags.canUndo else { return }
                state.tagShaken = true
            }
            .alert("Undo Tag Edit", isPresented: shaken) {
                Button("Undo") { state.undoTags() }
                Button("Cancel", role: .cancel) {}
            }
    }
}

extension SongsState {
    /// Opens an editor: the table in a wide iPad window, the sheet otherwise.
    func present(_ editor: TagEditor) {
        Haptics.tap()
        controlsOpen = false
        if Self.wideWindow { tagTable = editor } else { tagSheet = editor }
    }
}
