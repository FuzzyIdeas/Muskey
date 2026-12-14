import Foundation

/// What the iPhone app does around an edit of tags (`TagEdit`): songs move inside the Muskey folder, the folder sync
/// renames the Mac's copy instead of removing it, and the songs are read again.
@MainActor
enum TagEditPhone {
    /// Posted on the main actor after files were written or moved back, with the `[TagEdit.Done]` as the object.
    static let changed = Notification.Name("muskey.tags.changed")

    static func install(_ model: AppModel) {
        TagEdit.host = TagEdit.Host(
            roots: { [Library.folder] },
            skips: { url in
                let parts = url.pathComponents
                return parts.contains("Inbox") || parts.contains("Recordings") || parts.contains(LocalFolder.backupsName)
                    || parts.contains { $0.hasPrefix(".") }
            },
            isPlaying: { [weak model] url in
                guard let model, let song = model.player.song, let file = model.fileOnPhone(of: song) else { return false }
                return TagEdit.samePath(file.path, url.path)
            },
            didChange: { done in
                for item in done where item.from.path != item.to.path {
                    SyncJournal.record(from: item.from, to: item.to, fromHash: item.oldHash, toHash: item.newHash, root: Library.folder)
                }
                NotificationCenter.default.post(name: changed, object: done)
            }
        )
    }
}
