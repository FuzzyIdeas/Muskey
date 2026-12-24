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
        var library: String?
        var at: Double?
        var logs: [String: SyncLog]?
    }
}

/// As in the iPhone app's SyncActivity.swift.
struct SyncProgress: Equatable, Sendable {
    /// Files in the plan, and their bytes.
    var total = 0
    var bytesTotal: Int64 = 0
    /// Files copied, moved or removed, and their bytes.
    var done = 0
    var bytesDone: Int64 = 0
    /// Files whose copy, move or removal failed, and their bytes.
    var failed = 0
    var bytesFailed: Int64 = 0
    /// Files started so far, the one that runs now included.
    var started = 0
    /// The bytes of the file that runs now, 0 between files.
    var current: Int64 = 0
}
