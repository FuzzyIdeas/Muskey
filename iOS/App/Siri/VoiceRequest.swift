import Foundation

/// What a person asked Siri to play, read from the words after "play": the name of a song, an album, a playlist or an
/// artist, or nothing in particular.
struct VoiceRequest: Equatable {
    enum Kind { case song, album, artist }

    /// The name to search for. Nil asks for a random album or playlist.
    var name: String?
    /// The kind that the words name, as "the album" does.
    var kind: Kind?

    init(_ words: String) {
        var words = words.lowercased().split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters.subtracting(.init(charactersIn: "&"))) }
            .filter { !$0.isEmpty }
        if words.count > 1, words.first == "play" { words.removeFirst() }
        // "… on Muskey", which Siri may leave in. A song can end in "on" or "in", so only the pair is cut.
        if words.count > 1, Self.appNames.contains(words[words.count - 1]), ["on", "in", "with", "from", "using"].contains(words[words.count - 2]) {
            words.removeLast(2)
        }
        if words.isEmpty || Self.anything.contains(words.joined(separator: " ")) || (words.count == 1 && Self.appNames.contains(words[0])) { return }
        for (lead, kind) in Self.leads where words.count > lead.count && Array(words.prefix(lead.count)) == lead {
            self.kind = kind
            words.removeFirst(lead.count)
            break
        }
        name = words.joined(separator: " ")
    }

    private static let appNames: Set = ["muskey", "musky", "muskie"]
    private static let anything: Set = [
        "something", "anything", "something else", "something random", "anything else", "music", "some music", "my music", "a song",
        "some songs", "songs", "my songs", "random", "a random song", "a random album", "an album", "a random playlist", "a playlist", "whatever",
    ]
    /// Longer ones first. A name that starts with such a word on its own, like a song called "Songs", keeps it.
    private static let leads: [([String], Kind)] = [
        (["something", "by"], .artist), (["some", "music", "by"], .artist), (["some", "songs", "by"], .artist), (["music", "by"], .artist),
        (["songs", "by"], .artist), (["music", "from"], .artist), (["the", "artist"], .artist), (["the", "song"], .song), (["the", "track"], .song),
        (["the", "album"], .album), (["the", "playlist"], .album), (["my", "playlist"], .album),
    ]
}

/// What a request found in the library.
enum VoiceMatch {
    case song(Song), album(Album), artist(String)
}

extension AppModel {
    /// The best match for a request that can play now, or else the best match, or nil when nothing has the name.
    func voiceMatch(_ request: VoiceRequest) -> (match: VoiceMatch, playable: Bool)? {
        guard let name = request.name else {
            var random = SystemRandomNumberGenerator()
            return Self.randomAlbum(of: library.artists.flatMap(\.albums), besides: player.song.map(library.albumID(of:)), playable: canPlay, using: &random)
                .map { (.album($0.album), true) }
        }
        var matches: [(match: VoiceMatch, playable: Bool)] = []
        for hit in library.jump(name) {
            switch hit {
            case let .song(song) where request.kind == nil || request.kind == .song: matches.append((.song(song), canPlay(song)))
            case let .album(album) where request.kind == nil || request.kind == .album: matches.append((.album(album), album.songs.contains(where: canPlay)))
            case let .artist(name, albums) where request.kind == nil || request.kind == .artist:
                matches.append((.artist(name), albums.contains { $0.songs.contains(where: canPlay) }))
            default: break
            }
            // A match further down only shares a word with the name.
            if matches.count == 10 { break }
        }
        return matches.first(where: \.playable) ?? matches.first
    }

    /// The same, for an app that iOS just started for the request: its songs are listed, and its Macs answer, within a
    /// few seconds.
    func waitForVoiceMatch(_ request: VoiceRequest, seconds: Double = 6) async -> VoiceMatch? {
        let started = Date()
        while true {
            let waited = Date().timeIntervalSince(started)
            let found = voiceMatch(request)
            if let found, found.playable, !library.localSongs.isEmpty || waited > 1.5 { return found.match }
            if waited > seconds || (found == nil && waited > 2.5 && !library.scanning) { return found?.match }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }

    enum VoiceFailure: Error, Equatable, CustomLocalizedStringResourceConvertible {
        case recording, notFound, unreachable(String), failed(String)

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .recording: "Muskey is recording"
            case .notFound: "Not found in Muskey"
            case let .unreachable(name): "The Mac that has “\(name)” is not reachable"
            case let .failed(name): "“\(name)” could not be played"
            }
        }
    }

    enum VoicePlace { case now, next, last }

    /// Plays what Siri was asked for: a song goes on with its album, an album or a playlist starts from its first song,
    /// and an artist's songs are shuffled, so that the same request doesn't start with the same song each time.
    func play(_ match: VoiceMatch, place: VoicePlace = .now, shuffled: Bool = false, repeated: Bool = false) async throws {
        guard studio?.state != .recording, studio?.state != .preRoll else { throw VoiceFailure.recording }
        let name: String, songs: [Song], context: PlaybackContext
        switch match {
        case let .song(song): (name, songs, context) = (song.title, [song], library.album(of: song).map { .album(id: $0.id) } ?? .single)
        case let .album(album): (name, songs, context) = (album.title, album.songs, .album(id: album.id))
        case let .artist(artist): (name, songs, context) = (artist, library.songs(ofArtist: artist), .artist(name: artist))
        }
        let playable = songs.filter(canPlay)
        guard let first = playable.first else { throw songs.isEmpty ? VoiceFailure.notFound : .unreachable(name) }
        if player.song != nil, place != .now {
            if place == .last { library.enqueue(playable) } else { library.queueIDs.insert(contentsOf: playable.map(\.id), at: 0) }
            return
        }
        if SongsState.kept?.padColumns != true { face = .player }
        discFace = .record
        var one = false, artist = false
        if case .song = match { one = true }
        if case .artist = match { artist = true }
        if !one, shuffled || artist, let start = playable.randomElement() {
            // Another list ends the shuffle of the one that plays, which `shuffle` would only order again.
            if player.context == context { await player.play(start, context: .single) }
            await player.shuffle(playable, context: context)
        } else {
            await player.play(first, context: context)
        }
        player.repeatSong = one && repeated
        if player.activity?.failed == true { throw VoiceFailure.failed(name) }
    }
}
