import Foundation

// Compiled into the Mac app, the `muskey` tool and the iPhone app, which all read the synced playlist albums.

/// An album made from a YouTube or YouTube Music playlist that gets the songs added to the playlist later: only new
/// songs come, from the playlist to the album, and a song deleted from the album or from the playlist stays as it is.
struct PlaylistSync: Codable, Equatable, Sendable {
    /// The playlist's link, which also tells the album apart.
    var link: String
    /// The album's name and artist, which the new songs are tagged with.
    var album: String
    var artist: String
    /// The album's folder inside the synced folder (the iPhone's Muskey folder), like `Various Artists/Road Trip`.
    var folder: String
    /// The videos of the playlist that the album has or had: the songs written into it, and the ones taken from the
    /// library. A video here never downloads again, so a song deleted from the album stays away.
    var videos: [String] = []
    /// The songs that the playlist had at the last full listing, nil before one.
    var count: Int?
    /// When the playlist's feed was read last, and when the whole playlist was, in seconds since 1970.
    var checked: Double?
    var listed: Double?
    /// The songs that the last sync added.
    var added: Int?
    /// Why the last check failed, nil after one that worked.
    var error: String?
    /// The device that checked last: a Mac's name, or "iPhone".
    var by: String?
    /// The Mac syncs it now. Only in the Mac's answers.
    var syncing: Bool?

    init(link: String, album: String, artist: String, folder: String) {
        self.link = link
        self.album = album
        self.artist = artist
        self.folder = folder
    }
}

/// What `/api/playlists` answers and takes.
struct PlaylistSyncList: Codable, Equatable, Sendable {
    var playlists: [PlaylistSync]
}

/// A change to a synced playlist album from the iPhone or the web remote: sync on or off, or sync now.
struct PlaylistSyncRequest: Codable, Equatable, Sendable {
    var link: String
    /// The album's folder, name and artist, for turning sync on.
    var folder: String?
    var album: String?
    var artist: String?
    /// Sync on or off. Nil leaves it as it is.
    var on: Bool?
    /// Sync the album now.
    var now: Bool?
    /// The videos that the iPhone added or saw, which the Mac takes in so neither adds them again.
    var videos: [String]?
    /// A sync that the iPhone asked for on its own, not from the Sync button: the Mac shows it only when it downloads
    /// songs, like its own check every 30 minutes.
    var quiet: Bool?
}
