import Foundation

/// `muskey tags`: prints the tags of songs, or has the running app edit them. The app moves each song to the place of
/// its new tags in its music folder, carries what it knows about the song along, and keeps the edit for undo.
enum TagsCommand {
    static let help = """
    Usage: muskey tags FILE... [OPTIONS]
           muskey tags --undo

    Print the tags of songs, or edit them. An empty value removes a tag. Songs in the music folders of Settings >
    Library move to the place that the Music app would file them at.

    Options:
          --title TEXT
          --artist TEXT
          --album TEXT
          --album-artist TEXT
          --year YEAR
          --genre TEXT
          --track N[/COUNT]
          --disc N[/COUNT]
          --cover IMAGE        Cover from an image file, or none to remove it
          --order              Number the songs 1 to N in the order given
          --no-move            Keep the files where they are
          --undo               Undo the last tag edit
          --json               Print the result as JSON
      -h, --help               Print this help

    Examples:
      muskey tags song.m4a
      muskey tags *.m4a --album "Open Water" --album-artist "Mira Vale" --year 2014
      muskey tags 01.m4a 02.m4a 03.m4a --order
      muskey tags song.mp3 --title "Low Tide" --track 3/12
    """

    static func run(_ arguments: [String]) -> Never {
        var tags = CLITags()
        var files: [String] = []
        var index = 0
        var onlyFiles = false
        while index < arguments.count {
            var argument = arguments[index]
            var inline: String?
            if !onlyFiles, argument.hasPrefix("--"), let equals = argument.firstIndex(of: "=") {
                inline = String(argument[argument.index(after: equals)...])
                argument = String(argument[..<equals])
            }
            func value() -> String {
                if let inline { return inline }
                index += 1
                guard index < arguments.count else { fail("\(argument) needs a value", code: 2) }
                return arguments[index]
            }
            func pair() -> (Int, Int?) {
                let text = value()
                let parts = text.split(separator: "/", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                let numbers = parts.map { $0.isEmpty ? 0 : Int($0) }
                guard (1 ... 2).contains(parts.count), numbers.allSatisfy({ ($0 ?? -1) >= 0 }) else {
                    fail("\(argument) takes a number like 3 or 3/12, or an empty value to remove it", code: 2)
                }
                return (numbers[0] ?? 0, parts.count == 2 ? numbers[1] : nil)
            }
            if onlyFiles || !argument.hasPrefix("-") || argument == "-" {
                files.append(argument)
                index += 1
                continue
            }
            switch argument {
            case "--": onlyFiles = true
            case "-h", "--help":
                print(help)
                exit(0)
            case "--title": tags.title = value()
            case "--artist": tags.artist = value()
            case "--album": tags.album = value()
            case "--album-artist": tags.albumArtist = value()
            case "--year": tags.year = value()
            case "--genre": tags.genre = value()
            case "--track": (tags.track, tags.trackCount) = pair()
            case "--disc": (tags.disc, tags.discCount) = pair()
            case "--cover":
                let path = value()
                if path.isEmpty || path == "none" {
                    tags.cover = ""
                } else {
                    let full = absolute(path)
                    guard FileManager.default.fileExists(atPath: full) else { fail("no image at \(path)", code: 2) }
                    tags.cover = full
                }
            case "--order": tags.order = true
            case "--no-move": tags.move = false
            case "--undo": tags.undo = true
            case "--json": tags.json = true
            default: fail("unknown option \(argument). See muskey tags --help", code: 2)
            }
            index += 1
        }
        if tags.undo, !files.isEmpty || tags.changes || tags.order { fail("--undo takes no songs and no other options", code: 2) }
        if !tags.undo, files.isEmpty {
            printError(help)
            exit(2)
        }
        var request = CLIRequest(command: .tags)
        request.inputs = files.map { file in
            let path = absolute(file)
            guard FileManager.default.fileExists(atPath: path) else { fail("no file at \(file)", code: 2) }
            return realPath(path)
        }
        request.tags = tags

        var state = send(request)
        guard let job = state.job else { fail(state.error ?? "Muskey didn't start the edit") }
        // Writing a big album takes a while; the bound only stops a wait on an app that stopped answering.
        let deadline = Date().addingTimeInterval(600)
        while !state.done {
            guard Date() < deadline else { fail("Muskey didn't finish the edit in 10 minutes") }
            Thread.sleep(forTimeInterval: 0.1)
            do {
                guard let next = try sendToMuskey(CLIRequest(command: .job, job: job)) else { fail("Muskey quit before the edit was done") }
                state = next
            } catch {
                fail(error.localizedDescription)
            }
        }
        if let message = state.message, !message.isEmpty { print(message) }
        if let error = state.error { fail(error) }
        exit(0)
    }

    private static func absolute(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? expanded : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(expanded)
    }
}
