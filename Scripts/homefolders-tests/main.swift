import Darwin
import Foundation

// Checks HomeFolders, which lists the folders of the home folder for the iPhone app's folder picker and checks the
// folder that it picks as the Synced folder, on a home folder made in a temporary folder. Also checks how MacKind names
// a Mac from its marketing name and its model identifier. Run with `make folders-test`.

var failures = 0
func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAIL line \(line): \(what)")
    }
}

func refusal(_ body: () throws -> Any) -> HomeFolders.Refusal? {
    do {
        _ = try body()
        return nil
    } catch let refusal as HomeFolders.Refusal {
        return refusal
    } catch {
        return HomeFolders.Refusal("\(error)")
    }
}

let fm = FileManager.default
// By its real path, as the listing names folders: /private/var rather than /var.
let made = fm.temporaryDirectory.appendingPathComponent("homefolders-\(UUID().uuidString)")
try! fm.createDirectory(at: made, withIntermediateDirectories: true)
let base = URL(fileURLWithPath: HomeFolders.real(made.path)!, isDirectory: true)
let home = base.appendingPathComponent("alex").path
let outside = base.appendingPathComponent("Outside").path

func folder(_ path: String) {
    try! fm.createDirectory(atPath: path, withIntermediateDirectories: true)
}

for path in ["Music/Albums/Daft Punk", "Music/Singles", "Music/.hidden", "Documents", "Library/Caches", "Tools.app/Contents", "Closed"] {
    folder(home + "/" + path)
}
folder(outside + "/Secret")
fm.createFile(atPath: home + "/notes.txt", contents: Data("x".utf8))
fm.createFile(atPath: home + "/Music/song.m4a", contents: Data("x".utf8))
// Finder hides Library with a flag rather than a dot.
var library = URL(fileURLWithPath: home + "/Library", isDirectory: true)
var hidden = URLResourceValues()
hidden.isHidden = true
try! library.setResourceValues(hidden)
try! fm.createSymbolicLink(atPath: home + "/Out", withDestinationPath: outside)
try! fm.createSymbolicLink(atPath: home + "/Music Link", withDestinationPath: home + "/Music")
try! fm.createSymbolicLink(atPath: home + "/Home Link", withDestinationPath: home)
try! fm.createSymbolicLink(atPath: home + "/Music/Up", withDestinationPath: home + "/Music")
try! fm.createSymbolicLink(atPath: home + "/Music/Notes Link", withDestinationPath: home + "/notes.txt")
chmod(home + "/Closed", 0)

// MARK: Paths that never resolve

for (path, expected) in [
    ("", HomeFolders.Refusal.outside), ("Music", .outside), (outside, .outside), (outside + "/Secret", .outside), ("/etc", .outside),
    (home + "/../Outside", .outside), (home + "/Out", .outside), (home + "/Out/Secret", .outside), (home + "/Music/.hidden", .hidden),
    (home + "/Library", .hidden), (home + "/Library/Caches", .hidden), (home + "/Tools.app", .hidden), (home + "/Tools.app/Contents", .hidden),
    (home + "/notes.txt", .notFolder), (home + "/Music/Notes Link", .notFolder), (home + "/Missing", .notFolder), (home + "/Music\0/x", .outside),
    (home + "/" + String(repeating: "a", count: 1100), .outside),
] {
    check(refusal { try HomeFolders.resolve(path, home: home) } == expected, "refuses \(path.debugDescription) as \(expected.errorDescription ?? "")")
}
check(refusal { try HomeFolders.resolve(home, home: home) } == nil, "the home folder itself resolves")
check((try? HomeFolders.resolve(home + "/Music Link/Albums", home: home))?.path == home + "/Music/Albums", "a link inside the home folder resolves to its folder")
check((try? HomeFolders.resolve(home + "/Music/Albums/../Singles", home: home))?.path == home + "/Music/Singles", "dots inside the home folder resolve")

// MARK: Listing

if let listing = try? HomeFolders.list(nil, home: home, synced: home + "/Music Link/Albums") {
    check(listing.path == home && listing.parent == nil && !listing.usable, "the home folder is listed first, with no parent, and can't be picked")
    check(listing.folders.map(\.name) == ["Closed", "Documents", "Music", "Music Link"],
          "only plain folders and links to folders inside the home folder: \(listing.folders.map(\.name))")
    check(listing.folders.first { $0.name == "Music Link" }?.path == home + "/Music", "a link is listed with the path of its folder")
    check(listing.synced == home + "/Music/Albums", "the synced folder is given by its real path")
} else {
    check(false, "the home folder is listed")
}
if let listing = try? HomeFolders.list(home + "/Music", home: home, synced: nil) {
    check(listing.parent == home && listing.usable && listing.name == "Music", "a folder inside has its parent and can be picked")
    check(listing.folders.map(\.name) == ["Albums", "Singles"], "no files, no hidden folder and no link back to itself: \(listing.folders.map(\.name))")
    check(listing.synced == nil, "no synced folder")
} else {
    check(false, "a folder inside the home folder is listed")
}
check(refusal { try HomeFolders.list(home + "/Closed", home: home, synced: nil) } == .noAccess, "a folder that can't be read answers No access")
check(refusal { try HomeFolders.list(outside, home: home, synced: nil) } == .outside, "a folder outside the home folder isn't listed")
check(refusal { try HomeFolders.list(home + "/Library", home: home, synced: nil) } == .hidden, "Library isn't listed")
// A folder with more names than the limit gives the first ones.
let many = home + "/Many"
for index in 0 ..< HomeFolders.limit + 5 { folder(many + "/Folder \(index)") }
check((try? HomeFolders.list(many, home: home, synced: nil))?.folders.count == HomeFolders.limit, "a listing stops at the limit")
check((try? HomeFolders.list(many, home: home, synced: nil))?.folders.prefix(3).map(\.name) == ["Folder 0", "Folder 1", "Folder 2"],
      "folders are sorted as Finder sorts them")

// MARK: Picking the Synced folder

check(refusal { try HomeFolders.checkSyncFolder(home, home: home) } == .home, "the home folder can't be the Synced folder")
check(refusal { try HomeFolders.checkSyncFolder(home + "/Home Link", home: home) } == .home, "nor a link to it")
check(refusal { try HomeFolders.checkSyncFolder(home + "/Closed", home: home) } == .noAccess, "nor a folder that can't be read")
check(refusal { try HomeFolders.checkSyncFolder(home + "/Out", home: home) } == .outside, "nor a link out of the home folder")
check(refusal { try HomeFolders.checkSyncFolder(home + "/Library/Caches", home: home) } == .hidden, "nor a folder in Library")
check((try? HomeFolders.checkSyncFolder(home + "/Music Link/Albums", home: home))?.path == home + "/Music/Albums", "a folder inside is picked by its real path")

// MARK: Mac kind

check(MacKind.kind(productName: "MacBook Pro (16-inch, M5 Pro)") == .laptop, "a MacBook Pro is a laptop")
check(MacKind.kind(productName: "MacBook Air (15-inch, M4, 2025)") == .laptop, "a MacBook Air is a laptop")
check(MacKind.kind(productName: "iMac (24-inch, 2024)") == .imac, "an iMac")
check(MacKind.kind(productName: "Mac mini (2024)") == .mini, "a Mac mini")
check(MacKind.kind(productName: "Mac Studio (2025)") == .studio, "a Mac Studio")
check(MacKind.kind(productName: "Mac Pro (2023)") == .pro, "a Mac Pro")
check(MacKind.kind(productName: "Apple Virtual Machine 1") == nil, "a virtual machine has no kind by its name")
check(MacKind.kind(model: "MacBookPro16,1") == .laptop && MacKind.kind(model: "Macmini8,1") == .mini && MacKind.kind(model: "MacPro7,1") == .pro
    && MacKind.kind(model: "iMac20,1") == .imac, "Intel model identifiers")
check(MacKind.kind(model: "Mac14,13") == .studio && MacKind.kind(model: "Mac16,10") == .mini && MacKind.kind(model: "VirtualMac2,1") == nil,
      "Apple silicon model identifiers from the table")
print("this Mac: \(MacKind.current.rawValue)")

chmod(home + "/Closed", 0o755)
try? fm.removeItem(at: base)
if failures == 0 { print("HomeFolders: all checks passed") }
exit(failures == 0 ? 0 : 1)
