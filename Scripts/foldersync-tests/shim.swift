import Foundation

// The part of the iPhone app's MacWire.swift that FolderSync.swift reads, so the iPhone's side of the folder sync
// compiles on the Mac next to WebSync. MacWire.swift itself needs the iPhone app's models. Keep it the same as the
// listing there.
enum MacWire {
    struct SyncListing: Codable, Sendable {
        var name: String
        var id: String?
        var files: [SyncEntry]
        var tombstones: [SyncTombstone]
        var held: [String]?
        var moves: [SyncMove]?
        var features: [String]?
    }
}
