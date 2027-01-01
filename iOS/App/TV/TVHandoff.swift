import Foundation
import Network

/// The connection between Muskey on an iPhone or iPad and Muskey on an Apple TV. While Muskey runs on the TV, it
/// advertises `serviceType` on the network. The iPhone connects to it and hands over the Mac that has the song, with
/// the Mac's pairing key, and the song with the moment that it plays at. The TV plays the song from the Mac the way the
/// iPhone does, at `/api/file`. Afterwards the iPhone sends play, pause and seek, and the changes of the key, the tempo,
/// the loop and the instruments, and the TV reports where the song is and what it plays. The Siri Remote changes the
/// same on the TV, which the reports carry back to the iPhone (`Report.remoteChanges`), and asks the iPhone for the next
/// song (`Request`). Every field added after the first version is optional, so an older app ignores it.
///
/// Each message is one JSON object on a line of its own. The pairing key travels in the clear on the local network, as
/// it does in the iPhone's own requests to the Mac over plain HTTP on the same network.
enum TVHandoff {
    static let serviceType = "_muskey-tv._tcp"
    /// Goes up when a message changes in a way that an older app can't read.
    static let version = 1
    /// A line longer than this ends the connection: the largest message is a play with its cover, about 300 KB.
    static let maxLine = 4 * 1024 * 1024

    /// The song that the TV plays, from the Mac's folders.
    struct Song: Codable, Equatable, Sendable {
        /// The Mac's id of the song, which `/api/file?song=` takes.
        var entry: String
        var title: String
        var artist: String
        var album: String
        var duration: Double
        /// The extension of the song's file, for the type of a URL that has none.
        var ext: String?
        /// The cover as a JPEG, at most `coverSide` pixels on its longest side.
        var cover: Data?
        /// The song's original key and tempo, as its tags or the Mac's analysis have them. Nil when unknown.
        var key: MusicKey?
        var bpm: Double?
    }

    static let coverSide = 1000.0

    struct Play: Codable, Equatable, Sendable {
        var mac: MacInfo
        /// The address that the iPhone reached the Mac at last, which the TV tries along with the Mac's own addresses.
        var base: String?
        var song: Song
        var position: Double
        var playing: Bool
        /// The key, the tempo and the instruments that the song starts with, from the song's memory on the iPhone.
        var changes: Changes?
        /// The iPhone's shelves and hidden albums, for the TV's library.
        var shelves: Shelves?
        /// Fade between songs in the iPhone's Settings, which the TV keeps. Missing from an older iPhone.
        var fade: Bool?
        /// Fade on pause, the same way.
        var pauseFade: Bool?
        /// Loudness normalization for the song. Missing from an older iPhone.
        var level: Level?
        /// Another number for each play, which the TV's reports repeat, so the iPhone knows the plays that a report came after.
        var turn: Int?
        /// The entry of the song that ended, when this one follows it. A TV that moved on by then ignores the play.
        var after: String?
    }

    /// Loudness normalization in the iPhone's Settings, which the TV keeps, and the linear gain of the song that plays.
    /// Without a gain, the TV measures the song.
    struct Level: Codable, Equatable, Sendable {
        var on = true
        var gain: Float?
    }

    /// The albums that the iPhone put on its shelves, which the TV's library shows before its first album and after its last
    /// one, as the iPhone's vinyl cabinet does, and the albums that it hides. A play carries them, and the TV keeps the last
    /// ones for each Mac.
    struct Shelves: Codable, Equatable, Sendable {
        /// When each album of the top shelf was put there, in seconds since 1970, by the album's id.
        var top: [String: Double] = [:]
        /// The ids of the hidden albums, newest first.
        var hidden: [String] = []
        /// The iPhone's changes of the lists with their times, which the TV merges with the Mac's lists. Only they have the
        /// bottom shelf. Missing from an older iPhone.
        var marks: ShelfMarks?
    }

    /// The timed lyrics of the song on the TV while the iPhone shows them. No lines hide them, and so does the next play.
    struct Lyrics: Codable, Equatable, Sendable {
        /// The Mac's id of the song that they belong to.
        var entry: String
        var lines: [LyricLine]
        /// The times are worked out from the length of each line, so the lines scroll by without one marked as sung.
        var estimated = false
        /// How far `lines` were moved from the times that the lyrics came with. Nil when no shift was ever set.
        var shift: Double?
        /// When the shift was set, in seconds since 1970. Missing from an older iPhone.
        var shiftAt: Double?
    }

    /// The Siri Remote moved the lines of a song's lyrics (`LyricsShift`).
    struct LyricsMove: Codable, Equatable, Sendable {
        var entry: String
        var shift: Double
        /// The times that the shift belongs to.
        var mark: String
        /// When it was set. Such a TV also has the Mac keep the shift. Missing from an older TV, which doesn't.
        var at: Double?
    }

    /// What plays differently from the song as it is: the key, the tempo, the region loop and the volume of each
    /// instrument. The iPhone sends all of them after any of them changes, and the TV reports the ones that it plays.
    struct Changes: Codable, Equatable, Sendable {
        var semitones = 0
        var speed = 1.0
        /// The region loop's start and end, in seconds of the song.
        var loop: [Double]?
        /// The volume of each instrument by the raw value of its `Stem`, from 0 to 1.5. A missing one plays at 100%.
        var volumes: [Float] = []

        var loopRange: ClosedRange<Double>? {
            guard let loop, loop.count == 2, loop[1] > loop[0] else { return nil }
            return loop[0] ... loop[1]
        }

        /// An instrument plays at another volume than its own, which needs the song's stems.
        var instrumentsChanged: Bool { volumes.contains { abs($0 - 1) > 0.001 } }

        func volume(of stem: Stem) -> Float { stem.rawValue < volumes.count ? volumes[stem.rawValue] : 1 }
    }

    /// Lock key, Lock tempo and Lock instruments: the next songs get the key, the tempo and the instruments that play
    /// now. The iPhone sends its locks when they differ from the ones that the TV reports, and takes the TV's when they
    /// were changed with the Siri Remote.
    struct Locks: Codable, Equatable, Sendable {
        var key = false
        var tempo = false
        var instruments = false
    }

    /// The songs around the one that plays, as the iPhone that drives the TV has them, for Previous, Next and Shuffle
    /// on the TV. Sent when they change.
    struct Queue: Codable, Equatable, Sendable {
        var hasPrevious = false
        var hasNext = false
        var canShuffle = false
        var shuffled = false
        /// The songs of the list around the one that plays, in the order that they play, for the records at the edges
        /// of the TV's screen and the songs on the back of its record. Nil from an iPhone that doesn't send them.
        var songs: [Listed]?
        /// Where the song that plays is in `songs`.
        var index: Int?
        /// The list's name and artist, for the back of the TV's record: an album's, an artist's, or the Queue.
        var title: String?
        var artist: String?
        /// The entry of the song that plays, and the songs after it, in the order that they play. The TV plays them without
        /// the iPhone, which iOS stops soon after its screen locks. Missing from an older iPhone.
        var entry: String?
        var next: [Following]?
        /// The song repeats.
        var repeats: Bool?
    }

    /// A song that the TV can play after the one that plays, without the iPhone.
    struct Following: Codable, Equatable, Sendable {
        /// The iPhone's id of the song.
        var id: String
        var song: Song
        /// The Mac that has the song, when it isn't the Mac of the song that plays.
        var mac: MacInfo?
        /// The key, the tempo and the instruments from the song's memory on the iPhone.
        var changes: Changes?
        var gain: Float?
    }

    /// A song of the list of the iPhone that drives the TV.
    struct Listed: Codable, Equatable, Sendable {
        /// The iPhone's id of the song, which a pick on the TV sends back.
        var id: String
        var title: String
        var artist: String
        var album: String
        var duration: Double
        var trackNumber: Int
        /// The Mac that has the song and the Mac's id of it, for its cover. Nil for a song that only the iPhone has.
        var macID: String?
        var macSong: String?
    }

    /// What the Siri Remote asks of the iPhone that drives the TV, which plays the next or the previous song of its
    /// list, or shuffles it, and hands the song over as usual.
    enum Request: String, Codable, Sendable {
        case next, previous, shuffle
        /// The list plays in its own order again, from the song that plays, after Shuffle.
        case inOrder
    }

    enum Control: String, Codable, Sendable {
        case play, pause, seek
        /// The song stops on the TV, which waits for an iPhone again: the output moved back to the iPhone or the Mac.
        case stop
    }

    enum Failure: String, Codable, Sendable {
        /// None of the Mac's addresses answered with the key.
        case macUnreachable
        /// The Mac answered, and the file didn't play.
        case unplayable
    }

    /// What the TV plays, sent every second while an iPhone is connected, and at once after each change.
    struct Report: Codable, Equatable, Sendable {
        var entry: String?
        /// The song is heard now, as opposed to paused or still loading.
        var playing: Bool
        var position: Double
        var duration: Double?
        /// The TV still looks for the Mac or loads the file.
        var loading: Bool
        /// The song played to its end.
        var ended: Bool
        var failure: Failure?
        /// The changes that the TV plays. Nil from a TV that plays the song as it is.
        var changes: Changes?
        /// How far the Mac got with separating the instruments for the TV, from 0 to 1, while it separates them.
        var separating: Double?
        /// The instruments couldn't be separated, and they play as they are until the iPhone asks again.
        var stemsFailed: Bool?
        /// The TV's locks. Nil from a TV that has none.
        var locks: Locks?
        /// How many changes the Siri Remote made since Muskey opened on the TV: the key, the tempo, the loop, the
        /// instruments or a lock. When it goes up, the iPhone takes the changes and the locks of this report into its
        /// player.
        var remoteChanges: Int?
        /// The number of the last play that the TV got.
        var turn: Int?
        /// The iPhone's id of the song, when the TV moved on to it without the iPhone.
        var movedTo: String?
    }

    struct Message: Codable, Sendable {
        var version = TVHandoff.version
        var play: Play?
        var control: Control?
        /// The moment that `seek` moves the song to.
        var seconds: Double?
        var report: Report?
        /// Asks the TV for a report at once, from an iPhone that connects again to a TV that plays already.
        var hello: Bool?
        /// The key, the tempo, the loop and the instruments changed on the iPhone.
        var changes: Changes?
        /// Asks the TV to have the instruments separated again, after they failed.
        var retryStems: Bool?
        /// Loudness normalization was turned on or off on the iPhone, or the song's loudness was found there.
        var level: Level?
        /// The lyrics that the iPhone shows, or none after the iPhone hides them.
        var lyrics: Lyrics?
        /// The iPhone's locks, from the iPhone.
        var locks: Locks?
        /// The songs around the one that plays, from the iPhone.
        var queue: Queue?
        /// From the TV: Next, Previous or Shuffle on the Siri Remote.
        var request: Request?
        /// From the TV: the iPhone's id of the song of its list that was chosen on the back of the TV's record.
        var pick: String?
        /// From the TV: the lines of the lyrics were moved with the Siri Remote.
        var lyricsMove: LyricsMove?

        init(play: Play? = nil, control: Control? = nil, seconds: Double? = nil, report: Report? = nil, hello: Bool? = nil,
             changes: Changes? = nil, retryStems: Bool? = nil, lyrics: Lyrics? = nil, locks: Locks? = nil, queue: Queue? = nil,
             request: Request? = nil, pick: String? = nil, level: Level? = nil, lyricsMove: LyricsMove? = nil) {
            self.play = play
            self.control = control
            self.seconds = seconds
            self.report = report
            self.hello = hello
            self.changes = changes
            self.retryStems = retryStems
            self.lyrics = lyrics
            self.locks = locks
            self.queue = queue
            self.request = request
            self.pick = pick
            self.level = level
            self.lyricsMove = lyricsMove
        }
    }

    static func encode(_ message: Message) -> Data? {
        guard var data = try? JSONEncoder().encode(message) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Splits the bytes that arrive into lines, and decodes each line. A line that doesn't decode is skipped.
    struct Lines {
        private var buffer = Data()

        /// Nil when a line grew past `maxLine`.
        mutating func append(_ data: Data) -> [Message]? {
            buffer.append(data)
            var messages: [Message] = []
            while let end = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex ..< end]
                buffer = Data(buffer[buffer.index(after: end)...])
                if let message = try? JSONDecoder().decode(Message.self, from: line) { messages.append(message) }
            }
            return buffer.count > maxLine ? nil : messages
        }
    }
}

/// One connection between an iPhone and a TV, on either side. Its callbacks run on the main queue.
@MainActor
final class TVChannel {
    enum Phase: Equatable { case starting, ready, closed }

    let connection: NWConnection
    private(set) var phase = Phase.starting
    var onMessage: ((TVHandoff.Message) -> Void)?
    var onClose: (() -> Void)?
    private var lines = TVHandoff.Lines()
    private var waiters: [CheckedContinuation<Bool, Never>] = []

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.changed(state) }
        }
        connection.start(queue: .main)
        receive()
    }

    /// Waits until the connection is ready, at most `seconds`. A connection that is refused or waits for the network
    /// ends at once, so the caller can try another address.
    func waitUntilReady(seconds: Double) async -> Bool {
        if phase != .starting { return phase == .ready }
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, phase == .starting else { return }
            close()
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func send(_ message: TVHandoff.Message) {
        guard phase != .closed, let data = TVHandoff.encode(message) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func close() {
        guard phase != .closed else { return }
        phase = .closed
        connection.cancel()
        resume(false)
        onClose?()
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard phase == .starting else { return }
            phase = .ready
            resume(true)
        case .failed, .cancelled:
            close()
        case .waiting:
            // A refused connection waits for the network to change, which never helps a TV that isn't listening.
            if phase == .starting { close() }
        default:
            break
        }
    }

    private func resume(_ ready: Bool) {
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume(returning: ready) }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, self.phase != .closed else { return }
                if let data, !data.isEmpty {
                    guard let messages = self.lines.append(data) else {
                        self.close()
                        return
                    }
                    for message in messages { self.onMessage?(message) }
                }
                if complete || error != nil { self.close() } else { self.receive() }
            }
        }
    }
}
