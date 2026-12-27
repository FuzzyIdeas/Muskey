import Foundation

/// The answers of the Mac's remote server, as the Mac app's WebRemote.swift, WebLibrary.swift and WebSync.swift write
/// them. Only the fields that the iPhone reads are decoded. The hello is in this file apart from the rest of MacWire.swift,
/// since the Apple TV app reaches a Mac with it and compiles nothing else of the iPhone's link to the Mac.
enum MacWire {
    /// `GET /api/hello`: the Mac's id and name, and where it can be reached.
    struct Hello: Codable, Equatable, Sendable {
        var id: String
        var name: String
        var version: String?
        var addresses: [String]
        var tailscale: String?
        var https: Bool
        var syncFolder: String?
        /// The library that the Synced folder holds (`SyncListing.library`). Missing from older Macs, and until the Mac
        /// listed its folder once.
        var syncLibrary: String?
        /// Missing on Macs that can't separate songs for the iPhone.
        var compute: Compute?
        /// What kind of Mac it is (`MacKind`). Missing from older Macs.
        var kind: String?
    }

    /// How fast the Mac separates a song, and whether it separates one now.
    struct Compute: Codable, Equatable, Sendable {
        /// Seconds of song separated in each second, learned from the Mac's last whole songs. Nil before the first.
        var stems: Double?
        var runs: Int
        var busy: Bool
        /// The models are loaded, so a separation starts at once.
        var warm: Bool?
        /// Seconds that loading the models took before a separation, when they weren't loaded.
        var startup: Double?
        /// Seconds of audio heard in each second for notes, for lyrics timing and for lyrics written by Whisper, learned
        /// from the Mac's last jobs.
        var notes: Double?
        var lyrics: Double?
        var writing: Double?
        /// The Mac has the models. Nil from a Mac that can't do notes or lyrics timing for the iPhone.
        var stemsModel: Bool?
        var notesModel: Bool?
        var lyricsModel: Bool?
        /// Whisper and the separation model are on the Mac, so it writes the lyrics of a song that no source has. Nil
        /// from a Mac that can't.
        var whisper: Bool?
        /// The Mac transcribes notes, times lyrics or writes lyrics for an iPhone now.
        var working: Bool?
        /// The Mac encodes the stems that it sends as AAC when they are asked for with `packed=aac`. Nil from a Mac that doesn't.
        var packedStems: Bool?
        /// The Mac gives the level of each instrument in each window of a file of windows (`api/instruments`), and has
        /// the models for it. Nil from a Mac that can't.
        var instruments: Bool?
        /// The Mac has the model that measures how songs sound. Nil from a Mac that can't measure them.
        var soundModel: Bool?
    }
}
