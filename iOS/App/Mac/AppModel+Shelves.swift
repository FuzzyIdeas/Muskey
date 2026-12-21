import Foundation

/// The top shelf and the hidden albums that the current Mac shares with its iPhones, iPads and Apple TVs (`ShelfMarks`,
/// `/api/shelves`). A change made here goes to the Mac at once while it answers, and the lists kept here wait for it
/// while it doesn't: each exchange sends every change, and the Mac keeps the newer change of each album. The Mac's lists
/// come back with each exchange, after a change here and each time the Mac's songs are listed, so a change made on the
/// iPad or on the TV shows here too.
extension AppModel {
    /// Hide Album or Unhide Album here, which the Mac gets.
    func markHidden(_ item: HiddenItem, _ on: Bool) {
        library.shelfMarks.setHidden(item.key, on, title: item.name, artist: item.detail)
        shareShelves()
    }

    /// Sends the lists to the Mac in the background.
    func shareShelves() {
        guard !library.transient, mac?.current != nil else { return }
        Task { @MainActor in await syncShelves() }
    }

    /// Sends the lists to the current Mac and takes the Mac's lists back. A change made while the Mac answers goes in
    /// another exchange right after. Nothing changes while the Mac doesn't answer, or is too old to share the lists.
    func syncShelves() async {
        guard !library.transient, let mac, mac.current != nil else { return }
        guard !shelvesSending else {
            shelvesAgain = true
            return
        }
        shelvesSending = true
        defer { shelvesSending = false }
        repeat {
            shelvesAgain = false
            guard let answer = try? await mac.exchangeShelves(library.sharedShelfMarks()) else { return }
            takeShelves(answer)
        } while shelvesAgain
    }

    /// The Mac's lists, merged into the ones here: the newer change of each album wins, and Settings > Hidden follows
    /// the hidden albums.
    func takeShelves(_ answer: ShelfMarks) {
        var marks = library.shelfMarks
        marks.merge(answer)
        guard marks != library.shelfMarks else { return }
        library.shelfMarks = marks
        let items = HiddenItem.following(settings.hidden, marks.hidden) { [library] id in
            library.album(id: id).map { ($0.title, $0.untagged ? nil : $0.artist) }
        }
        guard items != settings.hidden else { return }
        settings.hidden = items
        library.hidden = HiddenSet(items)
    }
}
