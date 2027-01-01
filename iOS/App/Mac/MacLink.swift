import BackgroundTasks
import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "MacLink")

/// The paired Macs and everything the iPhone asks of them, over the HTTP server of the Mac's remote (the server that
/// the web remote uses), with the pairing key in a header.
@MainActor
final class MacLink: MacService {
    static let shared = MacLink()
    nonisolated static let keyHeader = MacReach.keyHeader
    static let syncTaskID = "com.lowtechguys.Muskey.sync"

    enum Failure: LocalizedError, Equatable {
        case noMac
        case unreachable(String)
        case refused
        case noSyncedFolder
        /// No Mac is picked in Settings > Synced folder, on an iPhone that synced before.
        case noSyncMac
        case notAMacSong
        /// The Mac doesn't list the song anymore: its file was moved, renamed or deleted there.
        case gone
        /// The Mac needs yt-dlp to read a link, which Install yt-dlp in its HUD puts there.
        case needsDownloader
        case mac(String)

        var errorDescription: String? {
            switch self {
            case .noMac: "No Mac is paired"
            case let .unreachable(name): "\(name) can't be reached"
            case .refused: "The pairing code changed on the Mac. Scan it again"
            case .noSyncedFolder: "The Mac has no synced folder"
            case .noSyncMac: "No Mac to sync with"
            case .notAMacSong: "That song isn't on a Mac"
            case .gone: "The Mac doesn't list this song anymore"
            #if APPSTORE
                case .needsDownloader: "The Mac couldn't read the link"
            #else
                case .needsDownloader: "The Mac needs yt-dlp to read the link"
            #endif
            case let .mac(text): text
            }
        }
    }

    typealias Route = MacRoute

    private(set) var macs: [MacInfo] = []
    var current: MacInfo? {
        didSet {
            guard oldValue?.id != current?.id else { return }
            defaults.set(current?.id, forKey: "macCurrent")
            // The switch in Settings shows the Noiseblend integration of the Mac that was picked, from its kept listing, also
            // while that Mac doesn't answer.
            if let online = current.flatMap({ listings[$0.id]?.online }) { UserDefaults.standard.set(online, forKey: OnlineLinks.allowedKey) }
            onChange?()
            Task { await refreshSongs() }
        }
    }

    /// The Mac whose Synced folder the iPhone's Muskey folder syncs with, picked in Settings > Synced folder apart from
    /// `current`. A sync with another Mac merges the two folders: songs missing on either side are copied over, and a
    /// song that differs is kept twice. Two Macs that share one folder through another sync app are told apart from that by
    /// the library id in the folder (`answeringMac`), and one stands in while the other doesn't answer. Picking a Mac to
    /// browse never moves the sync, and an iPhone that never synced adopts the first Mac that syncs. Forgetting the Mac keeps its id, so
    /// pairing it again resumes the sync instead of moving it to another Mac.
    private(set) var syncMacID: String?
    var syncMac: MacInfo? { macs.first { $0.id == syncMacID } }
    /// None was picked for the sync, on this device: no sync runs until a Mac is picked, and the Mac that synced last
    /// isn't taken again at the next launch.
    private var syncDeclined = UserDefaults.standard.bool(forKey: "macSyncDeclined")
    /// Each iPhone and iPad answers for itself whether its library syncs. Until it did, no sync runs on its own, so a
    /// pairing never fills a device with the Mac's songs that nobody asked for.
    var syncDecided: Bool { syncMacID != nil || syncDeclined }

    /// Settings > Synced folder > Mac, after its alert, or the question after a pairing: the next sync runs with this
    /// Mac, or no sync runs with nil.
    func setSyncMac(_ mac: MacInfo?) {
        if syncDeclined == (mac != nil) {
            syncDeclined = mac == nil
            defaults.set(syncDeclined, forKey: "macSyncDeclined")
            onChange?()
        }
        guard mac?.id != syncMacID else { return }
        // A new choice takes the place of a Replace that didn't finish, which stops at its next file.
        if syncReplace != nil { syncTask?.cancel() }
        keepReplace(nil)
        syncReplaceFailure = nil
        keepAlike(mac == nil ? nil : syncMacID)
        otherLibraries = [:]
        syncMacID = mac?.id
        defaults.set(syncMacID, forKey: "macSync")
        stoppedSync = nil
        dismissedSync = nil
        syncAnswer = nil
        setHasSyncedFolder(false)
        AppModel.shared?.settings.syncedFolder = nil
        onChange?()
        guard mac != nil else { return }
        let running = syncTask
        Task {
            _ = try? await running?.value
            try? await sync(manual: true)
            onChange?()
        }
    }

    private func keepAlike(_ id: String?) {
        syncAlike = id
        defaults.set(id, forKey: "macSyncAlike")
    }

    /// The Mac that the sync ran with before it had a Mac of its own: the one that synced last, among the paired Macs.
    private static func lastSyncedMac(among macs: [MacInfo]) -> String? {
        let synced = SyncState.load().lastSync.compactMap { key, date in macs.first { key.hasPrefix($0.id + "/") }.map { ($0.id, date) } }
        return synced.max { $0.1 < $1.1 }?.0
    }

    /// A sync can run: with the picked Mac, or on an iPhone that never synced and didn't pick None, with the Mac that
    /// is browsed.
    private var canSync: Bool { syncMac != nil || syncMacID == nil && !syncDeclined && current != nil }

    /// Where the Mac's songs are heard, picked on Now Playing. It is never saved: every launch starts on the iPhone.
    var output: MacOutput = .iPhone {
        didSet {
            guard oldValue != output else { return }
            onChange?()
            AppModel.shared?.macOutputChanged()
        }
    }

    var onChange: (() -> Void)?
    /// The song that plays on the Mac for the iPhone, from the Mac's last answer.
    private(set) var playback: MacPlayback?
    let cache = MacCache()
    /// Names the iPhone's stream to the Mac, so leaving closes only this phone's stream.
    let clientID: String
    /// `--mac-copy-delay=N` holds every copy back for N seconds, for testing the stream before the copy arrives.
    var copyDelay: TimeInterval = 0

    private let defaults = UserDefaults.standard
    let discovery = MacDiscovery()
    /// `--mac-only-names` reaches Macs only by name, which tests the way over Tailscale from the same network.
    private let onlyNames = ProcessInfo.processInfo.arguments.contains("--mac-only-names")
    /// `--mac-no-sync` leaves the Synced folder alone, for a test against a Mac whose folder is large.
    private let noSync = ProcessInfo.processInfo.arguments.contains("--mac-no-sync")
    /// Sends every request to the Macs. A unit test replaces it with a session that answers the requests itself.
    var session: URLSession
    private var routes: [String: Route] = [:]
    private var statuses: [String: MacStatus] = [:]
    private var probing: [String: Task<Route?, Never>] = [:]
    /// When each Mac last answered anything, by id.
    private var answered: [String: Date] = [:]
    /// When the last probe of each Mac ended, by id.
    private var probed: [String: Date] = [:]
    private(set) var speeds: TransferSpeeds
    private var listings: [String: MacWire.Library] = [:] { didSet { listingPlaces = [:] } }
    private var listingPlaces: [String: ListingPlaces] = [:]
    private struct ListingPlaces {
        var paths: [String: Int] = [:], hashes: [String: Int] = [:]
    }
    /// Noiseblend integration as each Mac answered it to the switch in Settings or to its refresh, with a count of those
    /// answers. A listing that was asked for before an answer and arrives after it carries the value from before.
    private var onlineAnswers: [String: Bool] = [:]
    private var onlineAnswerCount = 0
    private var copies: [String: Task<URL, Error>] = [:]
    private var copyProgress: [String: [@Sendable (Double) -> Void]] = [:]
    private var stemCopies: [String: Task<URL?, Never>] = [:]
    /// What each Mac said about its separation speed in its last hello, by the Mac's id.
    private var computes: [String: MacWire.Compute]
    /// The songs that the iPhone sent to a Mac for a separation, as "Mac id|content hash", which the Mac keeps for a week.
    private var sentForStems: [String]
    private var streaming: (mac: MacInfo, song: String?, seen: Bool, ended: Bool)?
    private var poller: Task<Void, Never>?
    private var pendingLive: (key: Int?, speed: Double?) = (nil, nil)
    private var liveTask: Task<Void, Never>?
    private var sentVolumes: [Stem: Float] = [:]
    private var syncTask: Task<Void, Error>?
    private var lastSync: Date?
    private var hasSyncedFolder = false
    /// What each Mac said in its last hello about its kind and the name of its Synced folder (empty for none), by id.
    private var kinds: [String: String]
    private var syncFolderNames: [String: String]
    /// The library that each Mac's Synced folder holds, by the Mac's id. Macs with the same library stand in for each
    /// other in a sync.
    private var syncLibraries: [String: String]
    /// Macs that gave the library's id with other songs in their folder, by the time they did. They aren't asked to stand
    /// in for an hour, after which the other sync app may have brought the songs.
    private var otherLibraries: [String: Date] = [:]
    /// The Mac that the folder synced with before another was picked, until a sync with the new one tells whether both
    /// hold the same library.
    private var syncAlike = UserDefaults.standard.string(forKey: "macSyncAlike")
    /// The Replace picked in Settings > Synced folder, kept in the defaults until a run of it finishes. While it is
    /// there, every sync runs it instead of a two-way sync, so the two folders are never merged.
    private(set) var syncReplace: SyncReplace?
    private(set) var syncReplaceFailure: SyncReplaceFailure?
    var replacing: Bool { syncReplace != nil && syncTask != nil }
    private var ticker: Timer?
    private var refreshing: Task<Void, Never>?

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        if let id = UserDefaults.standard.string(forKey: "macClientID") {
            clientID = id
        } else {
            clientID = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16).description
            UserDefaults.standard.set(clientID, forKey: "macClientID")
        }
        speeds = (UserDefaults.standard.data(forKey: "macSpeeds")).flatMap { try? JSONDecoder().decode(TransferSpeeds.self, from: $0) } ?? TransferSpeeds()
        computes = (UserDefaults.standard.data(forKey: "macComputes")).flatMap { try? JSONDecoder().decode([String: MacWire.Compute].self, from: $0) } ?? [:]
        sentForStems = UserDefaults.standard.stringArray(forKey: "macSentForStems") ?? []
        hasSyncedFolder = UserDefaults.standard.bool(forKey: "macHasSyncedFolder")
        kinds = UserDefaults.standard.dictionary(forKey: "macKinds") as? [String: String] ?? [:]
        syncFolderNames = UserDefaults.standard.dictionary(forKey: "macSyncFolders") as? [String: String] ?? [:]
        syncLibraries = UserDefaults.standard.dictionary(forKey: "macSyncLibraries") as? [String: String] ?? [:]
        syncReplace = UserDefaults.standard.data(forKey: "syncReplace").flatMap { try? JSONDecoder().decode(SyncReplace.self, from: $0) }
        if let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--mac-copy-delay=") }) {
            copyDelay = Double(arg.dropFirst("--mac-copy-delay=".count)) ?? 0
        }
        loadMacs()
        // A Mac that didn't answer when the app last asked starts as not reachable, so its songs don't wait for it
        // while the first probe of this launch runs.
        let remembered = defaults.dictionary(forKey: "macStatuses") as? [String: String] ?? [:]
        for mac in macs {
            switch remembered[mac.id] {
            case "unreachable": statuses[mac.id] = .unreachable
            case "refused": statuses[mac.id] = .refused
            default: break
            }
        }
        let currentID = defaults.string(forKey: "macCurrent")
        current = macs.first { $0.id == currentID } ?? macs.first
        if let id = defaults.string(forKey: "macSync") {
            syncMacID = id
        } else if !syncDeclined, let id = Self.lastSyncedMac(among: macs) ?? (hasSyncedFolder ? current?.id : nil) {
            // Before the sync had a Mac of its own, it ran with the Mac that was browsed, which keeps it.
            syncMacID = id
            defaults.set(id, forKey: "macSync")
        }
        for mac in macs { listings[mac.id] = Self.loadListing(mac.id) }
        // Bonjour browsing starts once the app is active (becameActive), not during launch or a background refresh, and
        // only with a paired Mac or once Pair a Mac opened.
        discovery.onChange = { [weak self] in self?.probeAll() }
        startSchedules()
        cache.sweep()
    }

    // MARK: Paired Macs

    private struct StoredMac: Codable {
        var id: String
        var name: String
        var addresses: [String]
        var port: Int
        var https: Bool
    }

    private func loadMacs() {
        guard let data = defaults.data(forKey: "macs"), let stored = try? JSONDecoder().decode([StoredMac].self, from: data) else { return }
        macs = stored.compactMap { mac in
            guard let key = MacKeychain.get(mac.id) else { return nil }
            return MacInfo(id: mac.id, name: mac.name, addresses: mac.addresses, port: mac.port, key: key, https: mac.https)
        }
    }

    private func saveMacs() {
        let stored = macs.map { StoredMac(id: $0.id, name: $0.name, addresses: $0.addresses, port: $0.port, https: $0.https) }
        defaults.set(try? JSONEncoder().encode(stored), forKey: "macs")
    }

    func status(of mac: MacInfo) -> MacStatus { statuses[mac.id] ?? .connecting }

    func pair(with url: URL) async throws -> MacInfo {
        var mac = try MacPairing.parse(url)
        switch await Self.probe(candidates(for: mac), key: mac.key, session: session) {
        case let .found(route, hello):
            remember(hello)
            mac = Self.adopting(hello, into: mac)
            routes[mac.id] = route
            statuses[mac.id] = .connected
            answered[mac.id] = Date()
        case .refused:
            throw Failure.refused
        case .unreachable:
            // A link from a Mac app that names itself pairs now and connects later; an older link has nothing to
            // know the Mac by until it answers.
            guard !mac.id.hasPrefix("link:") else { throw Failure.unreachable(mac.name) }
            statuses[mac.id] = .unreachable
        }
        MacKeychain.set(mac.key, for: mac.id)
        // Pairing again replaces the Mac's old key, and an entry of the same Mac from a link that didn't name it.
        let old = macs.filter { $0.id == mac.id || $0.id.hasPrefix("link:") && !Set($0.addresses).isDisjoint(with: mac.addresses) }
        for stale in old where stale.id != mac.id { MacKeychain.remove(stale.id) }
        let index = macs.firstIndex { old.contains($0) } ?? macs.endIndex
        macs.removeAll { old.contains($0) }
        macs.insert(mac, at: min(index, macs.endIndex))
        saveMacs()
        rememberStatuses()
        browseWhileActive()
        current = mac
        onChange?()
        if !noSync { Task { try? await sync() } }
        return mac
    }

    func forget(_ mac: MacInfo) {
        MacKeychain.remove(mac.id)
        macs.removeAll { $0.id == mac.id }
        routes[mac.id] = nil
        statuses[mac.id] = nil
        answered[mac.id] = nil
        rememberStatuses()
        listings[mac.id] = nil
        syncLibraries[mac.id] = nil
        otherLibraries[mac.id] = nil
        rememberLibraries()
        try? FileManager.default.removeItem(at: Self.listingURL(mac.id))
        saveMacs()
        if current?.id == mac.id { current = macs.first }
        if syncReplace?.macID == mac.id {
            keepReplace(nil)
            syncReplaceFailure = nil
        }
        if mac.id == syncMacID {
            stoppedSync = nil
            dismissedSync = nil
            setHasSyncedFolder(false)
            AppModel.shared?.settings.syncedFolder = nil
        }
        onChange?()
    }

    // MARK: Reaching a Mac

    private typealias Probe = MacReach.Probe

    /// The addresses to try, the one that Bonjour found on this network first.
    private func candidates(for mac: MacInfo) -> [Route] {
        var routes: [Route] = []
        if !onlyNames, let found = discovery.found[mac.id], let url = URL(string: "http://\(found.host):\(found.port)") {
            routes.append(Route(base: url, local: true))
        }
        for route in MacReach.routes(for: mac, onlyNames: onlyNames) where !routes.contains(where: { $0.base == route.base }) {
            routes.append(route)
        }
        return routes
    }

    nonisolated static func isLocal(_ address: String) -> Bool { MacReach.isLocal(address) }

    nonisolated static func unknownHost(_ body: Data) -> Bool { MacReach.unknownHost(body) }

    private nonisolated static func probe(_ candidates: [Route], key: String, session: URLSession) async -> Probe {
        await MacReach.probe(candidates, key: key, session: session)
    }

    /// The Mac as it describes itself now: its name, its addresses and whether it serves HTTPS on its Tailscale name.
    private nonisolated static func adopting(_ hello: MacWire.Hello, into mac: MacInfo) -> MacInfo {
        var mac = mac
        mac.id = hello.id
        mac.name = hello.name
        var addresses = hello.addresses
        if let tailscale = hello.tailscale { addresses.append(tailscale) }
        // Addresses from the pairing link that the Mac doesn't list now still go last, for a Mac that has more than one
        // network.
        for address in mac.addresses where !addresses.contains(address) { addresses.append(address) }
        mac.addresses = Array(addresses.prefix(8))
        mac.https = hello.https
        return mac
    }

    @discardableResult
    func probe(_ mac: MacInfo) async -> Route? {
        await startProbe(mac).value
    }

    /// The probe of the Mac that runs now, or a new one. It is registered before this returns, so a caller can wait
    /// for it without starting another.
    private func startProbe(_ mac: MacInfo) -> Task<Route?, Never> {
        if let task = probing[mac.id] { return task }
        if routes[mac.id] == nil, statuses[mac.id] != .unreachable, statuses[mac.id] != .refused { setStatus(.connecting, of: mac.id) }
        let candidates = candidates(for: mac)
        let session = session
        let task = Task { @MainActor [weak self] () -> Route? in
            let result = await Self.probe(candidates, key: mac.key, session: session)
            guard let self else { return nil }
            probing[mac.id] = nil
            probed[mac.id] = Date()
            return finishProbe(mac, result)
        }
        probing[mac.id] = task
        return task
    }

    private func finishProbe(_ mac: MacInfo, _ result: Probe) -> Route? {
        guard case let .found(route, hello) = result else {
            routes[mac.id] = nil
            if case .refused = result { setStatus(.refused, of: mac.id) } else { setStatus(.unreachable, of: mac.id) }
            return nil
        }
        routes[mac.id] = route
        answered[mac.id] = Date()
        let away = statuses[mac.id] == .unreachable || statuses[mac.id] == .refused
        update(mac, with: hello)
        answered[hello.id] = Date()
        setStatus(.connected, of: hello.id)
        // The songs shown while the Mac was away are the ones of its last answer, so a Mac that answers again lists
        // them anew.
        if away, current?.id == hello.id { Task { await refreshSongs() } }
        return route
    }

    /// Asks the Mac whether it answers now, also when it didn't answer a moment ago, and waits for its answer: Retry
    /// beside Not reachable, and the car's screen that just connected.
    func check(_ mac: MacInfo) async -> MacStatus {
        await probe(mac)
        return status(of: macs.first { $0.id == mac.id } ?? mac)
    }

    private func update(_ mac: MacInfo, with hello: MacWire.Hello) {
        remember(hello)
        guard let index = macs.firstIndex(where: { $0.id == mac.id }) else { return }
        if computes[hello.id] != hello.compute {
            computes[hello.id] = hello.compute
            defaults.set(try? JSONEncoder().encode(computes), forKey: "macComputes")
        }
        let updated = Self.adopting(hello, into: macs[index])
        guard updated != macs[index] else { return }
        if updated.id != mac.id {
            MacKeychain.set(updated.key, for: updated.id)
            MacKeychain.remove(mac.id)
            routes[updated.id] = routes[mac.id]
            routes[mac.id] = nil
        }
        macs[index] = updated
        saveMacs()
        if current?.id == mac.id { current = updated }
        onChange?()
    }

    private func setStatus(_ status: MacStatus, of id: String) {
        guard statuses[id] != status else { return }
        statuses[id] = status
        rememberStatuses()
        onChange?()
    }

    /// Keeps the Macs that didn't answer or refused the pairing key for the next launch.
    private func rememberStatuses() {
        var remembered: [String: String] = [:]
        for mac in macs {
            switch statuses[mac.id] {
            case .unreachable: remembered[mac.id] = "unreachable"
            case .refused: remembered[mac.id] = "refused"
            default: break
            }
        }
        defaults.set(remembered, forKey: "macStatuses")
    }

    func probeAll() {
        // Registered before this returns, so a request made right after waits for this probe instead of starting
        // another. A Mac that didn't answer at the last launch still fails a request at once until this probe finds it.
        for mac in macs { _ = startProbe(mac) }
    }

    /// Seconds since a Mac's last answer within which a request goes straight to the address that answered. Later, the
    /// Mac is asked first, with the probe's short timeouts of 3 or 8 seconds, instead of holding a play or a copy until
    /// the request's own timeout of 20 or 30 seconds runs out. Asking costs one round trip to a Mac that answers, and
    /// the open app asks every 20 seconds anyway, so a Mac that went away holds a request only within this many seconds
    /// of its last answer.
    nonisolated static let freshness: TimeInterval = 10

    /// How a request reaches a Mac.
    enum Reach: Equatable, Sendable {
        /// At the address that answered a moment ago.
        case route(Route)
        /// After asking each address of the Mac, or waiting for the probe that does it now.
        case probe
        /// Not now: the Mac didn't answer the last probe or refused the pairing key.
        case offline
    }

    /// How a request reaches a Mac from what the iPhone knows of it. Only requests that `ask` (a sync, Retry) probe a
    /// Mac that didn't answer; the others fail at once, so nothing on screen waits for a Mac that is away. The ticker,
    /// Bonjour and Retry probe it again, and its songs come back as soon as it answers.
    nonisolated static func reach(route: Route?, status: MacStatus?, answered: Date?, probing: Bool, asks: Bool, now: Date = Date()) -> Reach {
        if !asks, status == .unreachable || status == .refused { return .offline }
        if probing { return .probe }
        if let route, status == .connected, let answered, now.timeIntervalSince(answered) < freshness { return .route(route) }
        return .probe
    }

    private func reach(_ mac: MacInfo, asks: Bool) -> Reach {
        Self.reach(route: routes[mac.id], status: statuses[mac.id], answered: answered[mac.id], probing: probing[mac.id] != nil, asks: asks)
    }

    /// Where a request finds the Mac now. A Mac that didn't answer fails at once unless the request `asks`.
    func route(for mac: MacInfo, asks: Bool = false) async throws -> Route {
        switch reach(mac, asks: asks) {
        case let .route(route):
            return route
        case .offline:
            // The request fails at once, and the Mac is asked again behind it, so one that came back answers the next.
            if probing[mac.id] == nil, Date().timeIntervalSince(probed[mac.id] ?? .distantPast) > 10 { _ = startProbe(mac) }
            throw statuses[mac.id] == .refused ? Failure.refused : Failure.unreachable(mac.name)
        case .probe:
            if let route = await probe(mac) { return route }
            throw statuses[mac.id] == .refused ? Failure.refused : Failure.unreachable(mac.name)
        }
    }

    /// The Mac answered a moment ago at its last address, and no probe asks it now, so a planner can count on it.
    func answers(_ mac: MacInfo) -> Route? {
        guard case let .route(route) = reach(mac, asks: false) else { return nil }
        return route
    }

    /// Asks the Macs that answered before, but not within `freshness`, whether they still answer, and waits at most
    /// `seconds` for them, so a planner only weighs Macs that answer now. A Mac that answers later isn't waited for: the
    /// iPhone does the work.
    func freshen(within seconds: TimeInterval) async {
        // A Mac known to be away isn't waited for, even while a probe asks it again: the iPhone does the work.
        let stale = macs.filter { mac in
            guard statuses[mac.id] == .connected || statuses[mac.id] == .connecting else { return false }
            return answers(mac) == nil
        }
        guard !stale.isEmpty else { return }
        for mac in stale { _ = startProbe(mac) }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, stale.contains(where: { probing[$0.id] != nil }), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func makeRequest(_ path: String, query: [URLQueryItem] = [], method: String = "GET", json: [String: Any]? = nil, mac: MacInfo,
                 route: Route) -> URLRequest {
        var components = URLComponents(url: route.base, resolvingAgainstBaseURL: false)!
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        // URLComponents leaves + as it is, and the Mac reads it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue(mac.key, forHTTPHeaderField: Self.keyHeader)
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        return request
    }

    /// One request to the Mac. A request that can't reach the address that worked last looks for the Mac again and
    /// tries once more. A Mac that didn't answer the last probe isn't asked unless the request `asks`.
    func call(_ path: String, query: [URLQueryItem] = [], method: String = "GET", json: [String: Any]? = nil, mac: MacInfo? = nil,
              timeout: TimeInterval = 20, asks: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard let mac = mac ?? current else { throw Failure.noMac }
        var attempt = 0
        while true {
            let route = try await route(for: mac, asks: asks)
            var request = makeRequest(path, query: query, method: method, json: json, mac: mac, route: route)
            request.timeoutInterval = timeout
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                // A Mac that doesn't serve on this address answers like one that doesn't know the key, so the words
                // tell them apart, and another address is tried.
                if http.statusCode == 403, Self.unknownHost(data) { throw URLError(.cannotConnectToHost) }
                if http.statusCode == 403 {
                    setStatus(.refused, of: mac.id)
                    throw Failure.refused
                }
                // Any other answer, a failed one too, says that the Mac is there.
                answered[mac.id] = Date()
                setStatus(.connected, of: mac.id)
                guard (200 ..< 300).contains(http.statusCode) else {
                    throw Failure.mac(String(data: data, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 } ?? "The Mac answered \(http.statusCode)")
                }
                return (data, http)
            } catch let error as URLError where attempt == 0 && error.code != .cancelled {
                attempt += 1
                routes[mac.id] = nil
            }
        }
    }

    /// A request that got no answer, which `call` reports as the Mac being unreachable.
    static func dropped(_ error: Error) -> Bool {
        if error is URLError { return true }
        if case Failure.unreachable = error { return true }
        return false
    }

    func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], mac: MacInfo? = nil, timeout: TimeInterval = 20, asks: Bool = false) async throws -> T {
        let (data, _) = try await call(path, query: query, mac: mac, timeout: timeout, asks: asks)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func post<T: Decodable>(_ path: String, _ json: [String: Any], mac: MacInfo? = nil, asks: Bool = false) async throws -> T {
        let (data, _) = try await call(path, method: "POST", json: json, mac: mac, asks: asks)
        return try JSONDecoder().decode(T.self, from: data)
    }

    @discardableResult
    func post(_ path: String, _ json: [String: Any], mac: MacInfo? = nil, asks: Bool = false) async throws -> Data {
        try await call(path, method: "POST", json: json, mac: mac, asks: asks).0
    }

    private func mac(_ id: String?) -> MacInfo? { macs.first { $0.id == id } }

    // MARK: Songs

    /// The current Mac's songs from its last answer, which show at launch before the Mac is asked, and while it doesn't
    /// answer.
    func listedSongs() -> [Song] {
        guard let mac = current, let listing = listings[mac.id] else { return [] }
        return SongAnalysisStore.shared.apply(to: listing.songs.map { $0.song(macID: mac.id) })
    }

    /// The current Mac's songs, with the keys that Analyze found for them filled in where the listing has none yet.
    func songs() async throws -> [Song] {
        guard let mac = current else { throw Failure.noMac }
        do {
            let answers = onlineAnswerCount
            var library: MacWire.Library = try await get("/api/library", mac: mac)
            if answers != onlineAnswerCount, let online = onlineAnswers[mac.id] { library.online = online }
            keep(library, of: mac.id)
            if library.pending > 0 { refreshSoon() }
            return SongAnalysisStore.shared.apply(to: library.songs.map { $0.song(macID: mac.id) })
        } catch {
            // The songs from the last answer, while the Mac can't be reached.
            if listings[mac.id] != nil { return listedSongs() }
            throw error
        }
    }

    func key(of song: Song) async throws -> SongFacts {
        // A synced song of the iPhone is asked for by the Mac's copy of it.
        let copy = song.isLocal ? current.flatMap { copy(of: song, on: $0.id) } : await entry(of: song)
        guard let entry = copy else { throw Failure.notAMacSong }
        struct Answer: Decodable {
            let key: String?
            let bpm: Double?
            let sound: String?
        }
        let answer: Answer = try await post("/api/key", ["song": entry.id], mac: song.isLocal ? current : mac(song.macID))
        return SongFacts(key: answer.key, bpm: answer.bpm, sound: answer.sound)
    }

    /// The Mac's copy of an iPhone song: at the same place in the Synced folder, or the same file anywhere.
    private func copy(of song: Song, on macID: String) -> MacWire.LibrarySong? {
        guard case let .local(path) = song.source, let listing = listings[macID] else { return nil }
        let places = places(of: macID)
        if let root = listing.synced, !root.isEmpty, let i = places.paths["\(root)/\(path)"] { return listing.songs[i] }
        return song.contentHash.flatMap { places.hashes[$0] }.map { listing.songs[$0] }
    }

    /// Where a listing has each path and content hash. A library is asked about all of its songs at once while Analyze runs.
    private func places(of macID: String) -> ListingPlaces {
        if let known = listingPlaces[macID] { return known }
        var places = ListingPlaces()
        for (i, song) in (listings[macID]?.songs ?? []).enumerated() {
            places.paths[song.path] = i
            if let hash = song.hash { places.hashes[hash] = i }
        }
        listingPlaces[macID] = places
        return places
    }

    // MARK: How songs sound

    func soundModel(of mac: MacInfo) -> Bool? { statuses[mac.id] == .connected ? computes[mac.id]?.soundModel : nil }

    func measures(_ song: Song) -> Bool {
        guard let mac = song.isLocal ? current : mac(song.macID), soundModel(of: mac) == true else { return false }
        return !song.isLocal || copy(of: song, on: mac.id) != nil
    }

    func analyzeLibrary(_ action: String?, on mac: MacInfo) async throws -> MacWire.Analyze {
        guard let action else { return try await get("/api/analyze", mac: mac) }
        return try await post("/api/analyze", ["action": action], mac: mac)
    }

    func sounds(since version: String?) async throws -> SongSounds.MacSounds {
        guard let mac = current else { throw Failure.noMac }
        struct Answer: Decodable {
            let version: String
            let songs: [String: String]?
        }
        let query = version.map { [URLQueryItem(name: "version", value: $0)] } ?? []
        let (data, _) = try await call("/api/sounds", query: query, mac: mac, timeout: 60)
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        guard let songs = answer.songs else { throw Failure.gone }
        let paths = Dictionary((listings[mac.id]?.songs ?? []).map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
        return SongSounds.MacSounds(version: answer.version, songs: Dictionary(songs.compactMap { id, sound in paths[id].map { ($0, sound) } },
                                                                                uniquingKeysWith: { first, _ in first }))
    }

    func exchangePresets(_ list: SongPresetList) async throws -> SongPresetList {
        guard let mac = current else { throw Failure.noMac }
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(list)) as? [String: Any] ?? [:]
        let (data, _) = try await call("/api/presets", method: "POST", json: body, mac: mac)
        return try JSONDecoder().decode(SongPresetList.self, from: data)
    }

    /// The painted covers that the Mac has.
    func presetArt() async throws -> PresetArt.Listing {
        try JSONDecoder().decode(PresetArt.Listing.self, from: await call("/api/presets/art").0)
    }

    func presetNames() async throws -> NameMatches.Listing {
        try JSONDecoder().decode(NameMatches.Listing.self, from: await call("/api/presets/names").0)
    }

    func presetArt(_ id: String) async throws -> Data {
        try await call("/api/presets/art", query: [URLQueryItem(name: "id", value: id)], timeout: 60).0
    }

    func sendPresetArt(_ id: String, _ picture: Data) async throws {
        _ = try await call("/api/presets/art", method: "POST", json: ["id": id, "picture": picture.base64EncodedString()], timeout: 60)
    }

    /// New cover on a device without a key of its own. The Mac paints, and keeps the picture.
    func paintPreset(_ preset: SongPreset) async throws -> SongPreset.Art {
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preset)) as? [String: Any] ?? [:]
        return try JSONDecoder().decode(SongPreset.Art.self, from: await call("/api/presets/paint", method: "POST", json: body, timeout: 150).0)
    }

    /// Lists the current Mac's songs in the library, for the songs face and CarPlay.
    func refreshSongs() async {
        guard let model = AppModel.shared else { return }
        guard current != nil else {
            model.library.macSongs = []
            return
        }
        guard let songs = try? await songs() else { return }
        model.library.listed(songs)
        // The downloads that waited for the Mac to answer.
        DownloadSender.shared.sendSoon()
        // The shelves and the hidden albums that the iPad or the TV changed meanwhile.
        await model.syncShelves()
        // The presets, and how the Mac's songs sound.
        await model.syncPresets()
    }

    /// The Mac reads the tags of new files in the background, and its answer says how many it hasn't read yet.
    private func refreshSoon() {
        guard refreshing == nil else { return }
        refreshing = Task {
            try? await Task.sleep(for: .seconds(3))
            refreshing = nil
            await refreshSongs()
        }
    }

    private func keep(_ library: MacWire.Library, of id: String) {
        listings[id] = library
        // The Mac's Noiseblend integration also lets the iPhone ask Noiseblend for the Spotify pages of the links.
        if id == current?.id { UserDefaults.standard.set(library.online == true, forKey: OnlineLinks.allowedKey) }
        try? FileManager.default.createDirectory(at: Self.listingURL(id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(library).write(to: Self.listingURL(id), options: .atomic)
    }

    private static func listingURL(_ id: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacSongs/listing-\(MacCache.slug(id)).json")
    }

    private static func loadListing(_ id: String) -> MacWire.Library? {
        (try? Data(contentsOf: listingURL(id))).flatMap { try? JSONDecoder().decode(MacWire.Library.self, from: $0) }
    }

    /// Tag edits of the iPhone's songs, which the Mac's copies in its Synced folder follow in the listing until the next
    /// sync lists them again: their new paths, hashes and sizes, so the library still finds them as copies of the
    /// iPhone's songs. Paths are inside the Muskey folder.
    func followPhoneEdits(_ edits: [(from: String, to: String, hash: String?, size: Int64)], mac macID: String) {
        guard var listing = listings[macID], let root = listing.synced, !root.isEmpty else { return }
        var changed = false
        for edit in edits {
            guard let i = listing.songs.firstIndex(where: { $0.path == "\(root)/\(edit.from)" }) else { continue }
            listing.songs[i].path = "\(root)/\(edit.to)"
            listing.songs[i].hash = edit.hash
            listing.songs[i].size = edit.size
            changed = true
        }
        if changed { keep(listing, of: macID) }
    }

    /// The path of the song that the Mac lists under its own id, after a tag edit gave the song a new id.
    func listedPath(ofEntry id: String, mac macID: String) -> String? {
        listings[macID]?.songs.first { $0.id == id }?.path
    }

    /// The Mac's own entry of a song, which has the id that its requests take.
    func entry(of song: Song) async -> MacWire.LibrarySong? {
        guard case let .mac(macID, path) = song.source else { return nil }
        if let found = listings[macID]?.songs.first(where: { $0.path == path }) { return found }
        guard current?.id == macID else { return nil }
        _ = try? await songs()
        return listings[macID]?.songs.first { $0.path == path }
    }

    /// A cover is only asked from a Mac that answered: one that doesn't, or that the first probe of the launch still
    /// asks, would hold up the covers queued behind it, and the covers are asked again once the Mac answers.
    /// Throws when the Mac didn't answer this request, so the cover isn't taken for missing.
    func cover(for song: Song) async throws -> Data? {
        switch song.source {
        case .local:
            return nil
        case let .mac(macID, _):
            guard let mac = mac(macID), statuses[macID] == .connected else { return nil }
            if song.coverOfShelf != nil {
                guard let entry = await entry(of: song) else { return nil }
                return try await songCover(entry: entry.id, mac: mac, album: true)
            }
            if song.ownCover == true, let entry = await entry(of: song), entry.cover, let data = try await songCover(entry: entry.id, mac: mac) { return data }
            // Albums without a cover in any of their songs aren't asked for.
            let songs = listings[macID]?.songs ?? []
            guard songs.isEmpty || songs.contains(where: { ($0.cover || $0.albumPicture != nil) && $0.song(macID: macID).albumID == song.albumID }) else { return nil }
            return try await coverAnswer("/api/albumcover", query: [URLQueryItem(name: "artist", value: song.albumOwner),
                                                                    URLQueryItem(name: "album", value: song.album)], mac: mac)
        case let .macStream(macID):
            guard let mac = mac(macID), statuses[macID] == .connected else { return nil }
            return try await coverAnswer("/api/nowcover", mac: mac)
        }
    }

    /// The cover that one song's file carries, by the Mac's id of the song. The cover of `cover(for:)` is its album's.
    /// With `album`, the picture that the song's album or shelf shows in place of it, when there is one.
    func songCover(entry id: String, mac: MacInfo, album: Bool = false) async throws -> Data? {
        try await coverAnswer("/api/cover/\(id)", query: album ? [URLQueryItem(name: "album", value: "1")] : [], mac: mac)
    }

    /// Nil when the Mac answered that there is no cover.
    private func coverAnswer(_ path: String, query: [URLQueryItem] = [], mac: MacInfo) async throws -> Data? {
        do { return try await call(path, query: query, mac: mac).0 } catch {
            if Self.dropped(error) { throw error }
            return nil
        }
    }

    // MARK: Copies

    func estimatedSeconds(forBytes bytes: Int64) -> Double {
        let local = current.flatMap { routes[$0.id] }?.local ?? true
        return speeds.seconds(forBytes: bytes, local: local)
    }

    func cachedFile(for song: Song) -> URL? { cache.file(for: song, touch: false) }

    func isKept(_ song: Song) -> Bool { cache.isKept(song) }

    // MARK: Delete and Remove

    func syncedRoot(of macID: String) -> String? { listings[macID]?.synced }

    /// The Mac moves the files to its Trash. A user asked for it, so a Mac that didn't answer the last probe is asked
    /// too. The songs leave the listing that shows while the Mac doesn't answer, with the Mac's copies of the iPhone
    /// songs, and their copies in the cache are deleted.
    func trash(_ songs: [Song], on target: MacInfo?) async throws -> [String] {
        guard let mac = target ?? current else { throw Failure.noMac }
        var paths: [String] = [], synced: [String] = []
        for song in songs {
            switch song.source {
            case let .mac(macID, path) where macID == mac.id: paths.append(path)
            case let .local(path): synced.append(path)
            default: break
            }
        }
        guard !paths.isEmpty || !synced.isEmpty else { return [] }
        let answer: MacWire.Trashed = try await post("/api/library/trash", ["paths": paths, "synced": synced], mac: mac, asks: true)
        let done = answer.moved + answer.synced + answer.missing
        if done.isEmpty, !answer.refused.isEmpty { throw Failure.mac("The Mac refused to delete those songs") }
        if var listing = listings[mac.id] {
            var gone = Set(answer.moved + answer.missing)
            if let root = listing.synced, !root.isEmpty {
                for path in answer.synced + answer.missing { gone.insert("\(root)/\(path)") }
            }
            listing.songs.removeAll { gone.contains($0.path) }
            keep(listing, of: mac.id)
        }
        for song in songs where !song.isLocal { cache.remove(song) }
        onChange?()
        return done
    }

    /// The Mac takes the folder out of its Settings > Library, and its songs leave the listing.
    func unshare(root: String) async throws {
        guard let mac = current else { throw Failure.noMac }
        try await post("/api/library/unshare", ["folder": root], mac: mac, asks: true)
        if var listing = listings[mac.id] {
            listing.songs.removeAll { $0.path.hasPrefix(root + "/") }
            listing.folders.removeAll { $0 == root }
            keep(listing, of: mac.id)
        }
        onChange?()
    }

    // MARK: Noiseblend integration

    /// Only a Mac that answered is asked, so Settings never waits for a Mac that is away. An answer that arrives after
    /// a flip of the switch is older than the flip, and is left out.
    func refreshOnlineLookup() async {
        guard let mac = current, statuses[mac.id] == .connected else { return }
        let answers = onlineAnswerCount
        guard let answer: MacWire.Settings = try? await get("/api/settings", mac: mac, timeout: 5), let online = answer.onlineKeys,
              answers == onlineAnswerCount
        else { return }
        follow(online: online, of: mac.id)
    }

    /// A person flipped the switch, so a Mac that didn't answer the last probe is asked too.
    func setOnlineLookup(_ on: Bool) async throws {
        guard let mac = current else {
            UserDefaults.standard.set(on, forKey: OnlineLinks.allowedKey)
            return
        }
        let answer: MacWire.Settings = try await post("/api/settings", ["onlineKeys": on], mac: mac, asks: true)
        follow(online: answer.onlineKeys ?? on, of: mac.id)
    }

    /// The Mac's answer goes into the iPhone's copy, and into the listing that is kept for the Mac, because every keep
    /// of that listing writes the copy again.
    private func follow(online: Bool, of id: String) {
        onlineAnswers[id] = online
        onlineAnswerCount += 1
        if var listing = listings[id], listing.online != online {
            listing.online = online
            keep(listing, of: id)
        }
        if id == current?.id { UserDefaults.standard.set(online, forKey: OnlineLinks.allowedKey) }
    }

    func copy(_ song: Song, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if let file = cache.file(for: song, touch: false) {
            progress(1)
            return file
        }
        copyProgress[song.id, default: []].append(progress)
        if let task = copies[song.id] { return try await task.value }
        let task = Task { () throws -> URL in
            defer {
                copies[song.id] = nil
                copyProgress[song.id] = nil
            }
            return try await download(song)
        }
        copies[song.id] = task
        return try await task.value
    }

    private func reportCopy(_ id: String, _ value: Double) {
        copyProgress[id]?.forEach { $0(value) }
    }

    private func download(_ song: Song) async throws -> URL {
        guard case let .mac(macID, path) = song.source, let mac = mac(macID) else { throw Failure.notAMacSong }
        guard let entry = await entry(of: song) else { throw Failure.gone }
        if copyDelay > 0 { try await Task.sleep(for: .seconds(copyDelay)) }
        var name = (path as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "-")
        if name.isEmpty || name.hasPrefix(".") { name = "Song" + name }
        let target = cache.folder(for: song).appendingPathComponent(name)
        let id = song.id
        let (result, route) = try await transfer(mac) { [self] route in
            try await MacTransfer.download(makeRequest("/api/file", query: [URLQueryItem(name: "song", value: entry.id)], mac: mac, route: route), to: target) { p in
                Task { @MainActor in MacLink.shared.reportCopy(id, p) }
            }
        }
        speeds.add(bytes: result.bytes, seconds: result.seconds, local: route.local)
        defaults.set(try? JSONEncoder().encode(speeds), forKey: "macSpeeds")
        cache.add(song, at: target, hash: result.response.value(forHTTPHeaderField: "X-Content-Hash"))
        onChange?()
        // Stems are about 1.2 MB a second of song: they come along only on the same network.
        if route.local, entry.stems { Task { _ = await stems(for: song) } }
        return cache.file(for: song, touch: false) ?? target
    }

    /// A transfer that looks for the Mac again and tries once more when the address that worked last fails.
    func transfer(_ mac: MacInfo, asks: Bool = false, _ run: (Route) async throws -> MacTransfer.Result) async throws -> (MacTransfer.Result, Route) {
        var attempt = 0
        while true {
            let route = try await route(for: mac, asks: asks)
            do {
                let result = try await run(route)
                answered[mac.id] = Date()
                return (result, route)
            } catch let error as URLError where attempt == 0 && error.code != .cancelled {
                attempt += 1
                routes[mac.id] = nil
            } catch let MacTransfer.Failure.status(403, body) where Self.unknownHost(Data(body.utf8)) {
                guard attempt == 0 else { throw URLError(.cannotConnectToHost) }
                attempt += 1
                routes[mac.id] = nil
            } catch MacTransfer.Failure.status(403, _) {
                setStatus(.refused, of: mac.id)
                throw Failure.refused
            }
        }
    }

    func stems(for song: Song) async -> URL? {
        if let url = cache.stems(for: song) { return url }
        if let task = stemCopies[song.id] { return await task.value }
        let task = Task { () -> URL? in
            defer { stemCopies[song.id] = nil }
            guard case let .mac(macID, _) = song.source, let mac = mac(macID), let entry = await entry(of: song), entry.stems else { return nil }
            let target = cache.folder(for: song).appendingPathComponent("song.stems")
            guard let (result, _) = try? await transfer(mac, { [self] route in
                try await MacTransfer.download(makeRequest("/api/stems", query: [URLQueryItem(name: "song", value: entry.id)] + Self.packedQuery, mac: mac,
                                                           route: route), to: target)
            }), (try? await unpackStems(at: target, bytes: result.bytes)) != nil else { return nil }
            cache.addStems(song, at: target)
            return cache.stems(for: song) ?? target
        }
        stemCopies[song.id] = task
        return await task.value
    }

    // MARK: Separating on a Mac

    /// A paired Mac as the stems planner sees it, with the song's entry in the Mac's folders when the Mac has it.
    struct StemsCandidate {
        var mac: MacInfo
        var entry: MacWire.LibrarySong?
        /// The content hash of the iPhone's file, which names the song for a Mac that has to receive it.
        var hash: String?
        var planner: StemsPlanner.Mac
    }

    /// The Macs that can separate the song now: paired, answering at their last address within `freshness` and new
    /// enough to separate for the iPhone. A Mac that doesn't answer, refused the pairing key or is being asked again is
    /// left out, so the iPhone never waits for it before it separates the song.
    func stemsCandidates(for song: Song, hash: String?) -> [StemsCandidate] {
        macs.compactMap { mac in
            guard let route = answers(mac), let compute = computes[mac.id] else { return nil }
            let entry = libraryEntry(of: song, on: mac.id, hash: hash)
            let sent = hash.map { sentForStems.contains("\(mac.id)|\($0)") } ?? false
            let startup = compute.warm == true ? StemsPlanner.macOverhead : StemsPlanner.macOverhead + (compute.startup ?? StemsPlanner.defaultMacColdStartup)
            let planner = StemsPlanner.Mac(id: mac.id, speed: compute.stems ?? StemsPlanner.defaultMacSpeed, busy: compute.busy,
                                           hasStems: entry?.stems ?? false, hasSong: entry != nil || sent,
                                           download: speeds.bytesPerSecond(local: route.local), upload: speeds.uploadBytesPerSecond(local: route.local),
                                           latency: TransferSpeeds.latency, startup: startup,
                                           packed: compute.packedStems == true ? speeds.packedPart : 1)
            return StemsCandidate(mac: mac, entry: entry, hash: hash, planner: planner)
        }
    }

    /// The Mac's entry of a song: the song itself for a song of that Mac, or a file with the same content, or with
    /// the same name and size while the Mac hasn't hashed it yet.
    func libraryEntry(of song: Song, on macID: String, hash: String?) -> MacWire.LibrarySong? {
        let songs = listings[macID]?.songs ?? []
        if case let .mac(id, path) = song.source, id == macID { return songs.first { $0.path == path } }
        if let hash = hash ?? song.contentHash, let found = songs.first(where: { $0.hash == hash }) { return found }
        guard song.size > 0, let name = song.source.path.map({ ($0 as NSString).lastPathComponent }) else { return nil }
        return songs.first { $0.size == song.size && ($0.path as NSString).lastPathComponent == name }
    }

    /// The Macs' entries of many songs, by the songs' ids, as `libraryEntry` finds each: a song of a Mac on that Mac, and one of
    /// the Muskey folder on the current Mac.
    func libraryEntries(of songs: [Song]) -> [String: (mac: MacInfo, entry: MacWire.LibrarySong)] {
        var paths: [String: [String: MacWire.LibrarySong]] = [:]
        var hashes: [String: MacWire.LibrarySong]?, files: [String: MacWire.LibrarySong] = [:]
        var found: [String: (mac: MacInfo, entry: MacWire.LibrarySong)] = [:]
        for song in songs {
            switch song.source {
            case let .mac(id, path):
                if paths[id] == nil { paths[id] = Dictionary((listings[id]?.songs ?? []).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first }) }
                if let mac = mac(id), let entry = paths[id]?[path] { found[song.id] = (mac, entry) }
            case let .local(path):
                guard let mac = current else { continue }
                if hashes == nil {
                    let listed = listings[mac.id]?.songs ?? []
                    hashes = Dictionary(listed.compactMap { entry in entry.hash.map { ($0, entry) } }, uniquingKeysWith: { first, _ in first })
                    files = Dictionary(listed.map { ("\($0.size)|" + ($0.path as NSString).lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
                }
                let entry = song.contentHash.flatMap { hashes?[$0] } ?? (song.size > 0 ? files["\(song.size)|" + (path as NSString).lastPathComponent] : nil)
                if let entry { found[song.id] = (mac, entry) }
            case .macStream:
                continue
            }
        }
        return found
    }

    enum StemsStep: Sendable {
        case upload, separation, download
    }

    /// Has a Mac separate the song's instruments and downloads the stems to `target`. A song that the Mac doesn't have
    /// is sent from `file` first. The Mac's job is stopped when the task is cancelled, and given up when its progress
    /// doesn't move for `stall` seconds.
    func separateStems(of song: Song, file: URL?, with candidate: StemsCandidate, to target: URL, stall: TimeInterval = 30,
                       progress: @escaping @MainActor (StemsStep, Double) -> Void) async throws -> URL {
        let mac = candidate.mac
        let started = try await startJob("/api/separate", [:], entry: candidate.entry, hash: candidate.hash, file: file, mac: mac) { value in
            Task { @MainActor in progress(.upload, value) }
        }
        let job = try await watch(started, mac: mac, stall: stall) { job in progress(.separation, job.progress ?? 0) }
        guard let path = job.file else { throw Failure.mac("The Mac has no stems for the song") }
        let (result, route) = try await transfer(mac) { [self] route in
            try await MacTransfer.download(makeRequest(path, query: Self.packedQuery, mac: mac, route: route), to: target) { value in
                Task { @MainActor in progress(.download, value) }
            }
        }
        speeds.add(bytes: result.bytes, seconds: result.seconds, local: route.local)
        try await unpackStems(at: target, bytes: result.bytes)
        defaults.set(try? JSONEncoder().encode(speeds), forKey: "macSpeeds")
        return target
    }

    /// Asks a Mac to encode the stems that it sends as AAC. A Mac that can't sends the stems file itself.
    static let packedQuery = [URLQueryItem(name: "packed", value: "aac")]

    /// Unpacks stems that a Mac packed into the stems file that the iPhone plays, at the same place, and remembers the
    /// part of the size that the packed stems took for the next estimates. Stems that weren't packed stay as they are.
    func unpackStems(at url: URL, bytes: Int64) async throws {
        guard StemsPack.isPacked(url) else { return }
        let unpacked = url.appendingPathExtension("unpacked")
        let start = Date()
        do {
            try await Task.detached(priority: .userInitiated) {
                try StemsPack.unpack(url, to: unpacked)
                try FileManager.default.removeItem(at: url)
                try FileManager.default.moveItem(at: unpacked, to: url)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: unpacked)
            throw error
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        speeds.addPacked(bytes: bytes, of: size)
        defaults.set(try? JSONEncoder().encode(speeds), forKey: "macSpeeds")
        log.info("stems: unpacked \(bytes / 1_000_000) MB into \(size / 1_000_000) MB in \(Date().timeIntervalSince(start), format: .fixed(precision: 2)) s")
    }

    struct WorkCandidate {
        var mac: MacInfo
        var entry: MacWire.LibrarySong?
        /// The content hash of the iPhone's file, which names the song for a Mac that has to receive it.
        var hash: String?
        var planner: WorkPlanner.Mac
    }

    /// The Macs that can transcribe the song's notes, time its lyrics or write them now: answering at their last address
    /// within `freshness`, with the model for the work, and with the song's stems or the model that separates them.
    func workCandidates(for song: Song, hash: String?, kind: WorkPlanner.Kind) -> [WorkCandidate] {
        macs.compactMap { mac in
            guard let route = answers(mac), let compute = computes[mac.id] else { return nil }
            let model = switch kind {
            case .notes: compute.notesModel
            case .lyrics: compute.lyricsModel
            case .write: compute.whisper
            }
            guard model == true else { return nil }
            let entry = libraryEntry(of: song, on: mac.id, hash: hash)
            let hasStems = entry?.stems ?? false
            guard hasStems || compute.stemsModel == true else { return nil }
            let sent = hash.map { sentForStems.contains("\(mac.id)|\($0)") } ?? false
            let startup = compute.warm == true ? StemsPlanner.macOverhead : StemsPlanner.macOverhead + (compute.startup ?? StemsPlanner.defaultMacColdStartup)
            let speed = switch kind {
            case .notes: compute.notes ?? WorkPlanner.defaultMacNotesSpeed
            case .lyrics: compute.lyrics ?? WorkPlanner.defaultMacLyricsSpeed
            case .write: compute.writing ?? WorkPlanner.defaultMacWriteSpeed
            }
            let planner = WorkPlanner.Mac(id: mac.id, speed: speed, stemsSpeed: compute.stems ?? StemsPlanner.defaultMacSpeed, startup: startup,
                                          busy: compute.busy, working: compute.working ?? false, hasStems: hasStems, hasSong: entry != nil || sent,
                                          download: speeds.bytesPerSecond(local: route.local), upload: speeds.uploadBytesPerSecond(local: route.local),
                                          latency: TransferSpeeds.latency)
            return WorkCandidate(mac: mac, entry: entry, hash: hash, planner: planner)
        }
    }

    enum WorkStep: Sendable {
        case upload, separation, work, download
    }

    /// Has a Mac transcribe notes (`/api/notes`), or time or write lyrics (`/api/lyrics`) for a song, and gives the
    /// result as JSON. A song that the Mac doesn't have is sent from `file` first. The Mac's job is stopped when the task is
    /// cancelled, and given up when it doesn't move for `stall` seconds, or for `quiet` seconds in a step without
    /// progress, such as the lyrics fit, and in a step that hasn't moved yet, such as a separation while the model loads.
    func work(_ path: String, _ body: [String: Any], with candidate: WorkCandidate, file: URL?, stall: TimeInterval = 30, quiet: TimeInterval = 60,
              progress: @escaping @MainActor (WorkStep, Double) -> Void) async throws -> Data {
        let mac = candidate.mac
        let started = try await startJob(path, body, entry: candidate.entry, hash: candidate.hash, file: file, mac: mac) { value in
            Task { @MainActor in progress(.upload, value) }
        }
        let job = try await watch(started, mac: mac, stall: stall, quiet: quiet) { job in
            // The Mac separates the song first when it has no stems for it.
            if job.step?.hasPrefix("Separating") == true { progress(.separation, job.progress ?? 0) } else { progress(.work, job.progress ?? 0) }
        }
        guard let result = job.file else { throw Failure.mac("The Mac has no result") }
        let (data, _) = try await call(result, mac: mac, timeout: 30)
        progress(.download, 1)
        return data
    }

    /// Starts a job for a song on a Mac: by its id on that Mac, or by the hash of the iPhone's file, which is sent
    /// first when the Mac doesn't have it.
    private func startJob(_ path: String, _ body: [String: Any], entry: MacWire.LibrarySong?, hash: String?, file: URL?, mac: MacInfo,
                          uploading: @escaping @Sendable (Double) -> Void) async throws -> MacWire.Job {
        var body = body
        if let entry {
            body["song"] = entry.id
            return try await post(path, body, mac: mac)
        }
        guard let hash else { throw Failure.notAMacSong }
        body["hash"] = hash
        do {
            return try await post(path, body, mac: mac)
        } catch Failure.mac("Send the song") {
            // Sending the song starts its separation, which a notes or lyrics job then joins.
            guard let file else { throw Failure.mac("Send the song") }
            let separation = try await sendForStems(file, hash: hash, mac: mac, progress: uploading)
            return path == "/api/separate" ? separation : try await post(path, body, mac: mac)
        }
    }

    /// Asks how a Mac's job goes until it's done, and stops the job when the task is cancelled or the job stops moving.
    private func watch(_ started: MacWire.Job, mac: MacInfo, stall: TimeInterval, quiet: TimeInterval = 0,
                       progress: @MainActor (MacWire.Job) -> Void) async throws -> MacWire.Job {
        var job = started
        if let error = job.error { throw Failure.mac(error) }
        guard let id = job.job else { throw Failure.mac("The Mac didn't start the job") }
        progress(job)
        do {
            var moved = (step: job.step, value: job.progress ?? 0, at: Date())
            var missed = 0
            while !job.done {
                try await Task.sleep(for: .seconds(StemsPlanner.poll))
                do {
                    job = try await get("/api/job/\(id)", mac: mac)
                    missed = 0
                } catch where missed < 3 && Self.dropped(error) {
                    // A question cut off while iOS suspended the app in the background: the job went on on the Mac.
                    missed += 1
                    log.info("job \(id, privacy: .public) on \(mac.name, privacy: .public): no answer (\(String(describing: error), privacy: .public)), asking again")
                    moved.at = Date()
                    continue
                }
                let value = job.progress ?? 0
                if job.step != moved.step || value > moved.value + 0.0001 {
                    moved = (job.step, value, Date())
                } else if Date().timeIntervalSince(moved.at) > (job.progress == nil || value == 0 ? max(stall, quiet) : stall) {
                    throw Failure.mac("The Mac's job stopped moving")
                }
                progress(job)
            }
        } catch {
            Task { _ = try? await call("/api/cancel/\(id)", method: "POST", mac: mac) }
            throw error
        }
        if let error = job.error { throw Failure.mac(error) }
        return job
    }

    /// Sends a song of the iPhone to a Mac that separates it, which keeps it apart from its folders.
    private func sendForStems(_ file: URL, hash: String, mac: MacInfo, progress: @escaping @Sendable (Double) -> Void) async throws -> MacWire.Job {
        let name = file.lastPathComponent
        let (result, route) = try await transfer(mac) { [self] route in
            var request = makeRequest("/api/separate/upload", method: "PUT", mac: mac, route: route)
            request.setValue(hash, forHTTPHeaderField: "X-Content-Hash")
            request.setValue(name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "song", forHTTPHeaderField: "X-File-Name")
            return try await MacTransfer.upload(request, from: file, progress: progress)
        }
        speeds.addUpload(bytes: result.bytes, seconds: result.seconds, local: route.local)
        defaults.set(try? JSONEncoder().encode(speeds), forKey: "macSpeeds")
        sentForStems = Array((sentForStems.filter { $0 != "\(mac.id)|\(hash)" } + ["\(mac.id)|\(hash)"]).suffix(200))
        defaults.set(sentForStems, forKey: "macSentForStems")
        return try JSONDecoder().decode(MacWire.Job.self, from: result.body)
    }

    // MARK: Instruments of a recording

    func instrumentsMac() -> MacInfo? {
        let ready = macs.filter { answers($0) != nil && computes[$0.id]?.instruments == true }
        // A Mac that separates for another device now is the last choice.
        return ready.min { a, b in
            let (ca, cb) = (computes[a.id], computes[b.id])
            if ca?.busy != cb?.busy { return cb?.busy == true }
            return (ca?.stems ?? 0) > (cb?.stems ?? 0)
        }
    }

    func instruments(_ file: URL, window: Double, on mac: MacInfo, progress: @escaping @MainActor (Double) -> Void) async throws -> [[Float]] {
        guard let hash = await Task.detached(priority: .userInitiated, operation: { ContentHash.of(file) }).value else {
            throw Failure.mac("The windows couldn't be read")
        }
        // The Mac keeps the file without separating it whole, and the job separates it window by window.
        let (result, route) = try await transfer(mac) { [self] route in
            var request = makeRequest("/api/separate/upload", method: "PUT", mac: mac, route: route)
            request.setValue(hash, forHTTPHeaderField: "X-Content-Hash")
            request.setValue("windows.m4a", forHTTPHeaderField: "X-File-Name")
            request.setValue("instruments", forHTTPHeaderField: "X-Muskey-Keep")
            return try await MacTransfer.upload(request, from: file) { fraction in
                Task { @MainActor in progress(fraction * 0.2) }
            }
        }
        speeds.addUpload(bytes: result.bytes, seconds: result.seconds, local: route.local)
        defaults.set(try? JSONEncoder().encode(speeds), forKey: "macSpeeds")
        let started: MacWire.Job = try await post("/api/instruments", ["hash": hash, "window": window], mac: mac)
        // The first window waits for the models to load.
        let job = try await watch(started, mac: mac, stall: 60, quiet: 120) { job in progress(0.2 + 0.8 * (job.progress ?? 0)) }
        guard let output = job.file else { throw Failure.mac("The Mac has no result") }
        let (data, _) = try await call(output, mac: mac, timeout: 30)
        return try JSONDecoder().decode(MacWire.InstrumentLevels.self, from: data).levels
    }

    func keep(_ song: Song) async throws {
        if cache.file(for: song, touch: false) == nil { _ = try await copy(song) { _ in } }
        try cache.keep(song)
        onChange?()
    }

    // MARK: Playing on the Mac

    /// Plays a song of the Mac's folders on the Mac (or follows what the Mac plays now, for a song of another app), and
    /// gives the stream of the Mac's sound.
    func stream(_ song: Song) async throws -> (url: URL, headers: [String: String]) {
        guard let mac = mac(song.macID) else { throw Failure.notAMacSong }
        var expected: String?
        if case .mac = song.source {
            guard let entry = await entry(of: song) else { throw Failure.gone }
            expected = entry.id
            // The iPhone sets the key, tempo and instruments of the song, so the Mac's kept ones leave it alone.
            let job: MacWire.Job = try await post("/api/play", ["song": entry.id, "ownChanges": true], mac: mac)
            if let error = job.error { throw Failure.mac(error) }
            try await waitForSong(entry.id, job: job.job, mac: mac)
        } else {
            let state: MacWire.State = try await get("/api/state", mac: mac)
            take(state)
        }
        streaming = (mac, expected, expected == nil, false)
        startPolling()
        return try await listen(mac)
    }

    /// The stream of what the Mac plays: AAC in ADTS frames, endless. Opening it mutes the Mac's speakers.
    func listen(_ mac: MacInfo? = nil) async throws -> (url: URL, headers: [String: String]) {
        guard let mac = mac ?? streaming?.mac ?? current else { throw Failure.noMac }
        let route = try await route(for: mac)
        let url = makeRequest("/api/stream", query: [URLQueryItem(name: "format", value: "aac"), URLQueryItem(name: "client", value: clientID)],
                          mac: mac, route: route).url!
        return (url, [Self.keyHeader: mac.key])
    }

    /// The play job ends only once the Mac knows the key, which can take a listen, so the stream starts as soon as the
    /// Mac plays the song.
    private func waitForSong(_ id: String, job: String?, mac: MacInfo) async throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let state: MacWire.State = try await get("/api/state", mac: mac)
            if state.song == id {
                take(state)
                return
            }
            if let job {
                let status: MacWire.Job = try await get("/api/job/\(job)", mac: mac)
                if let error = status.error { throw Failure.mac(error) }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw Failure.mac("The Mac didn't start the song")
    }

    private func take(_ state: MacWire.State) {
        // The key only once the Mac plays the song that the iPhone streams and has stopped listening, since it names the
        // last song's key for a moment after a change.
        let key = streaming?.song != nil && state.song == streaming?.song && state.listening == false ? state.key : nil
        playback = MacPlayback(song: state.song, title: state.title, playing: state.playing, position: state.position, duration: state.duration,
                               speed: state.speed, shift: state.shift, separating: state.separating, key: key, wave: state.wave, at: Date())
        if let volumes = state.stemVolumes {
            sentVolumes = Dictionary(uniqueKeysWithValues: Stem.live.map { ($0, Float(volumes[$0.name.lowercased()] ?? 1)) })
        }
        if var current = streaming, let expected = current.song {
            if state.song == expected { current.seen = true }
            streaming = current
        }
    }

    /// Asks the Mac every second what it plays. A Mac that stops answering while the song streams ends the stream: the
    /// player plays the copy if it arrived, or stops with Not reachable. The short timeout and the probe after it find
    /// that out within 7 seconds on the same network and 12 from afar, where the stream itself would only stall.
    private func startPolling() {
        poller?.cancel()
        poller = Task {
            while !Task.isCancelled, let mac = streaming?.mac {
                do {
                    let state: MacWire.State = try await get("/api/state", mac: mac, timeout: 4)
                    if !Task.isCancelled { take(state) }
                } catch {
                    if !Task.isCancelled, streaming?.mac.id == mac.id, statuses[mac.id] == .unreachable || statuses[mac.id] == .refused {
                        AppModel.shared?.macStreamLost()
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// True once, when the song that streams ended on the Mac or the Mac moved on to another song.
    func streamEnded() -> Bool {
        guard var current = streaming, !current.ended, let playback else { return false }
        let moved = current.seen && current.song != nil && playback.song != current.song
        let finished = !playback.playing && (playback.duration ?? 0) > 1 && (playback.position ?? 0) >= (playback.duration ?? 0) - 0.5
        guard moved || finished && current.seen else { return false }
        current.ended = true
        streaming = current
        return true
    }

    /// Stops following the Mac: pauses the song there when asked, and closes this phone's stream, which unmutes the
    /// Mac's speakers.
    func endStream(pause: Bool) {
        guard let mac = streaming?.mac else { return }
        streaming = nil
        poller?.cancel()
        poller = nil
        liveTask?.cancel()
        liveTask = nil
        pendingLive = (nil, nil)
        playback = nil
        // The Mac's answers aren't waited for: a Mac that went away would hold up the song that the iPhone plays next.
        Task {
            if pause { _ = try? await post("/api/transport", ["action": "pause"], mac: mac) }
            await leave(mac)
        }
    }

    /// Closes this phone's stream, so the Mac plays aloud again.
    func leave(_ mac: MacInfo? = nil) async {
        guard let mac = mac ?? streaming?.mac ?? current else { return }
        _ = try? await post("/api/leave", ["client": clientID], mac: mac)
    }

    /// The bars of the song that streams, from the levels that the Mac keeps of it, once the Mac plays that song. Nil
    /// while the Mac has no levels, or still has those of the song before.
    func streamWaveform() async -> [Float]? {
        guard let current = streaming, current.seen, playback?.song == current.song || current.song == nil,
              let wave: MacWire.Wave = try? await get("/api/waveform", mac: current.mac, timeout: 8),
              streaming?.mac.id == current.mac.id
        else { return nil }
        // Levels of another length belong to the song that played before.
        if let duration = playback?.duration, duration > 0, abs(wave.duration - duration) > max(2, duration * 0.02) { return nil }
        return await Task.detached { wave.bars() }.value
    }

    /// The bars of a song of the Mac's folders that plays somewhere else, such as on an Apple TV, read from its file.
    func libraryWaveform(_ entry: String, mac: MacInfo, duration: Double?) async -> [Float]? {
        guard let wave: MacWire.Wave = try? await get("/api/waveform", query: [URLQueryItem(name: "song", value: entry)], mac: mac, timeout: 15)
        else { return nil }
        // A file that changed on the Mac since the song was handed over has another length.
        if let duration, duration > 0, abs(wave.duration - duration) > max(2, duration * 0.02) { return nil }
        return await Task.detached { wave.bars() }.value
    }

    func send(_ command: RemoteCommand) async {
        guard let mac = streaming?.mac ?? current else { return }
        switch command {
        case .play:
            moved(playing: true)
            _ = try? await post("/api/transport", ["action": "play"], mac: mac)
        case .pause:
            moved(playing: false)
            _ = try? await post("/api/transport", ["action": "pause"], mac: mac)
        case .fromTheStart:
            moved(to: 0)
            _ = try? await post("/api/transport", ["action": "start"], mac: mac)
        case let .seek(seconds):
            moved(to: seconds)
            _ = try? await post("/api/transport", ["action": "seek", "seconds": max(0, seconds)], mac: mac)
        case let .semitones(value):
            pendingLive.key = value
            sendLiveSoon(mac)
        case let .speed(value):
            pendingLive.speed = value
            sendLiveSoon(mac)
        case let .volumes(volumes):
            for stem in Stem.live {
                let volume = volumes[stem] ?? 1
                guard abs(volume - (sentVolumes[stem] ?? 1)) > 0.001 else { continue }
                sentVolumes[stem] = volume
                _ = try? await post("/api/volume", ["stem": stem.name.lowercased(), "volume": Double((volume * 100).rounded() / 100)], mac: mac)
            }
        case let .loop(range):
            let body: [String: Any] = range.map { ["action": "set", "start": $0.lowerBound, "end": $0.upperBound] } ?? ["action": "clear"]
            _ = try? await post("/api/loop", body, mac: mac)
        }
    }

    /// A drag of the key or tempo control sends many values: only the last one in a quarter second goes to the Mac.
    private func sendLiveSoon(_ mac: MacInfo) {
        guard liveTask == nil else { return }
        liveTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            let live = pendingLive
            pendingLive = (nil, nil)
            liveTask = nil
            guard !Task.isCancelled else { return }
            var body: [String: Any] = [:]
            if let key = live.key { body["key"] = key > 0 ? "+\(key)" : "\(key)" }
            if let speed = live.speed { body["speed"] = (speed * 100).rounded() / 100 }
            guard !body.isEmpty else { return }
            _ = try? await post("/api/live", body, mac: mac)
        }
    }

    /// Moves the playback ahead of the Mac's next answer, so the time on screen doesn't jump back.
    private func moved(to seconds: TimeInterval? = nil, playing: Bool? = nil) {
        guard var current = playback else { return }
        if let seconds {
            current.position = seconds
        } else {
            current.position = current.heard(output: nil)
        }
        if let playing { current.playing = playing }
        current.at = Date()
        playback = current
    }

    /// The song that the Mac plays from another app, which can only stream.
    func nowPlaying() async -> Song? {
        guard let mac = current, let state: MacWire.State = try? await get("/api/state", mac: mac) else { return nil }
        // A song of the Mac's folders is in the library already.
        guard state.song == nil, let title = state.title, !title.isEmpty else { return nil }
        let app = state.app ?? state.sourceApp ?? mac.name
        return Song(id: "stream:\(mac.id):\(app):\(title)", source: .macStream(macID: mac.id), title: title, artist: state.artist ?? app, album: app,
                    trackNumber: 0, discNumber: 1, duration: state.duration ?? 0, size: 0, key: state.key, bpm: state.bpm)
    }

    // MARK: Links

    /// Reads a link on the Mac. yt-dlp reads a long playlist page by page, which takes longer than the usual 20 seconds
    /// that a request waits, and the Mac ends it after 40.
    func linkDetails(_ link: URL) async throws -> MacWire.LinkDetails {
        guard let mac = current else { throw Failure.noMac }
        let (data, _) = try await call("/api/link", method: "POST", json: ["link": link.absoluteString], mac: mac, timeout: 50)
        let answer = try JSONDecoder().decode(MacWire.LinkAnswer.self, from: data)
        if let details = answer.details { return details }
        #if !APPSTORE
            if answer.needs == "yt-dlp" { throw Failure.needsDownloader }
        #endif
        throw Failure.mac(answer.error ?? "The Mac couldn't read the link")
    }

    /// Asks the Mac why songs of a list can't be played. The Mac reads each one alone, 8 at once for up to 20 seconds
    /// each, so a long list takes longer than the usual wait.
    func linkReasons(_ links: [String]) async throws -> [UnavailableGroup] {
        guard let mac = current else { throw Failure.noMac }
        let (data, _) = try await call("/api/linkreasons", method: "POST", json: ["links": links], mac: mac, timeout: 150)
        let answer = try JSONDecoder().decode(UnavailableAnswer.self, from: data)
        if let groups = answer.groups { return groups }
        #if !APPSTORE
            if answer.needs == "yt-dlp" { throw Failure.needsDownloader }
        #endif
        throw Failure.mac(answer.error ?? "The Mac couldn't ask about the songs")
    }

    func download(link: URL, names: MacWire.LinkNames?, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let mac = current else { throw Failure.noMac }
        var body: [String: Any] = ["link": link.absoluteString, "mode": "file"]
        if let names {
            body["title"] = names.title
            body["artist"] = names.artist
            body["album"] = names.album
            body["cover"] = names.cover
            body["source"] = names.source
            body["albumSource"] = names.albumSource
        }
        var job: MacWire.Job = try await post("/api/open", body, mac: mac)
        guard let id = job.job else { throw Failure.mac(job.error ?? "The Mac couldn't download the link") }
        progress(0)
        let deadline = Date().addingTimeInterval(15 * 60)
        do {
            while !job.done {
                guard Date() < deadline else { throw Failure.mac("The download took too long") }
                try await Task.sleep(for: .milliseconds(500))
                job = try await get("/api/job/\(id)", mac: mac)
                if let value = job.progress { progress(min(1, value) * 0.8) }
            }
        } catch {
            // The ✕ of the download, or a download that took too long: the Mac stops it and deletes its part.
            Task { _ = try? await call("/api/cancel/\(id)", method: "POST", mac: mac) }
            throw error
        }
        if let error = job.error { throw Failure.mac(error) }
        guard let file = job.file else { throw Failure.mac("The Mac couldn't download the link") }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("link-\(UUID().uuidString)")
        let (result, _) = try await transfer(mac) { [self] route in
            try await MacTransfer.download(makeRequest(file, mac: mac, route: route), to: temporary) { p in progress(0.8 + p * 0.2) }
        }
        var name = Self.fileName(result.response) ?? (link.lastPathComponent.isEmpty ? "Song.m4a" : link.lastPathComponent)
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if name.hasPrefix(".") { name = "Song" + name }
        let target = Self.unique(Library.folder.appendingPathComponent(name))
        try FileManager.default.moveItem(at: temporary, to: target)
        await AppModel.shared?.library.scanLocal()
        progress(1)
        return target
    }

    /// The name in `Content-Disposition: inline; filename*=UTF-8''Song%20Name.m4a`.
    nonisolated static func fileName(_ response: HTTPURLResponse) -> String? {
        guard let header = response.value(forHTTPHeaderField: "Content-Disposition") else { return nil }
        for part in header.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if part.lowercased().hasPrefix("filename*=") {
                let value = part.dropFirst("filename*=".count)
                let encoded = value.range(of: "''").map { String(value[$0.upperBound...]) } ?? String(value)
                if let name = encoded.removingPercentEncoding, !name.isEmpty { return name }
            } else if part.lowercased().hasPrefix("filename=") {
                let name = part.dropFirst("filename=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if !name.isEmpty { return name }
            }
        }
        return nil
    }

    /// `Song.m4a`, or `Song 2.m4a` when that is taken.
    nonisolated static func unique(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var number = 2
        while true {
            let candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    /// Asks the Mac about the album every second while it adds it, which takes minutes for a long one. Once it is
    /// added, the folder sync brings its songs over.
    func addAlbum(link: URL, progress: @escaping @Sendable (AlbumStatus) -> Void) async throws -> AlbumStatus {
        guard let mac = current else { throw Failure.noMac }
        let status: AlbumStatus = try await post("/api/album", ["link": link.absoluteString], mac: mac)
        progress(status)
        return try await watchAlbum(status, progress: progress)
    }

    /// Keep or Delete of an album that the Mac adds: the Mac stops it, and keeps the songs that finished or deletes
    /// every song of it. `watchAlbum` gets the status that says which, once the Mac ended it.
    func endAlbum(_ id: String, keep: Bool) async throws {
        guard let mac = current else { throw Failure.noMac }
        let _: AlbumStatus = try await post("/api/album/\(id)", ["end": keep ? "keep" : "delete"], mac: mac)
    }

    /// Follows an album that the Mac adds, also one that it started before the app was quit. The Mac goes on adding it
    /// while the iPhone is away, so a Mac that stops answering is asked again for a minute before the album counts as
    /// stopped. A Mac that doesn't know the album anymore was restarted, and it throws `gone`.
    func watchAlbum(_ started: AlbumStatus, progress: @escaping @Sendable (AlbumStatus) -> Void) async throws -> AlbumStatus {
        guard let mac = current else { throw Failure.noMac }
        var status = started
        let deadline = Date().addingTimeInterval(2 * 60 * 60)
        var lost: Date?
        while !status.done {
            guard Date() < deadline else { throw Failure.mac("Adding the album took too long") }
            try await Task.sleep(for: .seconds(lost == nil ? 1 : 5))
            do {
                status = try await get("/api/album/\(status.id)", mac: mac, asks: lost != nil)
                lost = nil
                progress(status)
            } catch Failure.mac {
                throw Failure.gone
            } catch let error as Failure where error == .refused {
                throw error
            } catch {
                try Task.checkCancellation()
                let since = lost ?? Date()
                lost = since
                if Date().timeIntervalSince(since) > 60 { throw error }
            }
        }
        if status.synced, status.added > 0 { try? await sync() }
        return status
    }

    // MARK: Synced playlist albums

    /// The Mac whose Synced folder holds the synced playlist albums, whose folders are paths inside that folder: the
    /// Mac that the folder syncs with, or on an iPhone that never synced, the one that is browsed.
    private var playlistMac: MacInfo? { syncMac ?? (syncMacID == nil ? current : nil) }

    func playlists(asks: Bool) async throws -> PlaylistSyncList {
        guard let mac = playlistMac else { throw Failure.noMac }
        return try await get("/api/playlists", mac: mac, asks: asks)
    }

    func changePlaylists(_ request: PlaylistSyncRequest, asks: Bool) async throws -> PlaylistSyncList {
        guard let mac = playlistMac else { throw Failure.noMac }
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any] ?? [:]
        let (data, _) = try await call("/api/playlists", method: "POST", json: body, mac: mac, asks: asks)
        return try JSONDecoder().decode(PlaylistSyncList.self, from: data)
    }

    // MARK: Lyrics timing

    func keep(_ timing: LyricsTiming, of song: Song) async throws {
        guard let id = song.macID, let mac = mac(id: id), let entry = libraryEntry(of: song, on: id, hash: nil) else { throw Failure.noMac }
        try await post("/api/lyrics/timing", ["song": entry.id, "timing": timing.text], mac: mac)
    }

    // MARK: Shelves and hidden albums

    func exchangeShelves(_ marks: ShelfMarks) async throws -> ShelfMarks {
        guard let mac = current else { throw Failure.noMac }
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(marks)) as? [String: Any] ?? [:]
        let (data, _) = try await call("/api/shelves", method: "POST", json: body, mac: mac)
        return try JSONDecoder().decode(ShelfMarks.self, from: data)
    }

    // MARK: Folder sync

    var syncing: Bool { syncTask != nil }

    /// A person asked for the sync that runs (Sync in Settings, an answer to a stopped sync, a Replace), so its
    /// failure shows on the songs face even when it was small.
    private var syncManual = false
    /// iOS took back the time of a sync that ran in the background, which goes on once the app is open again.
    private var syncCutShort = false

    func sync(manual: Bool) async throws {
        // Only a device that chose a Mac to sync with syncs on its own.
        guard manual || syncMacID != nil else { return }
        if manual { SyncActivity.shared.resume() } else if SyncActivity.shared.paused != nil { return }
        if manual { syncManual = true }
        if let syncTask { return try await syncTask.value }
        let task = Task {
            // A share of the folder's copies replaces files, so it ends before the sync lists the folder.
            await CopySharing.syncStarted()
            do {
                try await runSync()
                SyncActivity.shared.end(Task.isCancelled ? CancellationError() : nil, manual: syncManual)
            } catch {
                SyncActivity.shared.end(Task.isCancelled ? CancellationError() : error, manual: syncManual)
                throw error
            }
        }
        syncTask = task
        // The Sync button in Settings turns while any sync runs.
        onChange?()
        defer {
            syncTask = nil
            syncManual = false
            onChange?()
            // The songs that the sync brought may be copies of songs that the iPhone has.
            CopySharing.syncEnded(root: Library.folder)
        }
        try await task.value
    }

    func forgetSync() async {
        setSyncMac(nil)
        if let running = syncTask {
            stopSync()
            _ = try? await running.value
        }
        try? FileManager.default.removeItem(at: SyncState.url)
        try? FileManager.default.removeItem(at: SyncJournal.url)
        SyncJournal.forgetRemovals()
        log.info("sync: forgotten before the library was deleted")
        onChange?()
    }

    /// Stops the sync that runs, from the songs face's pill. The file that is being copied is left out, the files
    /// copied before it stay, and the next sync goes on from there. A Replace stays picked and runs with the next sync.
    func stopSync() {
        guard let syncTask else { return }
        log.info("sync: stopped")
        syncTask.cancel()
        SyncActivity.shared.stop()
    }

    /// iOS took back the background time of a large sync, or it was stopped from the Lock Screen.
    private func expireSync() {
        syncCutShort = true
        stopSync()
    }

    /// Whether the iPhone never synced with `mac`, for the first sync's pill.
    private static func neverSynced(with mac: MacInfo, state: SyncState) -> Bool {
        let prefix = mac.id + "/"
        return !state.lastSync.keys.contains { $0.hasPrefix(prefix) } && !state.bases.contains { $0.key.hasPrefix(prefix) && !$0.value.isEmpty }
    }

    /// A sync that stopped before removing many files, until Delete Files or Keep Files answers it, or another sync
    /// runs without removing that many.
    private var stoppedSync: SyncStop?
    /// The name of the Mac that the stopped sync ran with.
    private(set) var syncStopMac: String?
    /// The stop whose reminder was put away, which shows again only for other files.
    private var dismissedSync: SyncStop?
    /// The answer that the next sync runs with.
    private var syncAnswer: SyncAnswer?

    var syncStop: SyncStop? { stoppedSync == dismissedSync ? nil : stoppedSync }

    func answerSyncStop(remove: Bool) async throws {
        guard let stop = stoppedSync else { return }
        syncAnswer = remove ? .remove(stop) : .keep(stop)
        try await sync(manual: true)
        // A sync that was already running when the answer came didn't take it.
        if syncAnswer != nil { try await sync(manual: true) }
    }

    func dismissSyncStop() {
        dismissedSync = stoppedSync
        onChange?()
    }

    private func runSync() async throws {
        if let replace = syncReplace { return try await runReplace(replace) }
        var state = SyncState.load()
        // An iPhone that never synced syncs with the Mac that is browsed, which keeps the sync from then on.
        let first = syncMacID == nil && !syncDeclined && state.bases.isEmpty ? current : nil
        guard let picked = syncMac ?? first else { throw macs.isEmpty ? Failure.noMac : Failure.noSyncMac }
        let mac = await answeringMac(for: picked), standIn = mac.id != picked.id
        // Another choice made while the Macs were asked has a sync of its own.
        guard syncReplace == nil, !Task.isCancelled, first == nil ? syncMacID == picked.id : syncMacID == nil && !syncDeclined else {
            throw CancellationError()
        }
        // A sync stopped while a share of the copies ended doesn't show.
        try Task.checkCancellation()
        let answer = syncAnswer
        syncAnswer = nil
        SyncActivity.shared.begin(mac: mac.name, first: Self.neverSynced(with: mac, state: state)) { [weak self] in self?.expireSync() }
        let report: SyncReport
        do {
            report = try await SyncRun.run(root: Library.folder, remote: SyncRequests(link: self, mac: mac), state: &state, macID: mac.id,
                                           macName: mac.name, answer: answer, alike: syncAlike, standsInFor: standIn ? picked.id : nil,
                                           progress: { SyncActivity.shared.update($0) })
        } catch SyncFailure.otherLibrary {
            log.notice("sync: a Mac with the library's id holds other songs, and doesn't stand in")
            if state.currentKey(of: picked.id) != nil { otherLibraries[mac.id] = Date() }
            throw Failure.unreachable(picked.name)
        } catch Failure.mac(let text) where standIn && text.hasPrefix("No synced folder") {
            syncLibraries[mac.id] = nil
            rememberLibraries()
            throw Failure.unreachable(picked.name)
        } catch Failure.mac(let text) where text.hasPrefix("No synced folder") {
            setHasSyncedFolder(false)
            AppModel.shared?.settings.syncedFolder = nil
            throw Failure.noSyncedFolder
        }
        if syncMacID == nil, !syncDeclined {
            syncMacID = mac.id
            defaults.set(mac.id, forKey: "macSync")
        }
        setHasSyncedFolder(true)
        // The folder's row in Settings names the picked Mac's folder.
        if !standIn, AppModel.shared?.settings.syncedFolder != report.folder { AppModel.shared?.settings.syncedFolder = report.folder }
        if let stop = report.stop {
            if stoppedSync != stop || syncStopMac != mac.name {
                stoppedSync = stop
                syncStopMac = mac.name
                onChange?()
            }
            throw SyncFailure.stopped
        }
        if stoppedSync != nil {
            stoppedSync = nil
            dismissedSync = nil
            onChange?()
        }
        state.save()
        takeLibraries(state)
        if !standIn { keepAlike(nil) }
        lastSync = Date()
        if !report.actions.isEmpty { await AppModel.shared?.library.scanLocal() }
        if let failure = report.failures.first { throw failure.error }
    }

    // MARK: Replace

    private func remember(_ hello: MacWire.Hello) {
        var changed = false
        if let kind = hello.kind, kinds[hello.id] != kind {
            kinds[hello.id] = kind
            defaults.set(kinds, forKey: "macKinds")
            changed = true
        }
        let folder = hello.syncFolder ?? ""
        if syncFolderNames[hello.id] != folder {
            syncFolderNames[hello.id] = folder
            defaults.set(syncFolderNames, forKey: "macSyncFolders")
            changed = true
        }
        if folder.isEmpty {
            if syncLibraries.removeValue(forKey: hello.id) != nil { rememberLibraries() }
        } else if let library = hello.syncLibrary, syncLibraries[hello.id] != library {
            syncLibraries[hello.id] = library
            rememberLibraries()
        }
        if changed { onChange?() }
    }

    func kind(of mac: MacInfo) -> MacKind? { kinds[mac.id].flatMap(MacKind.init) }

    func syncFolderName(of mac: MacInfo) -> String? { syncFolderNames[mac.id] }

    /// A person opened a folder in the picker, so a Mac that didn't answer the last probe is asked too.
    func folders(at path: String?, on mac: MacInfo) async throws -> MacWire.Folders {
        try await get("/api/sync/folders", query: path.map { [URLQueryItem(name: "path", value: $0)] } ?? [], mac: mac, timeout: 15, asks: true)
    }

    private func keepReplace(_ replace: SyncReplace?) {
        syncReplace = replace
        if let replace {
            defaults.set(try? JSONEncoder().encode(replace), forKey: "syncReplace")
        } else {
            defaults.removeObject(forKey: "syncReplace")
        }
    }

    /// One of the Replace choices of Settings > Synced folder, after another folder or another Mac was picked. The
    /// Replace is kept before anything is asked of the Mac, so a sync that starts meanwhile can't merge the folders.
    func replaceSync(with mac: MacInfo, folder: String?, from source: SyncSource, backup: Bool) {
        keepReplace(SyncReplace(macID: mac.id, folder: folder, source: source, backup: backup))
        syncReplaceFailure = nil
        // A sync or an earlier Replace that is running stops at its next file.
        syncTask?.cancel()
        if syncMacID != mac.id {
            syncMacID = mac.id
            defaults.set(mac.id, forKey: "macSync")
        }
        stoppedSync = nil
        dismissedSync = nil
        syncAnswer = nil
        setHasSyncedFolder(false)
        AppModel.shared?.settings.syncedFolder = nil
        onChange?()
        let running = syncTask
        Task {
            _ = try? await running?.value
            try? await sync(manual: true)
            onChange?()
        }
    }

    func retrySyncReplace() {
        guard syncReplace != nil else { return }
        syncReplaceFailure = nil
        onChange?()
        Task {
            try? await sync(manual: true)
            onChange?()
        }
    }

    func dismissSyncReplaceFailure() {
        syncReplaceFailure = nil
        onChange?()
    }

    /// Runs the Replace: the Mac takes the picked folder, the side that gets replaced is backed up when that was
    /// picked, and then `SyncRun` copies and removes files until both sides match the source. Each step that is done
    /// is kept, so a Replace that is cut short goes on from there, and the Replace is dropped only once a run of it
    /// finishes without a failure.
    private func runReplace(_ picked: SyncReplace) async throws {
        guard let mac = macs.first(where: { $0.id == picked.macID }) else {
            keepReplace(nil)
            throw Failure.noSyncMac
        }
        try Task.checkCancellation()
        // The steps before the files (the folder, the backup) show as a sync that compares the folders.
        SyncActivity.shared.begin(mac: mac.name, first: Self.neverSynced(with: mac, state: SyncState.load())) { [weak self] in self?.expireSync() }
        var replace = picked
        var failure = SyncReplaceFailure.failed
        // Each step is kept only while no other choice took this one's place, and a run whose choice was replaced
        // stops before its next step.
        func advance(_ next: SyncReplace) throws {
            guard syncReplace == replace else { throw CancellationError() }
            replace = next
            keepReplace(next)
        }
        do {
            if let folder = replace.folder, !replace.folderSet {
                let set: MacWire.SyncFolderSet = try await post("/api/sync/folder", ["path": folder], mac: mac, asks: true)
                var next = replace
                next.folderSet = true
                try advance(next)
                syncFolderNames[mac.id] = set.name
                // The next hello or sync names the library of the new folder.
                syncLibraries[mac.id] = nil
                rememberLibraries()
                defaults.set(syncFolderNames, forKey: "macSyncFolders")
            }
            var state = SyncState.load()
            if replace.backup, !replace.backedUp {
                failure = .backup
                switch replace.source {
                case .mac:
                    let root = Library.folder, known = state.lastLocal
                    try await Task.detached(priority: .userInitiated) {
                        guard let scan = LocalFolder.scan(root, known: known) else { throw SyncFailure.unreadable }
                        _ = try LocalFolder.backup(scan.files, from: root)
                    }.value
                case .iPhone:
                    // A copy of a large folder can take a while on a disk that can't clone files.
                    _ = try await call("/api/sync/backup", method: "POST", json: [:], mac: mac, timeout: 600, asks: true)
                }
                var next = replace
                next.backedUp = true
                try advance(next)
                failure = .failed
            }
            try advance(replace)
            let answer = syncAnswer
            syncAnswer = nil
            let report = try await SyncRun.run(root: Library.folder, remote: SyncRequests(link: self, mac: mac), state: &state, macID: mac.id,
                                               macName: mac.name, answer: answer, replacing: replace.source,
                                               progress: { SyncActivity.shared.update($0) })
            setHasSyncedFolder(true)
            if AppModel.shared?.settings.syncedFolder != report.folder { AppModel.shared?.settings.syncedFolder = report.folder }
            if let stop = report.stop {
                if stoppedSync != stop {
                    stoppedSync = stop
                    syncStopMac = mac.name
                    onChange?()
                }
                throw SyncFailure.stopped
            }
            if stoppedSync != nil {
                stoppedSync = nil
                dismissedSync = nil
            }
            state.save()
            lastSync = Date()
            if !report.actions.isEmpty { await AppModel.shared?.library.scanLocal() }
            if let first = report.failures.first { throw first.error }
            log.info("sync: replaced the files of the \(replace.source == .mac ? "iPhone" : "Mac", privacy: .public)")
            if syncReplace == replace { keepReplace(nil) }
            onChange?()
        } catch SyncFailure.stopped {
            throw SyncFailure.stopped
        } catch {
            log.error("sync: the replace failed: \(error.localizedDescription, privacy: .public)")
            // Another choice made while this one ran takes its place, and this one's failure doesn't show on it. A Replace
            // that was stopped stays picked without a failure, and runs with the next sync.
            if syncReplace == replace, !(error is CancellationError), !Task.isCancelled {
                syncReplaceFailure = failure
                onChange?()
            }
            throw error
        }
    }

    /// The sync's requests to the Mac's Synced folder.
    private struct SyncRequests: SyncRemote {
        let link: MacLink
        let mac: MacInfo

        /// A header carries ASCII only, so every other byte of a path is percent-encoded.
        static let headerSafe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

        func list() async throws -> MacWire.SyncListing {
            // Nothing on screen waits for a sync, so it asks a Mac that didn't answer the last probe.
            try await link.get("/api/sync", mac: mac, asks: true)
        }

        /// Reports the part of a file that crossed the network to SyncActivity, at most once for each percent.
        private static func progress() -> @Sendable (Double) -> Void {
            let token = SyncActivity.shared.transferToken
            let gate = SyncProgressGate()
            return { fraction in
                guard gate.passes(fraction) else { return }
                Task { @MainActor in SyncActivity.shared.transferred(fraction, token: token) }
            }
        }

        func download(_ path: String, to destination: URL) async throws {
            let link = link, mac = mac, progress = Self.progress()
            _ = try await link.transfer(mac, asks: true) { route in
                try await MacTransfer.download(link.makeRequest("/api/sync/file", query: [URLQueryItem(name: "path", value: path)], mac: mac, route: route),
                                               to: destination, progress: progress)
            }
        }

        func upload(_ path: String, from file: URL, modified: Double, hash: String, replaces: String?, born: Double?) async throws {
            let link = link, mac = mac, progress = Self.progress()
            _ = try await link.transfer(mac, asks: true) { route in
                var request = link.makeRequest("/api/sync/file", method: "PUT", mac: mac, route: route)
                request.setValue(path.addingPercentEncoding(withAllowedCharacters: Self.headerSafe) ?? path, forHTTPHeaderField: "x-sync-path")
                request.setValue(String(modified), forHTTPHeaderField: "x-modified")
                request.setValue(hash, forHTTPHeaderField: "x-content-hash")
                request.setValue(replaces ?? "none", forHTTPHeaderField: "x-replaces")
                if let born { request.setValue(String(born), forHTTPHeaderField: "x-born") }
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                return try await MacTransfer.upload(request, from: file, progress: progress)
            }
        }

        func downloadTail(_ path: String, from offset: Int64, to destination: URL) async throws -> Bool {
            let link = link, mac = mac
            let (result, _) = try await link.transfer(mac, asks: true) { route in
                var request = link.makeRequest("/api/sync/file", query: [URLQueryItem(name: "path", value: path)], mac: mac, route: route)
                request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
                return try await MacTransfer.download(request, to: destination)
            }
            if result.response.statusCode == 200 { return false }
            // Another part of the file is of no use.
            guard result.response.statusCode == 206, result.response.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(offset)-") == true
            else { throw SyncFailure.incomplete }
            return true
        }

        func clone(_ path: String, modified: Double, hash: String, replaces: String?, born: Double?) async throws {
            var body = ["path": path, "hash": hash, "modified": String(modified), "replaces": replaces ?? "none"]
            if let born { body["born"] = String(born) }
            try await link.post("/api/sync/clone", body, mac: mac, asks: true)
        }

        func uploadTail(_ path: String, from file: URL, prefix: Int64, prefixHash: String, modified: Double, hash: String, replaces: String?, born: Double?) async throws {
            let tail = FileManager.default.temporaryDirectory.appendingPathComponent("sync-tail-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tail) }
            try FileClone.copyTail(of: file, from: prefix, to: tail)
            let link = link, mac = mac
            _ = try await link.transfer(mac, asks: true) { route in
                var request = link.makeRequest("/api/sync/file", method: "PUT", mac: mac, route: route)
                request.setValue(path.addingPercentEncoding(withAllowedCharacters: Self.headerSafe) ?? path, forHTTPHeaderField: "x-sync-path")
                request.setValue(String(modified), forHTTPHeaderField: "x-modified")
                request.setValue(hash, forHTTPHeaderField: "x-content-hash")
                request.setValue(replaces ?? "none", forHTTPHeaderField: "x-replaces")
                if let born { request.setValue(String(born), forHTTPHeaderField: "x-born") }
                request.setValue(String(prefix), forHTTPHeaderField: "x-prefix")
                request.setValue(prefixHash, forHTTPHeaderField: "x-prefix-hash")
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                return try await MacTransfer.upload(request, from: tail)
            }
        }

        func delete(_ path: String, hash: String) async throws {
            try await link.post("/api/sync/delete", ["path": path, "hash": hash], mac: mac, asks: true)
        }

        func move(_ path: String, to: String, hash: String) async throws {
            try await link.post("/api/sync/move", ["from": path, "to": to, "hash": hash], mac: mac, asks: true)
        }

        func moveAfterTagEdit(_ path: String, to: String, hash: String) async throws {
            try await link.post("/api/sync/move", ["from": path, "to": to, "hash": hash, "tags": "1"], mac: mac, asks: true)
        }
    }

    /// The Synced folder of `mac`, for the downloads that are sent there without a sync.
    func folderRequests(_ mac: MacInfo) -> SyncRemote { SyncRequests(link: self, mac: mac) }

    // MARK: Macs with one library

    /// The Macs that hold the library of the Mac picked for the sync, by their hellos and by the syncs so far.
    private func libraryMacs(of mac: MacInfo) -> [MacInfo] {
        guard let library = syncLibraries[mac.id] else { return [] }
        return macs.filter { $0.id != mac.id && syncLibraries[$0.id] == library && Date().timeIntervalSince(otherLibraries[$0.id] ?? .distantPast) > 3600 }
    }

    func sharesLibrary(_ mac: MacInfo, with other: MacInfo) -> Bool {
        syncLibraries[mac.id].map { $0 == syncLibraries[other.id] } ?? false
    }

    /// The picked Mac doesn't answer, and another Mac with the same library syncs in its place.
    var syncStandsIn: Bool {
        guard let mac = syncMac, statuses[mac.id] == .unreachable else { return false }
        return !libraryMacs(of: mac).isEmpty
    }

    /// The Mac that this sync runs with: the picked one while it answers, or else the first Mac with the same library that
    /// does. The picked one stays picked, and takes the sync back once it answers.
    private func answeringMac(for picked: MacInfo) async -> MacInfo {
        let others = libraryMacs(of: picked)
        guard !others.isEmpty else { return picked }
        // All are asked at once, so a Mac that is off holds the sync only as long as its own probe.
        let probes = others.map { ($0, startProbe($0)) }
        if await probe(picked) != nil { return macs.first { $0.id == picked.id } ?? picked }
        for (mac, probe) in probes where await probe.value != nil {
            log.info("sync: another Mac with the same library stands in")
            return macs.first { $0.id == mac.id } ?? mac
        }
        return picked
    }

    private func rememberLibraries() { defaults.set(syncLibraries, forKey: "macSyncLibraries") }

    /// What the sync found about the libraries of the paired Macs, also of one whose Muskey is too old to say it.
    private func takeLibraries(_ state: SyncState) {
        for mac in macs where syncLibraries[mac.id] == nil {
            syncLibraries[mac.id] = state.currentKey(of: mac.id).flatMap { state.libraries?[$0] }
        }
        rememberLibraries()
    }

    private func setHasSyncedFolder(_ value: Bool) {
        guard hasSyncedFolder != value else { return }
        hasSyncedFolder = value
        defaults.set(value, forKey: "macHasSyncedFolder")
    }

    // MARK: Schedules

    private func startSchedules() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacLink.shared.becameActive() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MacLink.shared.enteredBackground() }
        }
        startTicker(every: 20)
    }

    /// The ticker of the open app, every 20 seconds, or of a song that plays in the background, every five minutes.
    /// A tolerance lets iOS fire it together with other timers.
    private func startTicker(every seconds: TimeInterval) {
        ticker?.invalidate()
        let timer = Timer(timeInterval: seconds, repeats: true) { _ in
            MainActor.assumeIsolated { MacLink.shared.tick() }
        }
        timer.tolerance = seconds / 4
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    /// In the background only the sync is left: no probes and no Bonjour browsing, and a timer every five minutes that
    /// fires only while a song keeps the app running.
    private func enteredBackground() {
        scheduleBackgroundSync()
        discovery.stop()
        startTicker(every: 300)
    }

    /// Bonjour browsing makes iOS ask for Local Network access, so it starts only once a Mac is paired or Pair a Mac
    /// opened, never on the first launch of an iPhone without a Mac.
    private var pairingOpened = false
    private var browses: Bool { pairingOpened || !macs.isEmpty }

    /// Pair a Mac opened, and after its camera question, Bonjour browsing starts, with iOS's Local Network question.
    func pairingStarted() {
        guard !pairingOpened else { return }
        pairingOpened = true
        log.info("Bonjour browsing starts for pairing")
        browseWhileActive()
    }

    private func browseWhileActive() {
        if UIApplication.shared.applicationState == .active { discovery.start() }
    }

    private func becameActive() {
        if browses { discovery.start() } else { log.info("Bonjour browsing waits for a paired Mac") }
        startTicker(every: 20)
        probeAll()
        cache.sweep()
        Task { await refreshSongs() }
        // A large sync that iOS stopped in the background goes on at once.
        if syncCutShort {
            syncCutShort = false
            lastSync = nil
        }
        syncIfDue(after: 60)
    }

    /// Every 20 seconds while the app is open: how the Macs answer, and a sync every five minutes, also while a song
    /// plays in the background.
    private func tick() {
        let active = UIApplication.shared.applicationState == .active
        if active { probeAll() }
        // In the background the timer fires every five minutes, give or take its tolerance.
        if active || AppModel.shared?.player.isPlaying == true { syncIfDue(after: active ? 300 : 240) }
    }

    private func syncIfDue(after seconds: TimeInterval) {
        guard canSync, !noSync, syncTask == nil, Date().timeIntervalSince(lastSync ?? .distantPast) > seconds else { return }
        lastSync = Date()
        Task { try? await sync() }
    }

    func scheduleBackgroundSync() {
        // Synced playlist albums are checked in the same background time, also on an iPhone without a Mac.
        // So is a separation on a Mac, whose Live Activity the check corrects and whose stems it downloads.
        guard canSync && hasSyncedFolder || PlaylistSyncs.shared.hasAlbums || AppModel.shared?.accurate.waitsForMac == true else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.syncTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        Task { try? await BGTaskScheduler.shared.submitTaskRequest(request) }
    }

    private static var registered = false

    /// iOS takes the task's handler only before the app finishes launching.
    static func registerBackgroundSync() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: syncTaskID, using: nil) { task in
            let work = Task { @MainActor in
                let link = MacLink.shared
                // The synced playlist albums are checked beside the folder sync, and the songs that a check finds
                // download in the same time. A cancel at the end of the time reaches both.
                async let playlists = PlaylistSyncs.shared.checkInBackground()
                async let separation = AppModel.shared?.accurate.checkInBackground() ?? false
                var success: Bool
                do {
                    try await link.sync()
                    success = true
                } catch {
                    success = false
                }
                if await playlists { success = true }
                if await separation { success = true }
                task.setTaskCompleted(success: success)
                link.scheduleBackgroundSync()
            }
            // The sync runs in a task of its own, which the cancel of `work` doesn't reach.
            task.expirationHandler = {
                work.cancel()
                Task { @MainActor in MacLink.shared.stopSync() }
            }
        }
    }
}
