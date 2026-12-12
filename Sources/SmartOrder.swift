import Foundation

/// The Smart order of the albums, the same on the iPhone and in the Mac's vinyl cabinet: albums played often and
/// albums never played, in turns, so the sleeves in front have both familiar and new music. Played albums are drawn
/// with odds that grow with their plays, the others at random. Once one kind runs out, the other fills the rest.
enum SmartOrder {
    static func arrange<Item>(_ items: [Item], plays: (Item) -> Int, using random: inout some RandomNumberGenerator) -> [Item] {
        var played: [(item: Item, key: Double)] = []
        var fresh: [Item] = []
        for item in items {
            let count = plays(item)
            if count > 0 {
                // A weighted draw without repeats: each album's key is a random number raised to 1 / weight, and the
                // largest keys come first.
                let u = Double.random(in: Double.ulpOfOne ..< 1, using: &random)
                played.append((item, pow(u, 1 / Double(count))))
            } else {
                fresh.append(item)
            }
        }
        let familiar = played.sorted { $0.key > $1.key }.map(\.item)
        fresh.shuffle(using: &random)
        var order: [Item] = []
        order.reserveCapacity(items.count)
        for i in 0 ..< max(familiar.count, fresh.count) {
            if i < familiar.count { order.append(familiar[i]) }
            if i < fresh.count { order.append(fresh[i]) }
        }
        return order
    }

    static func arrange<Item>(_ items: [Item], plays: (Item) -> Int) -> [Item] {
        var random = SystemRandomNumberGenerator()
        return arrange(items, plays: plays, using: &random)
    }
}
