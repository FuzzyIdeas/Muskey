import SwiftUI
import UIKit

extension SongsState {
    /// The Edit sheet of a song, with the songs of `list` (its album when none is given) for ↑ and ↓.
    func editTags(_ song: Song, in list: [Song]? = nil) {
        guard !song.isStream else { return }
        let songs = list ?? model.library.album(id: model.library.albumID(of: song))?.songs ?? [song]
        present(TagEditor.song(song, in: songs.filter { !$0.isStream }, backend: model.tags))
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
    /// The Edit sheet, the iPad's tag table, the Downloads list and the shake that undoes a tag edit, from the songs
    /// face or from the album's sheet over the vinyl cabinet, whichever is `active`.
    func songsTagEditor(state: SongsState, active: Bool = true, downloads: Bool = false) -> some View {
        modifier(SongsTagEditor(state: state, active: active, presentsDownloads: downloads))
    }
}

private struct SongsTagEditor: ViewModifier {
    let state: SongsState
    let active: Bool
    /// Only the songs face shows the Downloads list, and the editors of its rows show over it.
    let presentsDownloads: Bool
    @Environment(AppModel.self) private var model

    private var sheet: Binding<TagEditor?> {
        Binding(get: { active ? state.tagSheet : nil }, set: { if $0 == nil { state.tagSheet = nil } })
    }

    private var table: Binding<TagEditor?> {
        Binding(get: { active ? state.tagTable : nil }, set: { if $0 == nil { state.tagTable = nil } })
    }

    private var downloads: Binding<Bool> {
        Binding(get: { presentsDownloads && state.downloadsOpen }, set: { state.downloadsOpen = $0 })
    }

    private var shaken: Binding<Bool> {
        Binding(get: { active && state.tagShaken }, set: { state.tagShaken = $0 })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: sheet) { editor in
                TagSheet(editor: editor) { saved in state.tagsClosed(saved) }
                    .environment(model)
                    .testAnimationsOff()
            }
            .fullScreenCover(item: table) { editor in
                PadTagTable(editor: editor) { saved in state.tagsClosed(saved) }
                    .environment(model)
                    .testAnimationsOff()
            }
            .sheet(isPresented: downloads) {
                DownloadsSheet(state: state)
                    .environment(model)
                    .songsTagEditor(state: state)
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

// MARK: Downloads

/// The pill at the top of the songs face while songs that the iPhone downloaded wait in the Downloads list.
struct DownloadsPill: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let count = model.downloads.songs.count
        if count > 0, !state.downloadsOpen {
            Button { state.downloadsOpen = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle").font(.system(size: 13, weight: .semibold))
                    Text("Downloads").font(Theme.font(14, .semibold))
                    Text("\(count)")
                        .font(Theme.font(12, .bold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .frame(minWidth: 20, minHeight: 18)
                        .background(Theme.honeyTint, in: Capsule())
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.cardLine))
            }
            .buttonStyle(.plain)
            .padding(.trailing, 16)
            .padding(.top, 6)
            .accessibilityIdentifier("downloads-pill")
            .accessibilityLabel("Downloads, \(count)")
            .transition(.opacity)
        }
    }
}

/// The songs that the iPhone downloaded, newest first: an album's songs together under it. Their tags get fixed here,
/// and Keep moves them into the Muskey folder.
struct DownloadsSheet: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var keeping: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                if model.downloads.groups.isEmpty {
                    Text("Songs downloaded on this iPhone wait here until Keep")
                        .font(Theme.font(15))
                        .foregroundStyle(Theme.muted)
                        .listRowBackground(Color.clear)
                }
                ForEach(model.downloads.groups) { group in
                    Section {
                        if group.isAlbum {
                            ForEach(group.songs) { song in songRow(song, in: group) }
                        } else if let song = group.songs.first {
                            songRow(song, in: group)
                        }
                    } header: {
                        if group.isAlbum { albumHeader(group) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close downloads")
                        .accessibilityIdentifier("downloads-close")
                }
            }
        }
        .tint(Theme.honeyText)
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("downloads")
    }

    private func albumHeader(_ group: PhoneDownloads.Group) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title).font(Theme.font(17, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Text("\(group.artist) · \(group.songs.count) songs").font(Theme.font(13)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer()
            Button { edit(group) } label: {
                Image(systemName: "pencil").foregroundStyle(Theme.ink).frame(width: 34, height: 30).background(Theme.fill, in: Capsule())
            }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit tags")
                .accessibilityIdentifier("downloads-edit-\(group.title)")
            keepButton(group)
        }
        .textCase(nil)
        .padding(.bottom, 4)
    }

    private func songRow(_ song: Song, in group: PhoneDownloads.Group) -> some View {
        HStack(spacing: 10) {
            Button {
                state.play(song, .single)
            } label: {
                HStack(spacing: 12) {
                    if group.isAlbum {
                        Text(song.trackNumber > 0 ? "\(song.trackNumber)" : "·")
                            .font(Theme.font(15, .semibold)).monospacedDigit().foregroundStyle(Theme.muted.opacity(0.6)).frame(width: 24)
                    } else {
                        SongsCover(song: song, size: 44, radius: 10)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(group.isAlbum ? song.artist : [song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(Theme.font(14)).foregroundStyle(Theme.muted.opacity(0.8)).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SongsPressStyle())
            .accessibilityIdentifier("download.\(song.title)")
            Button { state.editTags(song, in: group.songs) } label: {
                Image(systemName: "pencil").frame(width: 34, height: 30).background(Theme.fill, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit tags")
            .accessibilityIdentifier("downloads-edit-\(song.title)")
            if !group.isAlbum { keepButton(group) }
        }
        .listRowBackground(Theme.card)
        .swipeActions(edge: .trailing) {
            Button { Task { await model.downloads.remove(group) } } label: { Label("Remove", systemImage: "trash") }
                .tint(SongsTints.remove)
        }
    }

    private func keepButton(_ group: PhoneDownloads.Group) -> some View {
        Button {
            keeping.insert(group.id)
            Task { @MainActor in
                await model.downloads.keep(group)
                keeping.remove(group.id)
                state.version += 1
            }
        } label: {
            Group {
                if keeping.contains(group.id) { ProgressView().controlSize(.small) } else { Text("Keep").font(Theme.font(14, .semibold)) }
            }
            .foregroundStyle(Color(Theme.honeyInk))
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(Color(Theme.honey), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(keeping.contains(group.id))
        .accessibilityIdentifier("downloads-keep-\(group.title)")
    }

    private func edit(_ group: PhoneDownloads.Group) {
        guard let first = group.songs.first else { return }
        state.present(TagEditor(songs: group.songs, mode: .album(title: group.title), start: first, backend: model.tags))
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
