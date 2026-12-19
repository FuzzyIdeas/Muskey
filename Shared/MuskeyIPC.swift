import Foundation

// The requests that the `muskey` command line tool sends to the running app, and the answers. This file is compiled
// into both, so they always agree on the format.

/// The name of the app's message port. Only processes of the same user on this Mac can reach it.
let muskeyPortName = "com.lowtechguys.Muskey.cli" as CFString

/// The path of a file or folder with every symbolic link followed, as the file system names it: `/tmp/song.mp3` is
/// `/private/tmp/song.mp3`. The tool, the folders of the web remote and the caches that are kept by path all use this
/// form, so one song has one path. Foundation's `resolvingSymlinksInPath` and `standardizingPath` can't be used for
/// it, because they turn `/private/tmp` back into `/tmp`, while a folder walk names its files under `/private/tmp`.
/// A path that doesn't exist is returned as it is.
func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// The instruments that the stems model separates, by the names that the tool takes.
let muskeyStemNames = ["bass", "drums", "guitar", "piano", "vocals", "winds", "other"]

/// What the tool can write, by file extension.
enum CLIFormat: String, Codable, CaseIterable {
    case m4a, mp3, wav, pdf, html, musicxml, mid, txt
    /// The notes as data, for the sheet of the web remote. Left out of the help of the tool.
    case json

    /// The changed song, as opposed to its notes.
    var isAudio: Bool { [.m4a, .mp3, .wav].contains(self) }

    init?(path: String) {
        let ext = (path as NSString).pathExtension.lowercased()
        self.init(rawValue: ext == "xml" ? "musicxml" : ext == "midi" ? "mid" : ext)
    }
}

struct CLIRequest: Codable {
    enum Command: String, Codable {
        /// Plays the input in Muskey with the changes, or listens to the song that plays now.
        case play
        /// Writes the input with the changes, or its notes, to a file in Muskey's cache.
        case write
        /// How a job goes.
        case job
        /// Stops a job.
        case cancel
        /// The app's version, which also tells that it answers.
        case version
        /// Adds the albums or playlists of the links to the library, one after another, as Add Album does.
        case add
        /// How an album that is being added goes, by its job.
        case album
        /// Prints or edits the tags of the input files, or undoes the last tag edit (`muskey tags`). Answers with a job.
        case tags
        /// Lists, keeps or removes the link downloads that wait for Keep (`muskey downloads`). Answers with a job.
        case downloads
        /// Scans the music folders for songs that they hold more than once and lists them (`muskey duplicates`). Answers
        /// with a job.
        case duplicates
        /// Shows or sets up the language model that cleans up tags (`muskey language-model`). Answers with a job.
        case languageModel
    }

    var command: Command
    /// Absolute paths of files and folders, or links.
    var inputs: [String] = []
    /// A key like `Am` or `F#`, or semitones like `+2`.
    var key: String?
    /// The instruments to play, the others muted.
    var stems: [String]?
    /// The instruments to mute.
    var mute: [String]?
    var speed: Double?
    /// A part of the song in seconds.
    var from: Double?
    var to: Double?
    /// The instrument to transcribe, or `auto` for the one that plays the most.
    var notes: String?
    var capo: Int?
    /// tab, sheet or roll.
    var view: String?
    var format: CLIFormat?
    /// Serve the written file at a link too.
    var link = false
    var job: String?
    /// Sent from away from the Mac (the web remote, or the tool over SSH): a song that Spotify plays mutes the Mac's
    /// sound output.
    var remote = false
    /// The HUD stays hidden on the Mac while the request runs, unless it was already up (Settings > Remote > Hide HUD
    /// for phone actions, for the web remote).
    var headless: Bool?
    /// The folder that `--add -o` writes the albums into, instead of the synced folder.
    var folder: String?
    /// Lock Key, Lock Tempo and Lock Instruments: on or off, or nil to leave them as they are.
    var keepKey: Bool?
    var keepTempo: Bool?
    var keepInstruments: Bool?
    /// The iPhone app sets the key, the tempo and the instruments of the songs that it opens, so the Mac's kept changes
    /// leave them alone.
    var ownChanges: Bool?
    /// What `muskey tags` asks for.
    var tags: CLITags?
    /// What `muskey downloads` asks for.
    var downloads: CLIDownloads?
    /// What `muskey duplicates` asks for.
    var duplicates: CLIDuplicates?
    /// What `muskey language-model` asks for.
    var languageModel: CLILanguageModel?
}

/// What `muskey language-model` asks for. A nil field stays as it is.
struct CLILanguageModel: Codable {
    /// gemini or openai.
    var provider: String?
    /// The base URL of an OpenAI-compatible server.
    var server: String?
    var model: String?
    /// The API key, which the tool reads from standard input and never from an argument. An empty text removes it.
    var key: String?
    /// Ask the server for its models.
    var check = false
    var json = false
}

/// What `muskey duplicates` asks for.
struct CLIDuplicates: Codable {
    var json = false
}

/// What `muskey downloads` asks for: the list, or Keep or Remove of some of the downloads.
struct CLIDownloads: Codable {
    /// list, keep or remove.
    var action = "list"
    var ids: [String] = []
    /// Keep every download.
    var all = false
    var json = false
}

/// What `muskey tags` asks for. A nil field stays as it is, and an empty text or a 0 removes the tag.
struct CLITags: Codable {
    var title: String?
    var artist: String?
    var albumArtist: String?
    var album: String?
    var track: Int?
    var trackCount: Int?
    var disc: Int?
    var discCount: Int?
    var year: String?
    var genre: String?
    /// The path of an image file for the cover, or an empty text to remove the cover.
    var cover: String?
    /// Number the songs 1 to n in the order given, with n as the count.
    var order = false
    /// Move the songs to the place of their new tags in their music folder.
    var move = true
    var undo = false
    var json = false

    var changes: Bool {
        title != nil || artist != nil || albumArtist != nil || album != nil || track != nil || trackCount != nil || disc != nil || discCount != nil
            || year != nil || genre != nil || cover != nil
    }
}

extension CLIRequest {
    /// The changes of this request with those of a later one on top: each value that the later one sets wins.
    func followed(by later: CLIRequest) -> CLIRequest {
        var merged = later
        merged.key = later.key ?? key
        merged.speed = later.speed ?? speed
        merged.from = later.from ?? from
        merged.to = later.to ?? to
        if later.stems == nil, later.mute == nil {
            merged.stems = stems
            merged.mute = mute
        }
        merged.keepKey = later.keepKey ?? keepKey
        merged.keepTempo = later.keepTempo ?? keepTempo
        merged.keepInstruments = later.keepInstruments ?? keepInstruments
        return merged
    }

    /// The request changes the keep toggles.
    var changesKeeps: Bool { keepKey != nil || keepTempo != nil || keepInstruments != nil }

    /// The request changes nothing but the keep toggles, which need no song and no listen.
    var onlyKeeps: Bool {
        changesKeeps && inputs.isEmpty && key == nil && stems == nil && mute == nil && speed == nil && from == nil && to == nil && notes == nil
    }
}

struct CLIResponse: Codable {
    var error: String?
    /// What the app did, for the tool to print.
    var message: String?
    var job: String?
    /// The step that a job is on, and how much of it is done, from 0 to 1.
    var step: String?
    var progress: Double?
    var done = false
    /// The file that a write job made, in Muskey's cache.
    var output: String?
    var link: String?
    var version: String?
    /// The jobs of `add`, one for each link, in the order that they run.
    var jobs: [String]?
    /// The album of an `album` request. The job's output is the album's folder.
    var album: AlbumStatus?
}

/// Sends a request to the running app and waits for its answer. Nil when the app isn't running.
func sendToMuskey(_ request: CLIRequest, timeout: TimeInterval = 10) throws -> CLIResponse? {
    guard let port = CFMessagePortCreateRemote(nil, muskeyPortName) else { return nil }
    let data = try JSONEncoder().encode(request)
    var reply: Unmanaged<CFData>?
    let status = CFMessagePortSendRequest(port, 1, data as CFData, 2, timeout, CFRunLoopMode.defaultMode.rawValue, &reply)
    guard status == kCFMessagePortSuccess else {
        throw NSError(domain: "muskey", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Muskey didn't answer (message port status \(status))"])
    }
    guard let reply = reply?.takeRetainedValue() as Data? else { return CLIResponse(error: "Muskey sent an empty answer") }
    return try JSONDecoder().decode(CLIResponse.self, from: reply)
}
