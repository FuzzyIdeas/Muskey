import Foundation

/// The folders that other apps keep at the top of the user's Music folder, which hold none of the songs: Logic's,
/// GarageBand's and Ableton's, the Music app's library and media folder of its default layout, and its Automatically Add
/// folder, where songs wait for Music. A walk of the music folders skips them, and the folder sync too, so that their
/// files never reach the iPhone, even when the Music folder itself is a music folder.
enum MusicFolderApps {
    static let names: Set<String> = ["Audio Music Apps", "GarageBand", "Logic", "Ableton", "Music",
                                     "Automatically Add to Music.localized", "Automatically Add to Music"]
    static let musicFolder = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].standardizedFileURL.path

    static func skips(_ url: URL) -> Bool {
        let url = url.standardizedFileURL
        return names.contains(url.lastPathComponent) && url.deletingLastPathComponent().path == musicFolder
    }
}
