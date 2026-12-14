import Darwin
import Foundation

/// The folders of the Mac's home folder, which the iPhone app lists to pick the Synced folder, and the checks on the
/// folder that it picks. Only folders inside the home folder are listed or picked, with every link followed: no hidden
/// folder (a name that starts with a dot, or a folder that Finder hides, like Library), no package (an app or a photo
/// library) and no link that leads out of the home folder. Files are never listed.
enum HomeFolders {
    struct Folder: Codable, Sendable, Equatable {
        let name: String
        /// The folder's path with its links followed, which the iPhone sends back to list it or to pick it.
        let path: String
    }

    struct Listing: Codable, Sendable {
        /// The folder that is listed, with its links followed.
        let path: String
        let name: String
        /// The home folder, where the iPhone starts and can't go above.
        let home: String
        /// Nil for the home folder.
        let parent: String?
        let folders: [Folder]
        /// The Synced folder, with its links followed, so the iPhone can mark it. Nil without one.
        let synced: String?
        /// The folder can be the Synced folder: false for the home folder.
        let usable: Bool
    }

    struct Refusal: LocalizedError, Equatable {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }

        static let outside = Refusal("That folder isn't in the home folder")
        static let home = Refusal("The home folder can't be synced")
        static let hidden = Refusal("Hidden folders can't be synced")
        static let notFolder = Refusal("That isn't a folder")
        static let noAccess = Refusal("No access to that folder")
    }

    /// The most folders that one listing gives, so a folder of many thousands doesn't make one huge answer.
    static let limit = 2000

    /// The path with every link followed, or nil when nothing is there.
    static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A path from the iPhone as a folder inside `home`, or `home` itself, with every link followed. Each folder below
    /// the home folder must be a plain folder: not hidden, not a package, not a file.
    static func resolve(_ path: String, home: String) throws -> URL {
        guard path.hasPrefix("/"), !path.contains("\0"), path.utf8.count < 1024 else { throw Refusal.outside }
        let top = real(home) ?? home
        guard let target = real(path) else { throw Refusal.notFolder }
        guard target == top || target.hasPrefix(top + "/") else { throw Refusal.outside }
        var url = URL(fileURLWithPath: top, isDirectory: true)
        var info = stat()
        guard stat(top, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Refusal.notFolder }
        for part in target.dropFirst(top.count).split(separator: "/") {
            guard !part.hasPrefix(".") else { throw Refusal.hidden }
            url.append(path: String(part), directoryHint: .isDirectory)
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isHiddenKey, .isPackageKey]), values.isDirectory == true else {
                throw Refusal.notFolder
            }
            if values.isHidden == true || values.isPackage == true { throw Refusal.hidden }
        }
        return url
    }

    /// The folders inside `path`, or inside the home folder for nil, sorted as Finder sorts them. A link is listed by
    /// its name, with the path of the folder that it leads to, and only while that folder could be listed too. A link
    /// back to the folder itself or to a folder above it is left out, since it would lead in a circle.
    static func list(_ path: String?, home: String, synced: String?) throws -> Listing {
        let top = real(home) ?? home
        let folder = try resolve(path ?? top, home: top)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { throw Refusal.noAccess }
        var folders: [Folder] = []
        for name in names where !name.hasPrefix(".") {
            let child = folder.appending(path: name, directoryHint: .isDirectory)
            guard let resolved = try? resolve(child.path, home: top) else { continue }
            let inner = resolved.path
            if inner == folder.path || folder.path.hasPrefix(inner + "/") || inner == top { continue }
            folders.append(Folder(name: name, path: inner))
        }
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if folders.count > limit { folders.removeLast(folders.count - limit) }
        let here = folder.path
        return Listing(path: here, name: (here as NSString).lastPathComponent, home: top,
                       parent: here == top ? nil : (here as NSString).deletingLastPathComponent, folders: folders,
                       synced: synced.flatMap { real($0) }, usable: here != top)
    }

    /// The folder that the iPhone picked as the Synced folder, once it passes the checks of `resolve`, isn't the home
    /// folder itself, and can be read.
    static func checkSyncFolder(_ path: String, home: String) throws -> URL {
        let top = real(home) ?? home
        let folder = try resolve(path, home: top)
        guard folder.path != top else { throw Refusal.home }
        guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil else { throw Refusal.noAccess }
        return folder
    }
}
