import Foundation

/// An app model of its own for a vinyl cabinet that isn't the library's, as on the tour and in the picker of an album's
/// cover. Nothing reaches the app's library or its player: the library is transient, so Recents, the Queue and the top
/// shelf stay in memory, and the settings, memory and voice range live in a temporary folder that `remove` deletes.
@MainActor
struct SilentModel {
    let model: AppModel
    private let folder: URL
    private let suite: String

    init(name: String) {
        folder = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        suite = "com.lowtechguys.Muskey.\(name)"
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: suite)
        defaults?.removePersistentDomain(forName: suite)
        model = AppModel(engine: MockEngine(), mac: nil, lyrics: nil, analyzer: nil,
                         settings: defaults.map { AppSettings(defaults: $0) },
                         memory: SongMemoryStore(url: folder.appending(path: "memory.json")),
                         voice: MyVoice(url: folder.appending(path: "voice.json")),
                         library: Library(transient: true))
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }
}
