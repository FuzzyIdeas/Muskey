import Foundation
import Network
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "AppleTV")

// Picks the speaker that an Apple TV plays on, as pyatv's `atvremote set_output_devices=<id>` does. The commands of the
// TV's Companion service (AppleTVLink.swift) can't change it, so this opens a remote control session over AirPlay: pair
// verify with the keys of the same pairing, an event channel, which the TV wants to have before anything else, and a data
// channel, which carries the messages of MediaRemote as protobufs. The session lasts for a second or two.

// MARK: - Protobuf

/// The few shapes of a protobuf that the messages need: numbers, texts and messages inside messages.
struct ProtoWriter {
    private(set) var data = Data()

    static func varint(_ value: UInt64) -> Data {
        var value = value, out = Data()
        while value >= 0x80 {
            out.append(UInt8(value & 0x7F) | 0x80)
            value >>= 7
        }
        out.append(UInt8(value))
        return out
    }

    mutating func number(_ field: Int, _ value: Int) { data += Self.varint(UInt64(field << 3)) + Self.varint(UInt64(value)) }
    mutating func float(_ field: Int, _ value: Float) {
        data += Self.varint(UInt64(field << 3 | 5)) + withUnsafeBytes(of: value.bitPattern.littleEndian) { Data($0) }
    }

    mutating func flag(_ field: Int, _ value: Bool) { number(field, value ? 1 : 0) }
    mutating func bytes(_ field: Int, _ value: Data) { data += Self.varint(UInt64(field << 3 | 2)) + Self.varint(UInt64(value.count)) + value }
    mutating func text(_ field: Int, _ value: String) { bytes(field, Data(value.utf8)) }
}

struct ProtoFields {
    private(set) var numbers: [Int: UInt64] = [:]
    private(set) var blobs: [Int: [Data]] = [:]
    private(set) var floats: [Int: Float] = [:]

    /// Nil for bytes that aren't a protobuf.
    init?(_ data: Data) {
        var rest = data[...]
        while !rest.isEmpty {
            guard let tag = Self.varint(&rest) else { return nil }
            let field = Int(truncatingIfNeeded: tag >> 3)
            switch tag & 7 {
            case 0:
                guard let value = Self.varint(&rest) else { return nil }
                numbers[field] = value
            case 2:
                guard let length = Self.varint(&rest), length <= UInt64(rest.count) else { return nil }
                blobs[field, default: []].append(Data(rest.prefix(Int(length))))
                rest = rest.dropFirst(Int(length))
            case 1, 5:
                let size = tag & 7 == 1 ? 8 : 4
                guard rest.count >= size else { return nil }
                if size == 4 { floats[field] = Float(bitPattern: rest.prefix(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }) }
                rest = rest.dropFirst(size)
            default: return nil
            }
        }
    }

    static func varint(_ data: inout Data.SubSequence) -> UInt64? {
        var value: UInt64 = 0
        for shift in stride(from: UInt64(0), to: 64, by: 7) {
            guard let byte = data.popFirst() else { return nil }
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return value }
        }
        return nil
    }

    func text(_ field: Int) -> String? { blobs[field]?.last.flatMap { String(data: $0, encoding: .utf8) } }
    func message(_ field: Int) -> ProtoFields? { blobs[field]?.last.flatMap(ProtoFields.init) }
    func messages(_ field: Int) -> [ProtoFields] { blobs[field]?.compactMap(ProtoFields.init) ?? [] }
}

/// The messages of MediaRemote that pick a speaker.
enum TVSpeakerMessage {
    enum Kind: Int { case deviceInfo = 15, deviceInfoUpdate = 37, connectionState = 38, modifyOutput = 48, updates = 16, setVolume = 51 }

    static func message(_ kind: Kind, field: Int, id: String, body: ProtoWriter) -> Data {
        var message = ProtoWriter()
        message.number(1, kind.rawValue)
        message.text(2, id)
        message.number(4, 0)
        message.bytes(field, body.data)
        message.text(85, UUID().uuidString)
        return message.data
    }

    /// What the TV wants to know first. It answers with its own, which names the speakers that it plays on.
    static func deviceInfo(id: String, name: String, clientID: String) -> Data {
        var info = ProtoWriter()
        info.text(1, clientID)
        info.text(2, name)
        info.text(3, "iPhone")
        info.text(4, "18A393")
        info.text(5, "com.apple.TVRemote")
        info.text(6, "344.28")
        info.number(7, 1)
        info.number(8, 108)
        info.flag(9, true)
        info.flag(10, true)
        info.text(12, "com.apple.TVMusic")
        for field in [13, 14, 15] { info.flag(field, true) }
        info.number(17, 2)
        info.number(21, 1)
        info.number(22, 1)
        return message(.deviceInfo, field: 20, id: id, body: info)
    }

    static func connected(id: String) -> Data {
        var state = ProtoWriter()
        state.number(1, 2)
        return message(.connectionState, field: 42, id: id, body: state)
    }

    /// Has the TV send the volume of its speakers, now and whenever it changes.
    static func volumeUpdates(id: String) -> Data {
        var updates = ProtoWriter()
        for (field, on) in [(1, false), (2, false), (3, true), (4, false), (5, true)] { updates.flag(field, on) }
        return message(.updates, field: 21, id: id, body: updates)
    }

    /// Sets the volume of a speaker that the TV plays on, from 0 to 1.
    static func volume(_ level: Float, of speaker: String, id: String) -> Data {
        var change = ProtoWriter()
        change.float(1, level)
        change.text(2, speaker)
        return message(.setVolume, field: 55, id: id, body: change)
    }

    /// Plays on these speakers only.
    static func speakers(_ speakers: [String], id: String) -> Data {
        var change = ProtoWriter()
        change.number(1, 1)
        for speaker in speakers { change.text(4, speaker) }
        for speaker in speakers { change.text(7, speaker) }
        return message(.modifyOutput, field: 52, id: id, body: change)
    }

    /// The speakers in a device info of the TV: the TV itself while it plays the sound, and the ones that play with it or
    /// for it. A TV that only sends its sound to a speaker also leads the group, and says so in field 24.
    static func playing(in message: ProtoFields) -> [String]? {
        guard let info = message.message(20) else { return nil }
        let grouped = info.messages(28).compactMap { $0.text(19) }
        return (info.numbers[29] == 1 && info.numbers[24] != 1 ? [info.text(1)].compactMap(\.self) : []) + grouped
    }

    /// The frame of the data channel around a message, which goes in a property list.
    static func frame(_ message: Data, sequence: UInt64) throws -> Data {
        let list = try PropertyListSerialization.data(fromPropertyList: ["params": ["data": ProtoWriter.varint(UInt64(message.count)) + message]],
                                                      format: .binary, options: 0)
        return header(size: 32 + list.count, type: "sync", command: "comm", sequence: sequence) + list
    }

    static func header(size: Int, type: String, command: String, sequence: UInt64) -> Data {
        var data = Data()
        withUnsafeBytes(of: UInt32(size).bigEndian) { data.append(contentsOf: $0) }
        data += Data(type.utf8) + Data(count: 12 - type.utf8.count)
        data += Data(command.utf8) + Data(count: 4 - command.utf8.count)
        withUnsafeBytes(of: sequence.bigEndian) { data.append(contentsOf: $0) }
        return data + Data(count: 4)
    }

    /// The messages in a frame's property list. One that starts with the tag of its first field has no length before it.
    static func messages(in list: Data) -> [ProtoFields] {
        guard let root = try? PropertyListSerialization.propertyList(from: list, format: nil) as? [String: Any],
              let data = (root["params"] as? [String: Any])?["data"] as? Data else { return [] }
        if data.first == 0x08 { return [ProtoFields(data)].compactMap(\.self) }
        var rest = data[...], found: [ProtoFields] = []
        while let length = ProtoFields.varint(&rest), length > 0, length <= UInt64(rest.count) {
            if let message = ProtoFields(Data(rest.prefix(Int(length)))) { found.append(message) }
            rest = rest.dropFirst(Int(length))
        }
        return found
    }
}

// MARK: - Connection

/// The blocks that AirPlay encrypts a connection in: two bytes of length, up to 1024 bytes and a tag.
struct HAPBlocks {
    let outKey: Data
    let inKey: Data
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var waiting = Data()

    init(shared: Data, salt: String, out: String, in: String) {
        outKey = HAPCrypto.hkdf(shared, salt: salt, info: out)
        inKey = HAPCrypto.hkdf(shared, salt: salt, info: `in`)
    }

    private static func nonce(_ counter: UInt64) -> Data { Data(count: 4) + withUnsafeBytes(of: counter.littleEndian) { Data($0) } }

    mutating func seal(_ data: Data) throws -> Data {
        var rest = data[...], out = Data()
        while !rest.isEmpty {
            let block = Data(rest.prefix(1024))
            rest = rest.dropFirst(1024)
            let length = Data([UInt8(block.count & 0xFF), UInt8(block.count >> 8)])
            out += length + (try HAPCrypto.seal(block, key: outKey, nonce: Self.nonce(sent), aad: length))
            sent += 1
        }
        return out
    }

    /// The bytes of the blocks that are complete.
    mutating func open(_ data: Data) throws -> Data {
        waiting += data
        var out = Data()
        while waiting.count >= 2 {
            let length = Data(waiting.prefix(2))
            let size = (Int(length[0]) | Int(length[1]) << 8) + 16
            guard waiting.count >= 2 + size else { break }
            out += try HAPCrypto.open(Data(waiting.dropFirst(2).prefix(size)), key: inKey, nonce: Self.nonce(received), aad: length)
            received += 1
            waiting = Data(waiting.dropFirst(2 + size))
        }
        return out
    }
}

/// One of the three TCP connections of a session.
private actor AirPlaySocket {
    nonisolated let connection: NWConnection
    private var blocks: HAPBlocks?
    private var buffer = Data()

    init(_ endpoint: NWEndpoint) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 6
        connection = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: tcp))
    }

    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<Void, Error>?>(initialState: continuation)
            let finish = { (error: Error?) in
                let continuation = waiting.withLock { held in
                    defer { held = nil }
                    return held
                }
                if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(nil)
                case let .failed(error), let .waiting(error): finish(AppleTVError.unreachable("\(error)"))
                case .cancelled: finish(AppleTVError.timeout)
                default: break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    func encrypt(_ blocks: HAPBlocks) { self.blocks = blocks }

    /// The address at either end.
    nonisolated var hosts: (local: String, remote: NWEndpoint.Host)? {
        guard let path = connection.currentPath, case let .hostPort(local, _)? = path.localEndpoint, case let .hostPort(remote, _)? = path.remoteEndpoint
        else { return nil }
        return ("\(local)".split(separator: "%").first.map(String.init) ?? "127.0.0.1", remote)
    }

    func send(_ data: Data) async throws {
        let sealed = try blocks?.seal(data) ?? data
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: sealed, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: AppleTVError.unreachable("\(error)")) } else { continuation.resume() }
            })
        }
    }

    private func more() async throws {
        let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: error.map { AppleTVError.unreachable("\($0)") } ?? AppleTVError.closed)
                }
            }
        }
        buffer += try blocks?.open(data) ?? data
    }

    /// The next message with the head of an HTTP one: its first line, its headers in lowercase and its body.
    func readHTTP() async throws -> (line: String, headers: [String: String], body: Data) {
        while true {
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    let parts = line.split(separator: ":", maxSplits: 1)
                    if parts.count == 2 { headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces) }
                }
                let length = max(0, headers["content-length"].flatMap(Int.init) ?? 0)
                let rest = buffer[end.upperBound...]
                if rest.count >= length {
                    let body = Data(rest.prefix(length))
                    buffer = Data(rest.dropFirst(length))
                    return (lines.first ?? "", headers, body)
                }
            }
            guard buffer.count < 1 << 20 else { throw AppleTVError.unreadable("an answer without an end") }
            try await more()
        }
    }

    /// The next frame of the data channel.
    func readFrame() async throws -> (type: String, sequence: UInt64, list: Data) {
        while true {
            if buffer.count >= 32 {
                let bytes = [UInt8](buffer.prefix(32))
                let size = bytes[0 ..< 4].reduce(0) { $0 << 8 | Int($1) }
                guard size >= 32, size < 1 << 24 else { throw AppleTVError.unreadable("a frame of \(size) bytes") }
                if buffer.count >= size {
                    let list = Data(buffer.dropFirst(32).prefix(size - 32))
                    buffer = Data(buffer.dropFirst(size))
                    return (String(decoding: bytes[4 ..< 8], as: UTF8.self), bytes[20 ..< 28].reduce(0) { $0 << 8 | UInt64($1) }, list)
                }
            }
            try await more()
        }
    }
}

/// A remote control session with an Apple TV over AirPlay.
actor AirPlaySession {
    private let control: AirPlaySocket
    private var sockets: [AirPlaySocket] = []
    private var events: Task<Void, Never>?
    private var data: AirPlaySocket?
    private var sequence = UInt64.random(in: 0x1_0000_0000 ... 0x1_FFFF_FFFF)
    private var count = 0
    private let session = UInt32.random(in: 1 ... .max)
    private let remote = (dacp: String(format: "%016llX", UInt64.random(in: 1 ... .max)), active: UInt32.random(in: 1 ... .max))

    init(_ endpoint: NWEndpoint) {
        control = AirPlaySocket(endpoint)
        sockets = [control]
    }

    func close() {
        events?.cancel()
        for socket in sockets { socket.connection.cancel() }
    }

    private func verifyStep(_ tlv: Data) async throws -> [UInt8: Data] {
        try await control.send(Data("""
        POST /pair-verify HTTP/1.1\r\nUser-Agent: AirPlay/320.20\r\nConnection: keep-alive\r\nX-Apple-HKP: 3\r\n\
        Content-Type: application/octet-stream\r\nContent-Length: \(tlv.count)\r\n\r\n
        """.utf8) + tlv)
        let answer = try await control.readHTTP()
        guard answer.line.contains(" 200") else { throw AppleTVError.notPairedAnymore }
        let fields = TLV8.decode(answer.body)
        if fields[TLV8.Tag.error.rawValue] != nil { throw AppleTVError.pairing(fields, setup: false) }
        return fields
    }

    private func rtsp(_ method: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let hosts = control.hosts else { throw AppleTVError.closed }
        let list = try body.map { try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) } ?? Data()
        var head = "\(method) rtsp://\(hosts.local)/\(session) RTSP/1.0\r\nUser-Agent: AirPlay/550.10\r\nCSeq: \(count)\r\nDACP-ID: \(remote.dacp)\r\n"
            + "Active-Remote: \(remote.active)\r\nClient-Instance: \(remote.dacp)\r\n"
        if body != nil { head += "Content-Type: application/x-apple-binary-plist\r\nContent-Length: \(list.count)\r\n" }
        count += 1
        try await control.send(Data((head + "\r\n").utf8) + list)
        let answer = try await control.readHTTP()
        guard answer.line.contains(" 200") else { throw AppleTVError.commandFailed(method, answer.line) }
        return (try? PropertyListSerialization.propertyList(from: answer.body, format: nil)) as? [String: Any] ?? [:]
    }

    private func channel(_ port: Any?, _ blocks: HAPBlocks) async throws -> AirPlaySocket {
        guard let number = (port as? NSNumber)?.uint16Value, number > 0, let port = NWEndpoint.Port(rawValue: number), let host = control.hosts?.remote
        else { throw AppleTVError.unreadable("no port for a channel") }
        let socket = AirPlaySocket(.hostPort(host: host, port: port))
        sockets.append(socket)
        try await socket.open()
        await socket.encrypt(blocks)
        return socket
    }

    func open(_ credentials: HAPCredentials, identity: AppleTVIdentity) async throws {
        try await control.open()
        var verify = HAPPairVerify(credentials: credentials)
        let m2 = try await verifyStep(TLV8.encode([(.seqNo, Data([1])), (.publicKey, verify.publicKey)]))
        guard let key = m2[TLV8.Tag.publicKey.rawValue], let encrypted = m2[TLV8.Tag.encryptedData.rawValue] else {
            throw AppleTVError.unreadable("pair verify M2 without a key")
        }
        let m3: Data
        do { m3 = try verify.respond(tvPublic: key, encrypted: encrypted) } catch { throw AppleTVError.notPairedAnymore }
        _ = try await verifyStep(TLV8.encode([(.seqNo, Data([3])), (.encryptedData, m3)]))
        guard let shared = verify.shared else { throw AppleTVError.notPairedAnymore }
        await control.encrypt(HAPBlocks(shared: shared, salt: "Control-Salt", out: "Control-Write-Encryption-Key", in: "Control-Read-Encryption-Key"))

        let first = try await rtsp("SETUP", [
            "isRemoteControlOnly": true, "osName": "iPhone OS", "sourceVersion": "550.10", "timingProtocol": "None", "model": "iPhone10,6",
            "deviceID": identity.publicID, "osVersion": "14.7.1", "osBuildVersion": "18G82", "macAddress": identity.publicID,
            "sessionUUID": UUID().uuidString, "name": identity.name,
        ])
        // The TV opens this direction, so its keys are the other way around.
        let events = try await channel(first["eventPort"], HAPBlocks(shared: shared, salt: "Events-Salt", out: "Events-Read-Encryption-Key",
                                                                     in: "Events-Write-Encryption-Key"))
        self.events = Task {
            while !Task.isCancelled, let event = try? await events.readHTTP() {
                let proto = event.line.split(separator: " ").last.map(String.init) ?? "RTSP/1.0"
                let sequence = event.headers["cseq"].map { "CSeq: \($0)\r\n" } ?? ""
                try? await events.send(Data("\(proto) 200 OK\r\nContent-Length: 0\r\nAudio-Latency: 0\r\n\(sequence)\r\n".utf8))
            }
        }
        _ = try await rtsp("RECORD")
        let seed = Int64.random(in: 1 ... .max)
        let second = try await rtsp("SETUP", ["streams": [[
            "controlType": 2, "channelID": UUID().uuidString, "seed": seed, "clientUUID": UUID().uuidString, "type": 130,
            "wantsDedicatedSocket": true, "clientTypeUUID": "1910A70F-DBC0-4242-AF95-115DB30604E1",
        ] as [String: Any]]])
        let port = (second["streams"] as? [[String: Any]])?.first?["dataPort"]
        data = try await channel(port, HAPBlocks(shared: shared, salt: "DataStream-Salt\(seed)", out: "DataStream-Output-Encryption-Key",
                                                 in: "DataStream-Input-Encryption-Key"))
    }

    func send(_ message: Data) async throws {
        guard let data else { throw AppleTVError.closed }
        try await data.send(TVSpeakerMessage.frame(message, sequence: sequence))
    }

    /// The messages of the TV's next frame. Each frame that isn't an answer itself wants one.
    func read() async throws -> [ProtoFields] {
        guard let data else { throw AppleTVError.closed }
        let frame = try await data.readFrame()
        if frame.type == "sync" { try await data.send(TVSpeakerMessage.header(size: 32, type: "rply", command: "", sequence: frame.sequence)) }
        return TVSpeakerMessage.messages(in: frame.list)
    }
}

// MARK: - Speakers

/// A speaker on the network that an Apple TV can play on.
struct TVSpeaker: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String

    /// The speakers among what announces AirPlay. Macs and other Apple TVs take AirPlay too, and aren't offered.
    static func speakers(in results: [(name: String, txt: [String: String])]) -> [TVSpeaker] {
        var seen = Set<String>()
        return results.compactMap { name, txt in
            let model = txt["model"] ?? ""
            guard !["AppleTV", "Mac", "iMac", "iPhone", "iPad", "VirtualMac"].contains(where: model.hasPrefix),
                  let id = txt["psi"] ?? txt["deviceid"], !id.isEmpty, seen.insert(id.uppercased()).inserted else { return nil }
            return TVSpeaker(id: id, name: name)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The speakers that answer within `seconds`.
    static func scan(seconds: Double = 2) async -> [TVSpeaker] {
        let found = OSAllocatedUnfairLock<[(name: String, txt: [String: String])]>(initialState: [])
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_airplay._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { results, _ in
            let list = results.compactMap { result -> (name: String, txt: [String: String])? in
                guard case let .service(name, _, _, _) = result.endpoint, case let .bonjour(txt) = result.metadata else { return nil }
                return (name, txt.dictionary)
            }
            found.withLock { $0 = list }
        }
        browser.start(queue: .global(qos: .userInitiated))
        try? await Task.sleep(for: .seconds(seconds))
        browser.cancel()
        return speakers(in: found.withLock { $0 })
    }

    /// The self-test keeps its made-up picks apart from the real ones.
    static let testStore = "com.lowtechguys.Muskey.tv-selftest"
    private static let store = TestFlags.has("--tv-selftest") ? UserDefaults(suiteName: testStore) ?? .standard : .standard

    /// The speaker that music plays on, for each paired TV by its identifier. A TV without one keeps the speaker that it
    /// plays on.
    private static let key = "appleTVSpeakers"

    static func chosen(for tv: String) -> TVSpeaker? {
        let all = store.dictionary(forKey: key) as? [String: [String: String]]
        guard let kept = all?[tv.uppercased()], let id = kept["id"], let name = kept["name"] else { return nil }
        return TVSpeaker(id: id, name: name)
    }

    static func choose(_ speaker: TVSpeaker?, for tv: String) {
        var all = store.dictionary(forKey: key) as? [String: [String: String]] ?? [:]
        all[tv.uppercased()] = speaker.map { ["id": $0.id, "name": $0.name] }
        store.set(all, forKey: key)
    }

    /// The speakers that a TV played on before the one for music, which it goes back to.
    private static let beforeKey = "appleTVSpeakersBefore"

    static func before(on tv: String) -> [String]? { (store.dictionary(forKey: beforeKey) as? [String: [String]])?[tv.uppercased()] }

    static func keep(before speakers: [String]?, on tv: String) {
        var all = store.dictionary(forKey: beforeKey) as? [String: [String]] ?? [:]
        all[tv.uppercased()] = speakers
        store.set(all, forKey: beforeKey)
    }

    static func same(_ a: [String], _ b: [String]) -> Bool { Set(a.map { $0.uppercased() }) == Set(b.map { $0.uppercased() }) }

    /// Has the TV play on `speakers` and nothing else, unless it does already. With `only`, a TV that plays on something else
    /// than these by now is left as it is. `force` sends the change in any case, for the check. Returns the speakers that the
    /// TV played on before.
    @discardableResult
    static func select(_ speakers: [String], only: [String]? = nil, force: Bool = false, on name: String, credentials: HAPCredentials,
                       identity: AppleTVIdentity) async throws -> [String] {
        // The TV has the same name for both of its services.
        let session = AirPlaySession(.service(name: name, type: "_airplay._tcp", domain: "local.", interface: nil))
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let timer = Task {
            try await Task.sleep(for: .seconds(12))
            timedOut.withLock { $0 = true }
            await session.close()
        }
        defer {
            timer.cancel()
            Task { await session.close() }
        }
        do {
            try await session.open(credentials, identity: identity)
            try await session.send(TVSpeakerMessage.deviceInfo(id: UUID().uuidString, name: identity.name,
                                                               clientID: String(decoding: credentials.clientID, as: UTF8.self)))
            var found: [String]?
            while found == nil {
                for message in try await session.read() { found = TVSpeakerMessage.playing(in: message) ?? found }
            }
            let before = found ?? []
            if let only, !same(before, only) { return before }
            if same(before, speakers), !force { return before }
            try await session.send(TVSpeakerMessage.connected(id: UUID().uuidString))
            let change = UUID().uuidString
            try await session.send(TVSpeakerMessage.speakers(speakers, id: change))
            var playing = before, answered = false
            while !answered || !same(playing, speakers) {
                for message in try await session.read() {
                    playing = TVSpeakerMessage.playing(in: message) ?? playing
                    guard message.text(2) == change else { continue }
                    answered = true
                    if let code = message.numbers[4], code != 0 {
                        throw AppleTVError.unreadable("the change of speaker was answered with \(code)")
                    }
                }
            }
            return before
        } catch {
            if timedOut.withLock({ $0 }) { throw AppleTVError.timeout }
            throw error
        }
    }
}
