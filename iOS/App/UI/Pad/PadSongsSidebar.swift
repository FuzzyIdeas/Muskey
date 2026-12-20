import SwiftUI

/// The tabs of the sidebar that takes the right side of the songs face in an upright iPad window.
enum PadSidebarTab: String, CaseIterable, Identifiable {
    case queue, activity, search, recents

    var id: Self { self }

    var title: String {
        switch self {
        case .queue: "Queue"
        case .activity: "Activity"
        case .search: "Search"
        case .recents: "Recents"
        }
    }

    var symbol: String {
        switch self {
        case .queue: "list.bullet"
        case .activity: SongsFloatingControls.linkSymbol
        case .search: "magnifyingglass"
        case .recents: "clock"
        }
    }
}

/// The sidebar of an upright iPad window: Queue, Activity, Search and Recents in tabs at its top, over the right side
/// of the songs face while the riffle stays on the left. It reaches down to the row of buttons, and keeps `playerRoom`
/// free at its foot for the player, which the songs face draws there.
struct PadSongsSidebar: View {
    @Bindable var state: SongsState
    let playerRoom: CGFloat

    var body: some View {
        Color.clear
    }
}
