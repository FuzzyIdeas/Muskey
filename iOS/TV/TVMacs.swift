import Foundation
import Observation

/// The Macs that iPhones handed to this TV, with their pairing keys in the Keychain (MacKeychain), as the iPhone keeps
/// its own. Only the last route that answered is kept apart, for a minute, so the next song doesn't ask the Mac again.
/// The library shows the albums of the first one, which an iPhone handed over last.
@MainActor @Observable
final class TVMacs {
    @ObservationIgnored private let defaults = UserDefaults.standard
    private(set) var macs: [MacInfo] = []
    /// The top shelf and the hidden albums of the iPhone that handed a song of each Mac over last, by the Mac's id.
    private(set) var shelves: [String: TVHandoff.Shelves] = [:]
    /// The top shelf and the hidden albums that each Mac shares with its devices, by the Mac's id, merged with the
    /// changes that the iPhones handed over and the ones made on this TV. The library shows these once a Mac or a newer
    /// iPhone gave them, and the iPhone's `shelves` before.
    private(set) var marks: [String: ShelfMarks] = [:]
    @ObservationIgnored private var routes: [String: (route: MacRoute, at: Date)] = [:]
    @ObservationIgnored private let session: URLSession

    private struct Stored: Codable {
        var id: String
        var name: String
        var addresses: [String]
        var port: Int
        var https: Bool
    }

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        let stored = defaults.data(forKey: "macs").flatMap { try? JSONDecoder().decode([Stored].self, from: $0) } ?? []
        shelves = defaults.data(forKey: "shelves").flatMap { try? JSONDecoder().decode([String: TVHandoff.Shelves].self, from: $0) } ?? [:]
        marks = defaults.data(forKey: "shelfMarks").flatMap { try? JSONDecoder().decode([String: ShelfMarks].self, from: $0) } ?? [:]
        // `--mock-no-mac` shows the TV as it is before an iPhone shares a Mac with it.
        guard !ProcessInfo.processInfo.arguments.contains("--mock-no-mac") else { return }
        macs = stored.filter { $0.id != TVMockLibrary.macID }.compactMap { mac in
            MacKeychain.get(mac.id).map { MacInfo(id: mac.id, name: mac.name, addresses: mac.addresses, port: mac.port, key: $0, https: mac.https) }
        }
    }

    /// Keeps the Mac that an iPhone handed over, in place of an older pairing of the same Mac. The made-up Mac of
    /// `--mock-library` is never kept.
    func keep(_ mac: MacInfo) {
        guard mac.id != TVMockLibrary.macID else { return }
        if let old = macs.first(where: { $0.id == mac.id }), old == mac { return }
        if macs.first(where: { $0.id == mac.id })?.key != mac.key { routes[mac.id] = nil }
        macs.removeAll { $0.id == mac.id }
        macs.insert(mac, at: 0)
        MacKeychain.set(mac.key, for: mac.id)
        let stored = macs.map { Stored(id: $0.id, name: $0.name, addresses: $0.addresses, port: $0.port, https: $0.https) }
        defaults.set(try? JSONEncoder().encode(stored), forKey: "macs")
    }

    /// Keeps the top shelf and the hidden albums that an iPhone sent with a song of the Mac.
    func keep(_ new: TVHandoff.Shelves, of macID: String) {
        guard macID != TVMockLibrary.macID else { return }
        if let changes = new.marks { merge(changes, of: macID) }
        guard shelves[macID] != new else { return }
        shelves[macID] = new
        defaults.set(try? JSONEncoder().encode(shelves), forKey: "shelves")
    }

    /// Takes the newer change of each album from `changes`: the Mac's lists, an iPhone's, or a change made on this TV.
    func merge(_ changes: ShelfMarks, of macID: String) {
        guard macID != TVMockLibrary.macID else { return }
        var kept = marks[macID] ?? ShelfMarks()
        kept.merge(changes)
        // The Mac answered with empty lists: the library shows them, and no longer the iPhone's.
        guard kept != marks[macID] || marks[macID] == nil else { return }
        marks[macID] = kept
        defaults.set(try? JSONEncoder().encode(marks), forKey: "shelfMarks")
    }

    /// The address that the Mac answers at with its key: the one that answered within the last minute, or else the
    /// first of the iPhone's address and the Mac's own addresses to answer.
    func route(for mac: MacInfo, hint: String?) async -> MacRoute? {
        if let kept = routes[mac.id], Date().timeIntervalSince(kept.at) < 60 { return kept.route }
        var candidates: [MacRoute] = []
        if let hint, let url = URL(string: hint), let host = url.host {
            candidates.append(MacRoute(base: url, local: MacReach.isLocal(host)))
        }
        for route in MacReach.routes(for: mac) where !candidates.contains(where: { $0.base == route.base }) { candidates.append(route) }
        guard case let .found(route, _) = await MacReach.probe(candidates, key: mac.key, session: session) else { return nil }
        routes[mac.id] = (route, Date())
        return route
    }

    /// A request to the Mac failed at this route, so the next song asks again.
    func forgetRoute(of mac: MacInfo) { routes[mac.id] = nil }
}
