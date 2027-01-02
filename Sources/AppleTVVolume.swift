import Foundation
import Network
import OSLog

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "AppleTV")

/// The volume of the speakers that a paired TV plays on, over one remote control session that stays open while the volume is
/// asked for or changed, since opening one for each step of a slide would take longer than the slide.
actor TVVolumeLink {
    /// What the TV said about its speakers, by their identifiers in uppercase.
    struct Levels {
        private(set) var playing: [String] = []
        private(set) var levels: [String: Float] = [:]
        private var exact: [String: Bool] = [:]

        /// Takes a message of the TV, and says whether it was about the volume or the speakers.
        mutating func take(_ message: ProtoFields) -> Bool {
            if let speakers = TVSpeakerMessage.playing(in: message) {
                playing = speakers.map { $0.uppercased() }
                return true
            }
            if let change = message.message(56), let speaker = change.text(3), let level = change.floats[1] {
                levels[speaker.uppercased()] = level
                return true
            }
            if let change = message.message(68), let speaker = change.text(4), let can = change.message(1) {
                // 2 sets a level, and 3 does that and takes steps. 1 only takes steps, as a TV set does over HDMI.
                exact[speaker.uppercased()] = can.numbers[1] == 1 && (can.numbers[2] ?? 0) >= 2
                return true
            }
            return false
        }

        /// The speakers that play now and take a level.
        var speakers: [String] { playing.filter { exact[$0] == true && levels[$0] != nil } }
        /// The level of the first one, from 0 to 1. Nil when no speaker that plays takes one.
        var level: Double? { speakers.first.flatMap { levels[$0] }.map(Double.init) }

        /// The new level of each speaker once the first one is at `level`. Speakers that play together keep their distance.
        mutating func set(_ level: Double) -> [(speaker: String, level: Float)] {
            guard let first = speakers.first, let before = levels[first] else { return [] }
            let change = Float(level) - before
            return speakers.map { speaker in
                let next = max(0, min(1, (levels[speaker] ?? 0) + change))
                levels[speaker] = next
                return (speaker, next)
            }
        }
    }

    private let name: String
    private let credentials: HAPCredentials
    private let endpoint: NWEndpoint
    private var session: AirPlaySession?
    private var opening: Task<AirPlaySession, Error>?
    private var reader: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var state = Levels()

    /// How long the session stays open after its last use.
    private static let idleTime: Duration = .seconds(45)
    /// The TV sends the volume of its speakers right after the session opens.
    private static let firstLevel = 2.5

    init(name: String, credentials: HAPCredentials, endpoint: NWEndpoint? = nil) {
        self.name = name
        self.credentials = credentials
        self.endpoint = endpoint ?? .service(name: name, type: "_airplay._tcp", domain: "local.", interface: nil)
    }

    /// The volume from 0 to 1, after it is set to `wanted` if that is given. Nil when the TV plays on a speaker whose volume
    /// only its own remote changes.
    func level(setting wanted: Double? = nil) async throws -> Double? {
        let session = try await open()
        stayOpen()
        if let wanted {
            do {
                for change in state.set(max(0, min(1, wanted))) {
                    try await session.send(TVSpeakerMessage.volume(change.level, of: change.speaker, id: UUID().uuidString))
                }
            } catch {
                close()
                throw error
            }
        }
        return state.level
    }

    func close() {
        idle?.cancel()
        reader?.cancel()
        let ended = session
        session = nil
        state = Levels()
        if let ended { Task { await ended.close() } }
    }

    private func stayOpen() {
        idle?.cancel()
        idle = Task {
            try? await Task.sleep(for: Self.idleTime)
            if !Task.isCancelled { close() }
        }
    }

    private func open() async throws -> AirPlaySession {
        if let session { return session }
        if let opening { return try await opening.value }
        let task = Task { try await connect() }
        opening = task
        defer { opening = nil }
        return try await task.value
    }

    private func connect() async throws -> AirPlaySession {
        let started = Date()
        let new = AirPlaySession(endpoint)
        let timer = Task {
            try await Task.sleep(for: .seconds(8))
            await new.close()
        }
        defer { timer.cancel() }
        do {
            try await new.open(credentials, identity: .current)
            try await new.send(TVSpeakerMessage.deviceInfo(id: UUID().uuidString, name: AppleTVIdentity.current.name,
                                                           clientID: String(decoding: credentials.clientID, as: UTF8.self)))
            state = Levels()
            while state.playing.isEmpty {
                for message in try await new.read() { _ = state.take(message) }
            }
            try await new.send(TVSpeakerMessage.connected(id: UUID().uuidString))
            try await new.send(TVSpeakerMessage.volumeUpdates(id: UUID().uuidString))
        } catch {
            await new.close()
            throw error
        }
        session = new
        reader = Task { await read(new) }
        let asked = Date()
        while state.level == nil, session === new, Date().timeIntervalSince(asked) < Self.firstLevel {
            try? await Task.sleep(for: .milliseconds(50))
        }
        log.notice("\(String(format: "the volume of %@ is %@ after %.2f s", self.name, self.state.level.map { String(format: "%.2f", $0) } ?? "not adjustable", Date().timeIntervalSince(started)), privacy: .public)")
        return new
    }

    private func read(_ from: AirPlaySession) async {
        while !Task.isCancelled, let messages = try? await from.read() {
            guard session === from else { return }
            for message in messages { _ = state.take(message) }
        }
        if session === from { close() }
    }
}
