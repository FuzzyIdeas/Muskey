import Foundation
import UIKit

/// How the songs face shows its albums, in every order: as a grid of sleeves, or as the vinyl cabinet, the riffle of
/// sleeves that fills the face. Adaptive shows the grid in A–Z and the vinyl cabinet in the other orders.
enum AlbumView: String, CaseIterable, Identifiable, Sendable {
    case automatic, grid, cabinet

    var id: String { rawValue }

    var name: String {
        switch self {
        case .automatic: "Adaptive"
        case .grid: "Grid"
        case .cabinet: "Vinyl cabinet"
        }
    }

    /// The vinyl cabinet shows for albums in this order, and the grid otherwise.
    func cabinet(for order: AlbumOrder) -> Bool {
        switch self {
        case .automatic: order != .alphabetical
        case .grid: false
        case .cabinet: true
        }
    }
}

/// How the vinyl cabinet moves under the finger while it stands as a column: in Riffle, every album has its place from
/// the top of the screen to its foot, and the finger picks the album at its height; in Scroll, the front sleeve stays in
/// its place and the stacks move past it, with momentum after a flick. A row always scrolls.
enum CabinetMotion: String, CaseIterable, Identifiable, Sendable {
    case riffle, scroll

    var id: String { rawValue }

    var name: String {
        switch self {
        case .riffle: "Riffle"
        case .scroll: "Scroll"
        }
    }

    /// Riffle on an iPad, whose column is as tall as the screen, and Scroll on an iPhone, whose sleeves fill its width.
    @MainActor static var standard: CabinetMotion {
        UIDevice.current.userInterfaceIdiom == .pad ? .riffle : .scroll
    }
}

/// The order of the albums in CarPlay's grids and on the songs face. A car shows only so many covers, so its grid
/// holds a part of the library: a page of it in A–Z and Recently added, or a new draw in Smart and Random. The songs
/// face shows every album, under letters in A–Z, newest first in Recently added, or in the order of the last draw.
enum AlbumOrder: String, CaseIterable, Sendable {
    case alphabetical, added, smart, random

    var title: String {
        switch self {
        case .alphabetical: "A–Z"
        case .added: "Recently added"
        case .smart: "Smart"
        case .random: "Random"
        }
    }

    /// Smart and Random draw an order, which the shuffle button draws again.
    var draws: Bool { self == .smart || self == .random }

    /// The albums whose newest song came to the library last first, by title where two came at the same time.
    static func recentlyAdded(_ albums: [Album]) -> [Album] {
        let dated: [(album: Album, arrived: Date)] = albums.map { ($0, Library.arrival(of: $0)) }
        let sorted = dated.sorted { a, b in
            if a.arrived != b.arrived { return a.arrived > b.arrived }
            return a.album.title.localizedStandardCompare(b.album.title) == .orderedAscending
        }
        return sorted.map(\.album)
    }

    var next: AlbumOrder {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    /// A new order for Smart or Random, as album ids.
    static func draw(_ albums: [Album], _ order: AlbumOrder, signals: (Album) -> SmartOrder.Signals) -> [String] {
        if let seed = testSeed {
            var random = SeededGenerator(state: seed)
            return placed(draw(albums, order, signals: signals, using: &random), albums)
        }
        var random = SystemRandomNumberGenerator()
        return draw(albums, order, signals: signals, using: &random)
    }

    private static func draw(_ albums: [Album], _ order: AlbumOrder, signals: (Album) -> SmartOrder.Signals,
                             using random: inout some RandomNumberGenerator) -> [String] {
        let drawn = order == .smart ? SmartOrder.arrange(albums, signals: signals, using: &random) : albums.shuffled(using: &random)
        return drawn.map(\.id)
    }

    /// With mocks, `--album-seed=7` draws the same order on every launch, so screenshots of the sleeves can be compared.
    private static let testSeed: UInt64? = {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--mock") else { return nil }
        return args.first { $0.hasPrefix("--album-seed=") }.flatMap { UInt64($0.dropFirst(13)) }
    }()

    /// With mocks, `--album-at=17:Club Botanica` moves the album of that title to that place of the seeded order, so a
    /// screenshot shows a chosen sleeve at the front. The flag can be given more than once.
    private static func placed(_ drawn: [String], _ albums: [Album]) -> [String] {
        let moves = ProcessInfo.processInfo.arguments.compactMap { arg -> (Int, String)? in
            guard arg.hasPrefix("--album-at="), let colon = arg.firstIndex(of: ":"), let at = Int(arg[arg.index(arg.startIndex, offsetBy: 11) ..< colon])
            else { return nil }
            return (at, String(arg[arg.index(after: colon)...]))
        }
        guard !moves.isEmpty else { return drawn }
        var order = drawn
        let picked = moves.compactMap { at, title in albums.first { $0.title == title }.map { (at, $0.id) } }
        order.removeAll { id in picked.contains { $0.1 == id } }
        for (at, id) in picked.sorted(by: { $0.0 < $1.0 }) {
            order.insert(id, at: min(max(0, at), order.count))
        }
        return order
    }

    /// SplitMix64, which gives the same numbers for the same seed.
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The albums in the order of a draw, followed by the albums that came after it.
    static func arrange(_ albums: [Album], drawn: [String]) -> [Album] {
        let byID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let seen = Set(drawn)
        return drawn.compactMap { byID[$0] } + albums.filter { !seen.contains($0.id) }
    }

    /// The Smart order with nothing known but the plays (`SmartOrder`, which the Mac's vinyl cabinet uses too).
    static func smart(_ albums: [Album], plays: (Album) -> Int, using random: inout some RandomNumberGenerator) -> [Album] {
        SmartOrder.arrange(albums, plays: plays, using: &random)
    }
}
