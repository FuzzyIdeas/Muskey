import Foundation

/// The songs in the music folders of Settings > Library as a tree of folders, for the Files screen of the web remote: the
/// folders to browse, the songs of each one by name or by the date they were added, the newest songs, and a search
/// over every name. It is built off the main thread from one walk of the folders.
struct FolderIndex: Sendable {
    struct Song: Sendable {
        let url: URL
        let id: String
        /// The file's name without its extension, which the page shows.
        let name: String
        /// The name without case or accents, which a search is checked against.
        let search: String
        /// When the file came to the folder. A file moved from another folder keeps the date that it was made, which
        /// is older, so a move of the music folders doesn't count as songs added.
        let added: Date
        let folder: Int
    }

    static func arrival(_ values: URLResourceValues?) -> Date {
        switch (values?.addedToDirectoryDate, values?.creationDate) {
        case let (added?, created?): min(added, created)
        case let (added?, nil): added
        case let (nil, created?): created
        case (nil, nil): .distantPast
        }
    }

    struct Folder: Sendable {
        let path: String
        let id: String
        let name: String
        let parent: Int?
        var folders: [Int] = []
        var songs: [Int] = []
        /// The songs in the folder and in every folder inside it.
        var count = 0
    }

    /// The music folders of Settings > Library that exist.
    let roots: [Int]
    let folders: [Folder]
    let songs: [Song]
    /// Every song, newest first.
    let newest: [Int]
    let songIDs: [String: Int]
    let folderIDs: [String: Int]
    /// The walk stopped at `limit` songs.
    let full: Bool

    static let limit = 100_000
    static let empty = FolderIndex(roots: [], folders: [], songs: [], newest: [], songIDs: [:], folderIDs: [:], full: false)

    /// Walks the folders, skipping hidden files, packages and the folders of other apps in the Music folder.
    static func build(_ paths: [String], id: (URL) -> String) -> FolderIndex {
        let fm = FileManager.default
        let extensions = SongName.mediaExtensions.subtracting(["mid", "midi"])
        var folders: [Folder] = []
        var songs: [Song] = []
        var roots: [Int] = []
        var byPath: [String: Int] = [:]
        var full = false
        for path in paths {
            // The walk names every file under the folder's real path: a folder under /tmp lists its files under
            // /private/tmp, and a link to a folder isn't walked at all. So the folder is walked by its real path, and
            // keeps the name that Settings gives it.
            let given = URL(fileURLWithPath: path, isDirectory: true)
            let root = URL(fileURLWithPath: realPath(path), isDirectory: true)
            guard byPath[root.path] == nil, (try? root.checkResourceIsReachable()) == true,
                  let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .addedToDirectoryDateKey, .creationDateKey],
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { continue }
            byPath[root.path] = folders.count
            roots.append(folders.count)
            folders.append(Folder(path: root.path, id: id(root), name: given.lastPathComponent, parent: nil))
            for case let url as URL in walker {
                guard let parent = byPath[url.deletingLastPathComponent().path] else { continue }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .addedToDirectoryDateKey, .creationDateKey])
                if values?.isDirectory == true {
                    if MusicFolderApps.skips(url) {
                        walker.skipDescendants()
                        continue
                    }
                    byPath[url.path] = folders.count
                    folders[parent].folders.append(folders.count)
                    folders.append(Folder(path: url.path, id: id(url), name: url.lastPathComponent, parent: parent))
                    continue
                }
                guard extensions.contains(url.pathExtension.lowercased()) else { continue }
                let name = url.deletingPathExtension().lastPathComponent
                folders[parent].songs.append(songs.count)
                songs.append(Song(url: url, id: id(url), name: name, search: name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil),
                                  added: arrival(values), folder: parent))
                if songs.count >= limit {
                    full = true
                    break
                }
            }
            if full { break }
        }
        // A folder comes after the folder that holds it, so the counts add up from the last one back to the first.
        for index in folders.indices.reversed() {
            folders[index].count += folders[index].songs.count
            if let parent = folders[index].parent { folders[parent].count += folders[index].count }
        }
        let names = folders.map(\.name)
        for index in folders.indices {
            folders[index].folders.sort { names[$0].localizedStandardCompare(names[$1]) == .orderedAscending }
            folders[index].songs.sort { songs[$0].name.localizedStandardCompare(songs[$1].name) == .orderedAscending }
        }
        let newest = songs.indices.sorted { songs[$0].added > songs[$1].added }
        return FolderIndex(
            roots: roots, folders: folders, songs: songs, newest: newest,
            songIDs: Dictionary(songs.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }),
            folderIDs: Dictionary(folders.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }),
            full: full
        )
    }
}
