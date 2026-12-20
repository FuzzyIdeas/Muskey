import os
import TVServices

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TopShelf")

/// The home screen's Top Shelf above Muskey's icon: the albums and playlists that played on this TV lately, and the
/// playlists of the Mac that played last, which the app keeps in the App Group (TVShelfStore).
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        let state = TVShelfStore.load()
        log.notice("top shelf: \(state.recent.count) recently played, \(state.playlists.count) playlists")
        completionHandler(TVShelfStore.content(of: state))
    }
}
