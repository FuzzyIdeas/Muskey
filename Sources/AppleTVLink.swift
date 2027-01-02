import Foundation
import Network
import os
import SystemConfiguration

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "AppleTV")

// Opens an app on an Apple TV, as pyatv's `atvremote launch_app=<bundle id>` does: Muskey pairs with the TV once with
// the PIN that the TV shows, keeps the keys in the login Keychain, and for each command connects to the TV's Companion
// service, proves the pairing (pair verify) and sends the command encrypted. The encodings and the cryptography are in
// AppleTVCodec.swift.

// MARK: - Errors

enum AppleTVError: LocalizedError, Equatable {
    case wrongPIN
    case tooManyTries
    case backOff(Int)
    case tooManyPeers
    case busy
    case refused(Int)
    case timeout
    case closed
    case unreachable(String)
    case unreadable(String)
    case notPairedAnymore
    case notPaired
    case notFound(String)
    case commandFailed(String, String)
    case notBundleID
    case speakerRefused(String)

    /// For Settings and the web remote's answer: what happened, in the words of the copy draft.
    var errorDescription: String? {
        switch self {
        case .wrongPIN: "Wrong PIN"
        case .tooManyTries: "Too many wrong PINs, wait a while and try again"
        case let .backOff(seconds): "Wait \(seconds) seconds before pairing again"
        case .tooManyPeers: "The Apple TV has too many paired devices"
        case .busy: "The Apple TV is pairing with another device"
        case let .refused(code): "The Apple TV refused the pairing (error \(code))"
        case .timeout: "No answer from the Apple TV"
        case .closed: "The Apple TV closed the connection"
        case .unreachable: "Can't connect to the Apple TV"
        case .unreadable: "The Apple TV sent an answer that Muskey can't read"
        case .notPairedAnymore: "Muskey isn't paired with this Apple TV anymore, pair it again in Settings"
        case .notPaired: "No Apple TV is paired with Muskey"
        case let .notFound(name): "\(name) isn't on the network"
        case let .commandFailed(command, message):
            command == "_launchApp" ? "The Apple TV couldn't open the app: \(message)" : "The Apple TV answered \(command) with: \(message)"
        case .notBundleID: "That isn't the bundle ID of an app"
        case let .speakerRefused(name): "The Apple TV didn't switch to \(name)"
        }
    }

    /// The details for the log, which the message on screen leaves out.
    var detail: String {
        switch self {
        case let .unreachable(reason), let .unreadable(reason): "\(errorDescription ?? ""): \(reason)"
        default: errorDescription ?? ""
        }
    }

    /// From the error code of a pairing message (HomeKit's kTLVError values).
    static func pairing(_ tlv: [UInt8: Data], setup: Bool) -> AppleTVError {
        let code = Int(tlv[TLV8.Tag.error.rawValue]?.first ?? 0)
        switch code {
        case 2: return setup ? .wrongPIN : .notPairedAnymore
        case 3:
            let seconds = tlv[TLV8.Tag.backOff.rawValue].map { $0.enumerated().reduce(0) { $0 | Int($1.element) << ($1.offset * 8) } }
            return .backOff(seconds ?? 30)
        case 4: return .tooManyPeers
        case 5: return .tooManyTries
        case 6, 7: return .busy
        default: return .refused(code)
        }
    }
}

// MARK: - Connection

/// The frame types of the Companion protocol that Muskey sends or reads.
enum CompanionFrame: UInt8 {
    case pairSetupStart = 3, pairSetupNext = 4, pairVerifyStart = 5, pairVerifyNext = 6
    case plainOPACK = 7, encryptedOPACK = 8, packedOPACK = 9
}

/// What Muskey tells the TV about itself in `_systemInfo`, which pyatv sends first on every connection.
struct AppleTVIdentity: Sendable {
    /// The name that the TV lists the pairing under.
    let name: String
    let model: String
    /// A random identifier of six bytes in hex, and one in the form of a MAC address, kept for this Mac.
    let remoteID: String
    let publicID: String

    static func random() -> (remoteID: String, publicID: String) {
        let bytes = (0 ..< 12).map { _ in UInt8.random(in: 0 ... 255) }
        return (Data(bytes.prefix(6)).hexString, bytes.suffix(6).map { String(format: "%02X", $0) }.joined(separator: ":"))
    }

    static var macName: String { (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac" }

    /// Kept in the app's defaults, so the TV sees the same device each time.
    static var current: AppleTVIdentity {
        let defaults = UserDefaults.standard
        var remote = defaults.string(forKey: "appleTVRemoteID") ?? ""
        var publicID = defaults.string(forKey: "appleTVPublicID") ?? ""
        if remote.count != 12 || publicID.count != 17 {
            (remote, publicID) = random()
            defaults.set(remote, forKey: "appleTVRemoteID")
            defaults.set(publicID, forKey: "appleTVPublicID")
        }
        return AppleTVIdentity(name: "Muskey on \(macName)", model: MacKind.model.isEmpty ? "Mac" : MacKind.model, remoteID: remote, publicID: publicID)
    }

    /// For the probe, which leaves the app's defaults alone.
    static var ephemeral: AppleTVIdentity {
        let (remote, publicID) = random()
        return AppleTVIdentity(name: "Muskey on \(macName)", model: MacKind.model.isEmpty ? "Mac" : MacKind.model, remoteID: remote, publicID: publicID)
    }
}

/// One TCP connection to a TV's Companion service. Requests go one at a time: each waits for its answer, and events
/// that the TV sends in between are skipped. A step that takes too long closes the connection.
actor CompanionConnection {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.lowtechguys.Muskey.AppleTV")
    let label: String
    private var buffer = Data()
    private var cipher: CompanionCipher?
    private var xid = Int.random(in: 0 ... 0xFFFF)
    private var timedOut = false
    private var setupSalt: Data?
    private var setupPublic: Data?
    /// The probe prints the frames that a request skips. Data shows as its length only.
    private var trace: ((String) -> Void)?

    func setTrace(_ trace: @escaping (String) -> Void) { self.trace = trace }

    init(endpoint: NWEndpoint, label: String) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 6
        connection = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: tcp))
        self.label = label
    }

    func open(timeout: Double = 8) async throws {
        let connection = connection
        let queue = queue
        try await timed(timeout) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let resumed = OSAllocatedUnfairLock(initialState: false)
                let finish = { (error: Error?) in
                    guard resumed.withLock({ done in
                        defer { done = true }
                        return !done
                    }) else { return }
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: finish(nil)
                    case let .failed(error), let .waiting(error): finish(AppleTVError.unreachable("\(error)"))
                    case .cancelled: finish(AppleTVError.unreachable("cancelled"))
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    func close() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    /// Runs a step, and closes the connection when it takes longer than `seconds`, which ends the reads that wait.
    private func timed<T>(_ seconds: Double, _ body: () async throws -> T) async throws -> T {
        timedOut = false
        let connection = connection
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            self.markTimedOut()
            connection.cancel()
        }
        defer { timer.cancel() }
        do {
            return try await body()
        } catch {
            if timedOut { throw AppleTVError.timeout }
            throw error
        }
    }

    private func markTimedOut() { timedOut = true }

    private func nextXID() -> Int {
        defer { xid += 1 }
        return xid
    }

    // MARK: Frames

    private func send(_ type: CompanionFrame, _ payload: Data) async throws {
        let encrypted = cipher != nil && !payload.isEmpty
        let length = payload.count + (encrypted ? 16 : 0)
        let header = Data([type.rawValue, UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)])
        var body = payload
        if encrypted, var cipher {
            body = try cipher.encrypt(payload, header: header)
            self.cipher = cipher
        }
        let connection = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: header + body, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: AppleTVError.unreachable("\(error)")) } else { continuation.resume() }
            })
        }
    }

    private func receiveChunk() async throws -> Data {
        let connection = connection
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, complete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: AppleTVError.unreachable("\(error)"))
                } else if complete {
                    continuation.resume(throwing: AppleTVError.closed)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    /// The next frame from the TV, decrypted once pair verify is done.
    private func readFrame() async throws -> (type: UInt8, payload: Data) {
        while true {
            if buffer.count >= 4 {
                let bytes = [UInt8](buffer.prefix(4))
                let length = Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
                if buffer.count >= 4 + length {
                    let header = Data(bytes)
                    var payload = Data(buffer.dropFirst(4).prefix(length))
                    buffer = Data(buffer.dropFirst(4 + length))
                    if !payload.isEmpty, var cipher {
                        do {
                            payload = try cipher.decrypt(payload, header: header)
                        } catch {
                            throw AppleTVError.unreadable("a frame didn't decrypt")
                        }
                        self.cipher = cipher
                    }
                    return (bytes[0], payload)
                }
            }
            buffer.append(try await receiveChunk())
        }
    }

    // MARK: Pairing messages

    /// Sends a pairing message, and returns the TLV8 of the TV's answer, which comes in a `*Next` frame.
    private func exchangePairing(_ type: CompanionFrame, _ tlv: Data, extra: [OPACK.Entry] = [], setup: Bool, timeout: Double = 8) async throws
        -> [UInt8: Data]
    {
        let message = OPACK.dict([.init("_pd", .data(tlv))] + extra + [.init("_x", .int(nextXID()))])
        let expected: CompanionFrame = setup ? .pairSetupNext : .pairVerifyNext
        return try await timed(timeout) {
            try await send(type, message.encoded())
            while true {
                let frame = try await readFrame()
                guard frame.type == expected.rawValue else {
                    log.debug("\(self.label, privacy: .public): skipped a frame of type \(frame.type) during pairing")
                    continue
                }
                let answer: OPACK
                do { answer = try OPACK.decode(frame.payload) } catch { throw AppleTVError.unreadable("\(error)") }
                let tlv = answer["_pd"]?.data.map(TLV8.decode) ?? [:]
                if tlv[TLV8.Tag.error.rawValue] != nil { throw AppleTVError.pairing(tlv, setup: setup) }
                return tlv
            }
        }
    }

    /// Pair verify with the credentials of an earlier pairing, after which every frame is encrypted.
    func verify(_ credentials: HAPCredentials) async throws {
        var verify = HAPPairVerify(credentials: credentials)
        let m2 = try await exchangePairing(.pairVerifyStart, TLV8.encode([(.seqNo, Data([1])), (.publicKey, verify.publicKey)]),
                                           extra: [.init("_auTy", .int(4))], setup: false)
        guard let tvPublic = m2[TLV8.Tag.publicKey.rawValue], let encrypted = m2[TLV8.Tag.encryptedData.rawValue] else {
            throw AppleTVError.unreadable("pair verify M2 without a key")
        }
        let m3: Data
        do {
            m3 = try verify.respond(tvPublic: tvPublic, encrypted: encrypted)
        } catch {
            log.error("\(self.label, privacy: .public): pair verify failed on the TV's message (\(String(describing: error), privacy: .public))")
            throw AppleTVError.notPairedAnymore
        }
        _ = try await exchangePairing(.pairVerifyNext, TLV8.encode([(.seqNo, Data([3])), (.encryptedData, m3)]), setup: false)
        guard let keys = verify.sessionKeys() else { throw AppleTVError.notPairedAnymore }
        cipher = CompanionCipher(outKey: keys.output, inKey: keys.input)
    }

    /// M1 of pair setup, after which the TV shows a PIN.
    func startPairSetup() async throws {
        let m2 = try await exchangePairing(.pairSetupStart, TLV8.encode([(.method, Data([0])), (.seqNo, Data([1]))]),
                                           extra: [.init("_pwTy", .int(1))], setup: true, timeout: 10)
        guard let salt = m2[TLV8.Tag.salt.rawValue], let publicKey = m2[TLV8.Tag.publicKey.rawValue] else {
            throw AppleTVError.unreadable("pair setup M2 without a salt or key")
        }
        setupSalt = salt
        setupPublic = publicKey
    }

    /// The rest of pair setup with the PIN that the TV shows. Returns the credentials to keep.
    func finishPairSetup(pin: String, name: String) async throws -> HAPCredentials {
        guard let salt = setupSalt, let tvPublic = setupPublic else { throw AppleTVError.unreadable("pair setup wasn't started") }
        var setup = HAPPairSetup()
        let m3: (publicKey: Data, proof: Data)
        do { m3 = try setup.proof(pin: pin, salt: salt, tvPublic: tvPublic) } catch { throw AppleTVError.unreadable("the TV's SRP key") }
        let m4 = try await exchangePairing(.pairSetupNext, TLV8.encode([(.seqNo, Data([3])), (.publicKey, m3.publicKey), (.proof, m3.proof)]),
                                           extra: [.init("_pwTy", .int(1))], setup: true)
        if let proof = m4[TLV8.Tag.proof.rawValue], (try? setup.check(tvProof: proof)) == nil {
            // pyatv doesn't check it either. The keys that M5 and M6 use come from the same session key, so a real
            // mismatch fails there.
            log.error("\(self.label, privacy: .public): the TV's SRP proof doesn't match ours")
        }
        let m5 = try setup.exchange(name: name)
        let m6 = try await exchangePairing(.pairSetupNext, TLV8.encode([(.seqNo, Data([5])), (.encryptedData, m5)]),
                                           extra: [.init("_pwTy", .int(1))], setup: true)
        guard let encrypted = m6[TLV8.Tag.encryptedData.rawValue] else { throw AppleTVError.unreadable("pair setup M6 without data") }
        let result: (credentials: HAPCredentials, signatureValid: Bool)
        do { result = try setup.credentials(from: encrypted) } catch { throw AppleTVError.unreadable("pair setup M6: \(error)") }
        if !result.signatureValid { log.error("\(self.label, privacy: .public): the TV's signature in pair setup M6 doesn't check, kept anyway as pyatv does") }
        return result.credentials
    }

    // MARK: Requests

    /// Sends a request and waits for the answer with the same `_x`. An answer with `_em` is a failure.
    func request(_ identifier: String, _ content: [OPACK.Entry] = [], timeout: Double = 8) async throws -> OPACK {
        let id = nextXID()
        let message = OPACK.dict([.init("_i", .string(identifier)), .init("_t", .int(2)), .init("_c", .dict(content)), .init("_x", .int(id))])
        return try await timed(timeout) {
            try await send(.encryptedOPACK, message.encoded())
            while true {
                let frame = try await readFrame()
                guard [CompanionFrame.plainOPACK, .encryptedOPACK, .packedOPACK].map(\.rawValue).contains(frame.type) else {
                    trace?("skipped a frame of type \(frame.type) with \(frame.payload.count) bytes")
                    continue
                }
                let answer: OPACK
                do { answer = try OPACK.decode(frame.payload) } catch { throw AppleTVError.unreadable("\(error)") }
                guard answer["_t"]?.int == 3, answer["_x"]?.int == id else {
                    trace?("skipped \(answer)")
                    log.debug("\(self.label, privacy: .public): skipped \(answer["_i"]?.string ?? "a message", privacy: .public) while waiting for \(identifier, privacy: .public)")
                    continue
                }
                if let message = answer["_em"]?.string { throw AppleTVError.commandFailed(identifier, message) }
                return answer
            }
        }
    }

    /// What pyatv sends first on each connection, with Muskey's name and this Mac's model.
    func sendSystemInfo(clientID: Data, identity: AppleTVIdentity) async throws {
        _ = try await request("_systemInfo", [
            .init("_bf", .int(0)), .init("_cf", .int(512)), .init("_clFl", .int(128)), .init("_i", .string(identity.remoteID)),
            .init("_idsID", .data(clientID)), .init("_pubID", .string(identity.publicID)), .init("_sf", .int(256)),
            .init("_sv", .string("170.18")), .init("model", .string(identity.model)), .init("name", .string(identity.name)),
        ])
    }

    /// The session of the TV's remote service, which pyatv starts before any command. Returns the session's ID.
    func startSession() async throws -> Int {
        let local = Int.random(in: 0 ... 0xFFFF_FFFF)
        let answer = try await request("_sessionStart", [.init("_srvT", .string("com.apple.tvremoteservices")), .init("_sid", .int(local))])
        guard let remote = answer["_c"]?["_sid"]?.int else { throw AppleTVError.unreadable("_sessionStart without _sid") }
        return remote << 32 | local
    }

    func stopSession(_ id: Int) async throws {
        _ = try await request("_sessionStop", [.init("_srvT", .string("com.apple.tvremoteservices")), .init("_sid", .int(id))])
    }

    func launch(_ bundleID: String) async throws {
        _ = try await request("_launchApp", [.init("_bundleID", .string(bundleID))])
    }

    /// The apps that the TV can open: bundle ID and name, sorted by name.
    func apps() async throws -> [(bundleID: String, name: String)] {
        let answer = try await request("FetchLaunchableApplicationsEvent")
        guard let entries = answer["_c"]?.entries else { throw AppleTVError.unreadable("app list without _c") }
        return entries.compactMap { entry in entry.key.string.map { ($0, entry.value.string ?? $0) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Discovery

/// An Apple TV that announces the Companion service on the network.
struct AppleTVDevice: Identifiable, Equatable, @unchecked Sendable {
    /// The TV's `rpMRtID`, the same UUID that pairing gives as the TV's identifier, or the service's name without it.
    let id: String
    let name: String
    /// Like `AppleTV14,1`.
    let model: String
    let endpoint: NWEndpoint

    static func == (a: AppleTVDevice, b: AppleTVDevice) -> Bool { a.id == b.id && a.name == b.name && a.model == b.model && a.endpoint == b.endpoint }

    init?(_ result: NWBrowser.Result) {
        guard case let .service(name, _, _, _) = result.endpoint, case let .bonjour(txt) = result.metadata else { return nil }
        let model = txt["rpMd"] ?? ""
        guard model.hasPrefix("AppleTV") else { return nil }
        self.init(id: txt["rpMRtID"] ?? name, name: name, model: model, endpoint: result.endpoint)
    }

    init(id: String, name: String, model: String, endpoint: NWEndpoint) {
        self.id = id
        self.name = name
        self.model = model
        self.endpoint = endpoint
    }

    func matches(_ id: String) -> Bool { self.id.caseInsensitiveCompare(id) == .orderedSame }
}

/// Browses for `_companion-link._tcp` and keeps the Apple TVs, once each, also when a TV answers on two interfaces.
final class AppleTVBrowser: @unchecked Sendable {
    private let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_companion-link._tcp", domain: nil), using: .tcp)
    private let queue = DispatchQueue(label: "com.lowtechguys.Muskey.AppleTV.browse")

    init(onChange: @escaping @Sendable ([AppleTVDevice]) -> Void) {
        browser.browseResultsChangedHandler = { results, _ in
            var seen = Set<String>()
            let devices = results.compactMap(AppleTVDevice.init).sorted { $0.name < $1.name }.filter { seen.insert($0.id.uppercased()).inserted }
            onChange(devices)
        }
        browser.stateUpdateHandler = { state in
            switch state {
            case let .failed(error): log.error("browsing for Apple TVs failed: \(String(describing: error), privacy: .public)")
            case let .waiting(error): log.notice("browsing for Apple TVs waits: \(String(describing: error), privacy: .public)")
            default: break
            }
        }
    }

    func start() { browser.start(queue: queue) }
    func stop() { browser.cancel() }
}

// MARK: - Keychain

/// The credentials of each paired TV, as a generic password in the login Keychain: the account is the TV's identifier,
/// and the TV's name is kept beside it, so the list of paired TVs is read without reading a secret.
enum AppleTVKeychain {
    /// The self-test keeps its made-up pairings apart from the real ones.
    private static let service = TestFlags.has("--tv-selftest") ? "com.lowtechguys.Muskey.apple-tv-selftest" : "com.lowtechguys.Muskey.apple-tv"

    struct Item: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
    }

    static func save(_ credentials: HAPCredentials, name: String) -> Bool {
        let query = base(credentials.tvIdentifier)
        let attributes: [String: Any] = [kSecValueData as String: Data(credentials.string.utf8), kSecAttrGeneric as String: Data(name.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(attributes) { $1 }
            item[kSecAttrLabel as String] = "Muskey Apple TV pairing"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status != errSecSuccess { log.error("keychain: saving the pairing of \(name, privacy: .public) failed with \(status)") }
        return status == errSecSuccess
    }

    /// Keeps the new name of a TV that was renamed after it was paired.
    static func rename(_ id: String, to name: String) {
        let status = SecItemUpdate(base(id) as CFDictionary, [kSecAttrGeneric as String: Data(name.utf8)] as CFDictionary)
        if status != errSecSuccess { log.error("keychain: keeping the new name of a TV failed with \(status)") }
    }

    static func credentials(_ id: String) -> HAPCredentials? {
        var query = base(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status != errSecSuccess, status != errSecItemNotFound { log.error("keychain: reading a pairing failed with \(status)") }
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }.flatMap(HAPCredentials.init(string:))
    }

    static func list() -> [Item] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status != errSecSuccess, status != errSecItemNotFound { log.error("keychain: listing the pairings failed with \(status)") }
        return ((result as? [[String: Any]]) ?? []).compactMap { attributes in
            guard let id = attributes[kSecAttrAccount as String] as? String else { return nil }
            let name = (attributes[kSecAttrGeneric as String] as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "Apple TV"
            return Item(id: id, name: name)
        }
        .sorted { $0.name < $1.name }
    }

    static func delete(_ id: String) {
        let status = SecItemDelete(base(id) as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound { log.error("keychain: removing a pairing failed with \(status)") }
    }

    private static func base(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
    }
}

// MARK: - Apple TVs

/// The Apple TVs that Settings lists and pairs, and that the web remote opens an app on.
@MainActor final class AppleTVs: ObservableObject {
    static let shared = AppleTVs()
    /// Muskey's app for tvOS, the same bundle as the iPhone app's (universal purchase).
    nonisolated static let muskeyBundle = "com.lowtechguys.Muskey"

    @Published private(set) var found: [AppleTVDevice] = []
    @Published private(set) var paired: [AppleTVKeychain.Item] = []
    /// The first results of a browse haven't come in yet.
    @Published private(set) var searching = false
    @Published private(set) var pairing: Pairing?

    struct Pairing: Equatable {
        enum Phase: Equatable {
            case connecting, waitingForPIN, finishing
            case failed(String)
        }

        let id: String
        /// The TV's name when pairing started, kept for the Keychain item, since the browse that found the TV can end
        /// before the PIN comes, as it does for a pairing from the web remote.
        let name: String
        var phase: Phase
    }

    private var browser: AppleTVBrowser?
    private var browseRun = 0
    private var holds = 0
    private var searchEnd: Task<Void, Never>?
    private var pairingConnection: CompanionConnection?
    private var pairingTask: Task<Void, Never>?
    /// The TV of the last pairing that finished, which tells a finished pairing from a cancelled one once `pairing` is
    /// nil, since the Keychain item can carry another identifier than the one that the TV announces.
    private var finishedPairing: String?

    /// Has a TV play on these speakers, as `TVSpeaker.select` does.
    typealias Select = (_ speakers: [String], _ only: [String]?, _ name: String, _ credentials: HAPCredentials) async throws -> [String]
    private let select: Select
    private let volumeLink: (_ name: String, _ credentials: HAPCredentials) -> TVVolumeLink
    private let browses: Bool

    /// The self-test passes a made-up TV and doesn't browse, so nothing reaches the network.
    init(select: @escaping Select = { try await TVSpeaker.select($0, only: $1, on: $2, credentials: $3, identity: .current) },
         volumeLink: @escaping (String, HAPCredentials) -> TVVolumeLink = { TVVolumeLink(name: $0, credentials: $1) }, browses: Bool = true) {
        self.select = select
        self.volumeLink = volumeLink
        self.browses = browses
    }

    // MARK: Browsing

    private static let searchedKey = "appleTVSearched"

    /// A search makes macOS ask for Local Network access the first time, so Settings waits for a click then. It searches
    /// at once when macOS has asked already: for the web remote, which announces this Mac, for a paired TV, or for an
    /// earlier search.
    var searchesAtOnce: Bool {
        WebRemote.enabled || UserDefaults.standard.bool(forKey: Self.searchedKey) || !AppleTVKeychain.list().isEmpty
    }

    /// Browses while anything holds it: Settings while its pane shows, and the web remote's lookups.
    func startBrowsing() {
        holds += 1
        guard browses else { return }
        UserDefaults.standard.set(true, forKey: Self.searchedKey)
        guard browser == nil else { return }
        paired = AppleTVKeychain.list()
        searching = true
        browseRun += 1
        let run = browseRun
        let browser = AppleTVBrowser { [weak self] devices in
            Task { @MainActor in
                // Results that arrive after the browse stopped are dropped.
                guard let self, self.browseRun == run, self.browser != nil else { return }
                self.take(devices)
                if !devices.isEmpty { self.searching = false }
            }
        }
        self.browser = browser
        browser.start()
        searchEnd = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self.searching = false }
        }
    }

    /// The TVs on the network now. A paired TV that was renamed is kept under its new name, which Muskey on the TV and the
    /// connection for its volume go by.
    func take(_ devices: [AppleTVDevice]) {
        found = devices
        var renamed = false
        for item in AppleTVKeychain.list() {
            guard let name = devices.first(where: { $0.matches(item.id) })?.name, name != item.name else { continue }
            AppleTVKeychain.rename(item.id, to: name)
            volumeLinks[item.id] = nil
            renamed = true
            log.notice("\(item.name, privacy: .public) is named \(name, privacy: .public) now")
        }
        if renamed { paired = AppleTVKeychain.list() }
    }

    func stopBrowsing() {
        holds = max(holds - 1, 0)
        guard holds == 0 else { return }
        browser?.stop()
        browser = nil
        searchEnd?.cancel()
        searching = false
        found = []
    }

    /// The TV with this identifier, browsing for up to `timeout` seconds when it isn't in the list yet.
    func device(_ id: String, timeout: Double = 5) async -> AppleTVDevice? {
        await device(timeout: timeout) { $0.matches(id) }
    }

    private func device(timeout: Double = 5, where wanted: (AppleTVDevice) -> Bool) async -> AppleTVDevice? {
        if let device = found.first(where: wanted) { return device }
        startBrowsing()
        defer { stopBrowsing() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            if let device = found.first(where: wanted) { return device }
        }
        return nil
    }

    /// The TVs on the network after browsing for `seconds`, or at once while Settings browses.
    func scan(seconds: Double = 2) async -> [AppleTVDevice] {
        guard browser == nil else { return found }
        startBrowsing()
        defer { stopBrowsing() }
        try? await Task.sleep(for: .seconds(seconds))
        return found
    }

    // MARK: Pairing

    func pair(_ device: AppleTVDevice) {
        cancelPairing()
        finishedPairing = nil
        pairing = Pairing(id: device.id, name: device.name, phase: .connecting)
        let connection = CompanionConnection(endpoint: device.endpoint, label: device.name)
        pairingConnection = connection
        log.notice("pairing with \(device.name, privacy: .public) (\(device.model, privacy: .public))")
        pairingTask = Task { @MainActor in
            do {
                try await connection.open()
                try await connection.startPairSetup()
                guard pairingConnection === connection else { return }
                pairing?.phase = .waitingForPIN
            } catch {
                guard pairingConnection === connection else { return }
                fail(error, connection)
            }
        }
    }

    func submit(pin: String) {
        guard let pairing, pairing.phase == .waitingForPIN, let connection = pairingConnection else { return }
        let name = pairing.name
        self.pairing?.phase = .finishing
        pairingTask = Task { @MainActor in
            do {
                let credentials = try await connection.finishPairSetup(pin: pin, name: AppleTVIdentity.current.name)
                await connection.close()
                guard pairingConnection === connection else { return }
                pairingConnection = nil
                // The TV's identifier from pairing is the `rpMRtID` that it announces.
                if !credentials.tvIdentifier.elementsEqual(pairing.id, by: { $0.lowercased() == $1.lowercased() }) {
                    log.notice("\(name, privacy: .public) paired with an identifier other than the one it announces")
                }
                guard AppleTVKeychain.save(credentials, name: name) else { return fail(AppleTVError.unreadable("keychain"), nil) }
                log.notice("paired with \(name, privacy: .public)")
                paired = AppleTVKeychain.list()
                finishedPairing = pairing.id
                self.pairing = nil
            } catch {
                guard pairingConnection === connection else { return }
                fail(error, connection)
            }
        }
    }

    func cancelPairing() {
        pairingTask?.cancel()
        if let connection = pairingConnection { Task { await connection.close() } }
        pairingConnection = nil
        pairing = nil
    }

    private func fail(_ error: Error, _ connection: CompanionConnection?) {
        let failure = error as? AppleTVError ?? .unreadable("\(error)")
        log.error("pairing failed: \(failure.detail, privacy: .public)")
        if let connection { Task { await connection.close() } }
        pairingConnection = nil
        pairing?.phase = .failed(failure.errorDescription ?? "")
    }

    func unpair(_ id: String) {
        AppleTVKeychain.delete(id)
        TVSpeaker.choose(nil, for: id)
        TVSpeaker.keep(before: nil, on: id)
        heldSpeakers[id] = nil
        speakerErrors[id] = nil
        volumeLinks[id] = nil
        musicOn.remove(id)
        paired = AppleTVKeychain.list()
        if pairing?.id == id { cancelPairing() }
        log.notice("unpaired an Apple TV")
    }

    // MARK: Pairing from the web remote

    /// `POST /api/tv/pair`, for a Mac without a screen: starts pairing with a TV on the network, and returns once the TV
    /// shows its PIN. Returns the reason when it failed, or nil.
    func startPairing(_ id: String) async -> String? {
        guard let device = await device(id) else {
            let name = paired.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.name ?? "The Apple TV"
            return AppleTVError.notFound(name).errorDescription
        }
        pair(device)
        // Connecting usually takes under a second. The TV's address is known from the browse, so a TV that hasn't
        // answered after 15 seconds is taken as gone, and the bound stays under the phone's 35 second timeout.
        let deadline = Date().addingTimeInterval(15)
        while pairing?.id == device.id, pairing?.phase == .connecting, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let pairing, pairing.id == device.id else { return "Pairing cancelled" }
        switch pairing.phase {
        case .waitingForPIN: return nil
        case let .failed(reason): return reason
        case .connecting, .finishing:
            cancelPairing()
            return AppleTVError.timeout.errorDescription
        }
    }

    /// `POST /api/tv/pin`: finishes the pairing that waits for the PIN. Returns the TV's name, or the reason when it
    /// failed.
    func finishPairing(pin: String) async -> (name: String?, error: String?) {
        guard pin.count == 4, pin.allSatisfy(\.isASCII), pin.allSatisfy(\.isNumber) else { return (nil, "The PIN has 4 digits") }
        guard let started = pairing, started.phase == .waitingForPIN else {
            return (nil, "The Apple TV isn't waiting for a PIN, pair again")
        }
        submit(pin: pin)
        // The TV checks the PIN in a few seconds, and the bound stays under the phone's 30 second timeout.
        let deadline = Date().addingTimeInterval(20)
        while pairing?.id == started.id, pairing?.phase == .finishing, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if pairing == nil, finishedPairing == started.id { return (started.name, nil) }
        guard let pairing, pairing.id == started.id else { return (nil, "Pairing cancelled") }
        if case let .failed(reason) = pairing.phase { return (nil, reason) }
        cancelPairing()
        return (nil, AppleTVError.timeout.errorDescription)
    }

    // MARK: Commands

    /// The paired TV with this identifier, or the only one, or the first one on the network.
    private func target(_ id: String?) async throws -> (AppleTVKeychain.Item, AppleTVDevice) {
        let items = AppleTVKeychain.list()
        paired = items
        guard !items.isEmpty else { throw AppleTVError.notPaired }
        if let id {
            guard let item = items.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else { throw AppleTVError.notPaired }
            guard let device = await device(item.id) else { throw AppleTVError.notFound(item.name) }
            return (item, device)
        }
        if items.count == 1 {
            guard let device = await device(items[0].id) else { throw AppleTVError.notFound(items[0].name) }
            return (items[0], device)
        }
        for item in items {
            if let device = found.first(where: { $0.matches(item.id) }) { return (item, device) }
        }
        _ = await scan()
        for item in items {
            if let device = found.first(where: { $0.matches(item.id) }) { return (item, device) }
        }
        throw AppleTVError.notFound(items[0].name)
    }

    /// Opens an app on a paired TV, as `atvremote launch_app` does. Returns the TV's name.
    func open(bundle: String, tv id: String? = nil) async throws -> String {
        guard Self.isBundleID(bundle) else { throw AppleTVError.notBundleID }
        let (item, device) = try await target(id)
        guard let credentials = AppleTVKeychain.credentials(item.id) else { throw AppleTVError.notPaired }
        let identity = AppleTVIdentity.current
        let started = Date()
        let connection = CompanionConnection(endpoint: device.endpoint, label: device.name)
        do {
            try await connection.open()
            try await connection.verify(credentials)
            try await connection.sendSystemInfo(clientID: credentials.clientID, identity: identity)
            let session = try await connection.startSession()
            try await connection.launch(bundle)
            try? await connection.stopSession(session)
            await connection.close()
            log.notice("\(String(format: "opened %@ on %@ in %.2f s", bundle, device.name, Date().timeIntervalSince(started)), privacy: .public)")
            // The music doesn't wait for its speaker.
            if bundle == Self.muskeyBundle { Task { await selectSpeaker(of: item.id, name: device.name, credentials: credentials) } }
            return device.name
        } catch {
            await connection.close()
            let failure = error as? AppleTVError ?? .unreadable("\(error)")
            log.error("opening \(bundle, privacy: .public) on \(device.name, privacy: .public) failed: \(failure.detail, privacy: .public)")
            throw failure
        }
    }

    // MARK: Speaker

    /// Why a TV didn't switch to its speaker the last time, by the TV's identifier, until it does.
    @Published private(set) var speakerErrors: [String: String] = [:]

    /// The speaker that each TV was last switched to for music.
    private var heldSpeakers: [String: String] = [:]
    /// The speakers on the network, for Settings.
    @Published private(set) var speakers: [TVSpeaker] = []

    func findSpeakers() async {
        let found = await TVSpeaker.scan()
        if found != speakers { speakers = found }
    }

    /// The last change of a speaker, which the next one waits for.
    private var speakerChange: Task<Void, Never>?

    /// Has the TV play on the speaker that was chosen for music, if one was, or with `back` on the ones from before it.
    private func selectSpeaker(of tv: String, name: String, credentials: HAPCredentials, back: Bool = false) async {
        let earlier = speakerChange
        let task = Task {
            await earlier?.value
            await changeSpeaker(of: tv, name: name, credentials: credentials, back: back)
        }
        speakerChange = task
        await task.value
    }

    private func changeSpeaker(of tv: String, name: String, credentials: HAPCredentials, back: Bool) async {
        let speaker = TVSpeaker.chosen(for: tv)
        let started = Date()
        do {
            if back {
                // The TV plays on the speaker that it was switched to, also after another one was picked during the song.
                guard let before = TVSpeaker.before(on: tv), let held = heldSpeakers[tv] ?? speaker?.id else { return }
                _ = try await select(before, [held], name, credentials)
                TVSpeaker.keep(before: nil, on: tv)
            } else {
                guard let speaker else { return }
                let before = try await select([speaker.id], nil, name, credentials)
                // A change from one speaker for music to another keeps the one from before both.
                let ours = TVSpeaker.before(on: tv) != nil && heldSpeakers[tv].map { TVSpeaker.same(before, [$0]) } == true
                if !before.isEmpty, !ours, !TVSpeaker.same(before, [speaker.id]) { TVSpeaker.keep(before: before, on: tv) }
                heldSpeakers[tv] = speaker.id
            }
            speakerErrors[tv] = nil
            log.notice("\(String(format: "the speaker of %@ was set %@ in %.2f s", name, back ? "back" : "for music", Date().timeIntervalSince(started)), privacy: .public)")
        } catch {
            let failure = error as? AppleTVError ?? .unreadable("\(error)")
            if !back, let speaker { speakerErrors[tv] = AppleTVError.speakerRefused(speaker.name).errorDescription }
            log.error("the speaker of \(name, privacy: .public) wasn't set: \(failure.detail, privacy: .public)")
        }
    }

    /// Music starts or stopped in Muskey on the TV with this name, which Muskey there tells.
    func music(playing: Bool, on name: String) async {
        let earlier = musicLookup
        let lookup = Task {
            _ = await earlier?.value
            return await pairedTV(named: name)
        }
        musicLookup = lookup
        guard let item = await lookup.value else { return }
        if playing { musicOn.insert(item.id) } else { musicOn.remove(item.id) }
        // A stop can come while the TV still switches, so only the change itself knows whether there is a way back.
        guard !playing || TVSpeaker.chosen(for: item.id) != nil, let credentials = AppleTVKeychain.credentials(item.id) else { return }
        await selectSpeaker(of: item.id, name: name, credentials: credentials, back: !playing)
    }

    /// The search for the TV that last told about its music, which the next one waits for, so a stop never overtakes a start.
    private var musicLookup: Task<AppleTVKeychain.Item?, Never>?

    /// The paired TV with this name. One that was renamed since it was last seen is looked for on the network.
    private func pairedTV(named name: String) async -> AppleTVKeychain.Item? {
        let items = AppleTVKeychain.list()
        func named(_ other: String) -> Bool { other.caseInsensitiveCompare(name) == .orderedSame }
        if let item = items.first(where: { named($0.name) }) { return item }
        guard !items.isEmpty, let device = await device(where: { named($0.name) }) else { return nil }
        return items.first { device.matches($0.id) }
    }

    /// The paired TVs that play music in Muskey, as Muskey there last told.
    @Published private(set) var musicOn: Set<String> = []
    private(set) var volumeLinks: [String: TVVolumeLink] = [:]

    /// The volume of the speaker that a paired TV plays on, from 0 to 1, set to `wanted` first if that is given. Nil when only
    /// the TV's own remote changes it, as with the speakers of a TV set.
    func volume(of id: String, setting wanted: Double? = nil) async throws -> Double? {
        guard let item = AppleTVKeychain.list().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }),
              let credentials = AppleTVKeychain.credentials(item.id) else { throw AppleTVError.notPaired }
        if volumeLinks[item.id] == nil {
            guard let device = await device(item.id) else { throw AppleTVError.notFound(item.name) }
            volumeLinks[item.id] = volumeLinks[item.id] ?? volumeLink(device.name, credentials)
        }
        guard let link = volumeLinks[item.id] else { throw AppleTVError.notPaired }
        do { return try await link.level(setting: wanted) } catch {
            // The TV can have another name or another pairing by the next time.
            if volumeLinks[item.id] === link { volumeLinks[item.id] = nil }
            throw error
        }
    }

    /// The speaker for music on a paired TV, or nil to leave the TV on the one that it plays on. With `now`, a TV that plays
    /// a song switches at once. Returns the reason when that failed, or nil.
    func choose(_ speaker: TVSpeaker?, for id: String, now: Bool) async -> String? {
        guard let item = AppleTVKeychain.list().first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            return AppleTVError.notPaired.errorDescription
        }
        objectWillChange.send()
        TVSpeaker.choose(speaker, for: item.id)
        speakerErrors[item.id] = nil
        guard now, speaker != nil else { return nil }
        guard let credentials = AppleTVKeychain.credentials(item.id) else { return AppleTVError.notPaired.errorDescription }
        guard let device = await device(item.id) else { return AppleTVError.notFound(item.name).errorDescription }
        await selectSpeaker(of: item.id, name: device.name, credentials: credentials)
        return speakerErrors[item.id]
    }

    /// The apps that a paired TV can open, for checks: nothing changes on the TV.
    func apps(tv id: String? = nil) async throws -> [(bundleID: String, name: String)] {
        let (item, device) = try await target(id)
        guard let credentials = AppleTVKeychain.credentials(item.id) else { throw AppleTVError.notPaired }
        let connection = CompanionConnection(endpoint: device.endpoint, label: device.name)
        defer { Task { await connection.close() } }
        try await connection.open()
        try await connection.verify(credentials)
        try await connection.sendSystemInfo(clientID: credentials.clientID, identity: .current)
        // An Apple TV 4K (AppleTV14,1) left the list unanswered after only the system info. pyatv starts this session
        // on every connection before any command.
        let session = try await connection.startSession()
        let apps = try await connection.apps()
        try? await connection.stopSession(session)
        return apps
    }

    nonisolated static func isBundleID(_ text: String) -> Bool {
        text.count <= 255 && text.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil
    }

    // MARK: Web remote

    /// `GET /api/tv`: the paired TVs and the ones on the network.
    struct Listing: Encodable {
        struct TV: Encodable {
            let id: String
            let name: String
            let model: String?
            let paired: Bool
            let found: Bool
            /// The speaker that music plays on, and why the TV didn't switch to it the last time.
            var speaker: TVSpeaker?
            var speakerError: String?
            /// Muskey there plays music.
            var playing: Bool?
        }

        /// The pairing that runs, so a second phone, or Settings opened again, shows the PIN field while the TV shows
        /// its PIN.
        struct PairingState: Encodable {
            let tv: String
            let name: String
            /// `connecting`, `pin`, `finishing` or `failed`.
            let phase: String
            let error: String?
        }

        let tvs: [TV]
        let pairing: PairingState?
        /// The speakers on the network, for a paired TV.
        let speakers: [TVSpeaker]
    }

    func listing() async -> Listing {
        let items = AppleTVKeychain.list()
        async let speakers = items.isEmpty ? [] : TVSpeaker.scan()
        let devices = await scan()
        paired = items
        var tvs = items.map { item in
            let device = devices.first { $0.matches(item.id) }
            return Listing.TV(id: item.id, name: device?.name ?? item.name, model: device?.model, paired: true, found: device != nil,
                              speaker: TVSpeaker.chosen(for: item.id), speakerError: speakerErrors[item.id], playing: musicOn.contains(item.id))
        }
        for device in devices where !items.contains(where: { device.matches($0.id) }) {
            tvs.append(Listing.TV(id: device.id, name: device.name, model: device.model, paired: false, found: true))
        }
        var state: Listing.PairingState?
        if let pairing {
            // The TV that shows its PIN is listed even when this browse missed it.
            if !tvs.contains(where: { $0.id.caseInsensitiveCompare(pairing.id) == .orderedSame }) {
                tvs.append(Listing.TV(id: pairing.id, name: pairing.name, model: nil, paired: false, found: true))
            }
            switch pairing.phase {
            case .connecting: state = .init(tv: pairing.id, name: pairing.name, phase: "connecting", error: nil)
            case .waitingForPIN: state = .init(tv: pairing.id, name: pairing.name, phase: "pin", error: nil)
            case .finishing: state = .init(tv: pairing.id, name: pairing.name, phase: "finishing", error: nil)
            case let .failed(reason): state = .init(tv: pairing.id, name: pairing.name, phase: "failed", error: reason)
            }
        }
        return await Listing(tvs: tvs, pairing: state, speakers: speakers)
    }
}
