import Foundation

/// Where a Mac answered last: an address on the same network, or its Tailscale name or address from afar.
struct MacRoute: Equatable, Sendable {
    var base: URL
    var local: Bool
}

/// How a device finds the address that a paired Mac answers at, with its pairing key: the iPhone's link to its Macs,
/// and the Apple TV, which reaches the Mac that an iPhone handed it.
enum MacReach {
    static let keyHeader = "X-Muskey-Key"

    enum Probe: Sendable {
        case found(MacRoute, MacWire.Hello)
        case refused
        case unreachable
    }

    /// The addresses of the Mac from its pairing and its last hello, as routes in the same order.
    static func routes(for mac: MacInfo, onlyNames: Bool = false) -> [MacRoute] {
        var routes: [MacRoute] = []
        for address in mac.addresses where !onlyNames || MacPairing.isName(address) {
            guard let url = MacPairing.base(address, mac: mac), !routes.contains(where: { $0.base == url }) else { continue }
            routes.append(MacRoute(base: url, local: isLocal(address)))
        }
        return routes
    }

    /// An address of a private network, as opposed to a Tailscale name or address, which can be far away.
    static func isLocal(_ address: String) -> Bool {
        let host = address.lowercased()
        if host.hasSuffix(".local") || host == "localhost" { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return host.hasPrefix("fe80:") || host.hasPrefix("fd") }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16 ... 31): return true
        default: return false
        }
    }

    /// The Mac's answer to a request for a host name or address that it doesn't serve on, such as a Tailscale address
    /// while it serves HTTPS only for its Tailscale name. A key it doesn't know gets a 403 with other words.
    static func unknownHost(_ body: Data) -> Bool {
        String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "Unknown host"
    }

    /// Asks every address at once and keeps the first one that answers with this key.
    static func probe(_ candidates: [MacRoute], key: String, session: URLSession) async -> Probe {
        guard !candidates.isEmpty else { return .unreachable }
        return await withTaskGroup(of: Probe.self) { group in
            for route in candidates {
                group.addTask {
                    var request = URLRequest(url: route.base.appendingPathComponent("api/hello"))
                    request.setValue(key, forHTTPHeaderField: keyHeader)
                    request.timeoutInterval = route.local ? 3 : 8
                    guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { return .unreachable }
                    if http.statusCode == 403 { return unknownHost(data) ? .unreachable : .refused }
                    guard http.statusCode == 200, let hello = try? JSONDecoder().decode(MacWire.Hello.self, from: data) else { return .unreachable }
                    return .found(route, hello)
                }
            }
            var refused = false
            for await result in group {
                switch result {
                case .found:
                    group.cancelAll()
                    return result
                case .refused: refused = true
                case .unreachable: break
                }
            }
            return refused ? .refused : .unreachable
        }
    }
}
