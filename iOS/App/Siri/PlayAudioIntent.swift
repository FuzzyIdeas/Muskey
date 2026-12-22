import AppIntents
import MediaIntents
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Siri")

/// "Play … on Muskey": Siri hands the words to `MuskeyAudioQuery`, which finds the music, and performs this with it, also
/// while Muskey is in the background or isn't running.
@AppIntent(schema: .audio.playAudio)
struct PlayAudioIntent: AudioPlaybackIntent {
    /// Shortcuts lists Play Something instead, which needs no words.
    static let isAssistantOnly = true

    var audioEntity: MuskeyAudio
    var playbackAttributes: Set<PlaybackAttributes>
    var warmupAudioQueueResult: WarmupAudioQueueResult?
    var queueLocation: QueueInsertionLocation?

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let model = AppModel.shared else { throw AppModel.VoiceFailure.notFound }
        guard let match = await model.match(for: audioEntity) else { throw AppModel.VoiceFailure.notFound }
        let place: AppModel.VoicePlace = switch queueLocation {
        case .next: .next
        case .tail: .last
        case nil: .now
        }
        log.info("playing what Siri asked for")
        try await model.play(match, place: place, shuffled: playbackAttributes.contains(.shuffle), repeated: playbackAttributes.contains(.repeat))
        return .result()
    }
}

/// A random album or playlist, for Shortcuts, the Action button and "Play something on Muskey" where Siri knows only the
/// App Shortcuts.
struct PlaySomethingIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Something"
    static let description = IntentDescription("Play a random album or playlist")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let model = AppModel.shared, let match = await model.waitForVoiceMatch(VoiceRequest("something")) else {
            throw AppModel.VoiceFailure.notFound
        }
        try await model.play(match)
        return .result()
    }
}

/// Finds the music for the words that Siri heard.
struct MuskeyAudioQuery: IntentValueQuery {
    @MainActor
    func values(for input: AudioSearch) async throws -> [MuskeyAudio] {
        guard let model = AppModel.shared else { return [] }
        let request: VoiceRequest
        switch input.criteria {
        case let .searchQuery(words): request = VoiceRequest(words)
        case .unspecified: request = VoiceRequest("")
        case .url: return []
        @unknown default: return []
        }
        let match = await model.waitForVoiceMatch(request)
        log.info("Siri asked for \(request.name ?? "anything", privacy: .private), found \(match != nil, privacy: .public)")
        return match.map { [MuskeyAudio($0)] } ?? []
    }
}

@UnionValue
enum MuskeyAudio {
    case song(SongEntity)
    case album(AlbumEntity)
    case artist(ArtistEntity)

    @MainActor
    init(_ match: VoiceMatch) {
        switch match {
        case let .song(song): self = .song(SongEntity(song))
        case let .album(album): self = .album(AlbumEntity(album))
        case let .artist(name): self = .artist(ArtistEntity(name))
        }
    }
}

extension AppModel {
    /// The music that an entity stands for, as the library has it now.
    func match(for audio: MuskeyAudio) async -> VoiceMatch? {
        await libraryListed()
        switch audio {
        case let .song(entity): return library.song(id: entity.id).map(VoiceMatch.song)
        case let .album(entity): return library.album(id: entity.id).map(VoiceMatch.album)
        case let .artist(entity): return library.songs(ofArtist: entity.id).isEmpty ? nil : .artist(entity.id)
        }
    }

    /// Waits for the songs of an app that was just started, a few seconds at most.
    func libraryListed() async {
        for _ in 0 ..< 20 where library.localSongs.isEmpty && (library.scanning || library.artists.isEmpty) {
            try? await Task.sleep(for: .milliseconds(150))
        }
    }
}

// MARK: Entities

@AppEntity(schema: .audio.song)
struct SongEntity {
    static let defaultQuery = SongEntityQuery()

    let id: String
    var title: String
    var artistName: String
    var composerName: String?
    var albumTitle: String?
    var artists: [ArtistEntity]
    var album: AlbumEntity?
    var composers: [ArtistEntity]
    var internationalStandardRecordingCode: String?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(artistName)") }

    init(_ song: Song) {
        id = song.id
        title = song.title
        artistName = song.artist
        albumTitle = song.album
        artists = [ArtistEntity(song.artist)]
        composers = []
    }

    struct SongEntityQuery: EntityStringQuery {
        @MainActor
        func entities(for identifiers: [String]) async throws -> [SongEntity] {
            guard let model = AppModel.shared else { return [] }
            await model.libraryListed()
            return identifiers.compactMap { model.library.song(id: $0).map(SongEntity.init) }
        }

        @MainActor
        func entities(matching words: String) async throws -> [SongEntity] {
            guard let model = AppModel.shared else { return [] }
            await model.libraryListed()
            return model.library.jump(words).compactMap { if case let .song(found) = $0 { SongEntity(found) } else { nil } }.prefix(10).map { $0 }
        }
    }
}

/// An album or a playlist.
@AppEntity(schema: .audio.album)
struct AlbumEntity {
    static let defaultQuery = AlbumEntityQuery()

    let id: String
    var title: String
    var artistName: String
    var artists: [ArtistEntity]
    var universalProductCode: String?

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(artistName)") }

    init(_ album: Album) {
        id = album.id
        title = album.title
        artistName = album.artist
        artists = [ArtistEntity(album.artist)]
    }

    struct AlbumEntityQuery: EntityStringQuery {
        @MainActor
        func entities(for identifiers: [String]) async throws -> [AlbumEntity] {
            guard let model = AppModel.shared else { return [] }
            await model.libraryListed()
            return identifiers.compactMap { model.library.album(id: $0).map(AlbumEntity.init) }
        }

        @MainActor
        func entities(matching words: String) async throws -> [AlbumEntity] {
            guard let model = AppModel.shared else { return [] }
            await model.libraryListed()
            return model.library.jump(words).compactMap { if case let .album(found) = $0 { AlbumEntity(found) } else { nil } }.prefix(10).map { $0 }
        }
    }
}

@AppEntity(schema: .audio.artist)
struct ArtistEntity {
    static let defaultQuery = ArtistEntityQuery()

    let id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ name: String) {
        id = name
        self.name = name
    }

    struct ArtistEntityQuery: EntityStringQuery {
        @MainActor
        func entities(for identifiers: [String]) async throws -> [ArtistEntity] {
            guard let model = AppModel.shared else { return [] }
            await model.libraryListed()
            return identifiers.filter { !model.library.songs(ofArtist: $0).isEmpty }.map(ArtistEntity.init)
        }

        @MainActor
        func entities(matching words: String) async throws -> [ArtistEntity] {
            guard let model = AppModel.shared else { return [] }
            await model.libraryListed()
            return model.library.jump(words).compactMap { if case let .artist(name, _) = $0 { ArtistEntity(name) } else { nil } }
        }
    }
}

/// Part of the schema's intent. Muskey prepares no queue ahead of a play.
@AppEntity(schema: .audio.warmupAudioQueueResult)
struct WarmupAudioQueueResult {
    static let defaultQuery = WarmupQuery()

    let id: String

    var displayRepresentation: DisplayRepresentation { "Queue" }

    struct WarmupQuery: EntityStringQuery {
        func entities(for _: [String]) async throws -> [WarmupAudioQueueResult] { [] }
        func entities(matching _: String) async throws -> [WarmupAudioQueueResult] { [] }
    }
}

@AppEnum(schema: .audio.playbackAttributes)
enum PlaybackAttributes: String {
    case shuffle, `repeat`

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.shuffle: "Shuffle", .repeat: "Repeat"]
}

@AppEnum(schema: .audio.queueInsertionLocation)
enum QueueInsertionLocation: String {
    case next, tail

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.next: "Play Next", .tail: "Play Last"]
}
