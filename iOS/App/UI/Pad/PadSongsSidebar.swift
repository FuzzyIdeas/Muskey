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
///
/// Every tab is made of the iPhone's views, so that a change to their look reaches both: the Queue's section of the
/// songs face, Add a Link with the pill's rows of work, the search bar with the results, and the songs face's rows.
/// The sidebar is a single layer of glass, and its lists and cards are drawn plain on it.
struct PadSongsSidebar: View {
    @Bindable var state: SongsState
    let playerRoom: CGFloat
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    /// The tab that shows: the one picked last, or the Queue.
    private var tab: PadSidebarTab { state.padSidebar ?? .queue }

    var body: some View {
        VStack(spacing: 0) {
            tabs
                .padding(.horizontal, 8)
                .padding(.top, 8)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Color.clear
                .frame(height: playerRoom)
                .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: PadRail.corner, style: .continuous))
        .faceGlass(.regular, in: .rect(cornerRadius: PadRail.corner, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
        .accessibilityIdentifier("pad-sidebar")
        .onChange(of: tab, initial: true) { _, tab in opened(tab) }
    }

    // MARK: Tabs

    private var tabs: some View {
        PadSwitch {
            ForEach(PadSidebarTab.allCases) { item in
                let count = badge(of: item)
                PadSwitchSegment(glyph: item.symbol, label: item.title, selected: item == tab, identifier: "sidebar-tab.\(item.rawValue)",
                                 stacked: true, count: count, countValue: countValue(of: item, count)) {
                    guard item != tab else { return }
                    Haptics.tick()
                    state.padSidebar = item
                }
            }
        }
    }

    /// The songs of the Queue, and the work that runs or failed.
    private func badge(of tab: PadSidebarTab) -> Int {
        switch tab {
        case .queue: model.library.queueIDs.count
        case .activity: SongsWork.activity(model, state).count
        case .search, .recents: 0
        }
    }

    private func countValue(of tab: PadSidebarTab, _ count: Int) -> String {
        tab == .queue ? (count == 1 ? "1 song" : "\(spacedCount(count)) songs") : "\(spacedCount(count))"
    }

    /// Activity shows a link, or the Paste card while the bar has no text: a search's words go, as Add a Link clears
    /// them on the iPhone. Search takes the keyboard while it has no text, and the other tabs give it back.
    private func opened(_ tab: PadSidebarTab) {
        switch tab {
        case .activity:
            focused = false
            if state.linkInQuery == nil, !state.query.isEmpty { state.query = "" }
        case .search:
            guard state.query.isEmpty else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                if self.tab == .search { focused = true }
            }
        case .queue, .recents:
            focused = false
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch tab {
        case .queue: queue
        case .activity: activity
        case .search: search
        case .recents: recents
        }
    }

    @ViewBuilder private var queue: some View {
        if model.library.queueIDs.isEmpty {
            SongsEmptyLine("Swipe right on a song to queue it")
                .padding(.top, 24)
                .accessibilityIdentifier("sidebar-queue-empty")
        } else {
            list { SongsQueueSection(state: state) }
                .animation(.snappy(duration: 0.3), value: model.library.queueIDs)
                .animation(.snappy(duration: 0.25), value: state.queueSelecting)
                .accessibilityIdentifier("sidebar-queue")
        }
    }

    /// Add a Link as on the iPhone, with the bar at the top: the Paste card and the work under it, or what a pasted link
    /// holds.
    private var activity: some View {
        VStack(spacing: 0) {
            field(link: true)
            if state.linkInQuery != nil {
                list { SongsSearchSections(state: state) }
                    .accessibilityIdentifier("sidebar-link")
            } else {
                SongsLinkPrompt(state: state, sidebar: true)
            }
        }
    }

    /// The search bar at the top, with the results under it, or the recent searches while it has no text.
    private var search: some View {
        VStack(spacing: 0) {
            field(link: false)
            if !state.query.isEmpty {
                list { SongsSearchSections(state: state) }
                    .accessibilityIdentifier("sidebar-results")
            } else if !state.recentSearches.isEmpty || model.sounds.ready {
                SongsRecentSearches(state: state, sidebar: true)
            } else {
                SongsEmptyLine("Search songs, albums and artists")
                    .padding(.top, 12)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .accessibilityIdentifier("sidebar-search-empty")
            }
        }
    }

    @ViewBuilder private var recents: some View {
        let recents = model.library.recents
        if recents.isEmpty {
            SongsEmptyLine("Play a song to add it to Recents")
                .padding(.top, 24)
                .accessibilityIdentifier("sidebar-recents-empty")
        } else {
            list {
                Section {
                    ForEach(recents) { song in
                        SongsRow(song: song, context: .recents, subtitle: song.artist, state: state, testID: "sidebar-recent")
                            .songsSwipes(song, state: state)
                            .listRowBackground(Theme.card)
                    }
                }
            }
            .accessibilityIdentifier("sidebar-recents")
        }
    }

    /// The songs face's search bar, on a plain capsule rather than glass, since the sidebar is the glass.
    private func field(link: Bool) -> some View {
        SongsSearchField(state: state, link: link, focused: $focused) { focused = false }
            .background(Theme.fill, in: .capsule)
            .padding(.horizontal, 12)
            .padding(.top, 12)
    }

    /// A list of the songs face, with its rows closer to the sidebar's edges than the face's margins.
    private func list(@ViewBuilder _ sections: () -> some View) -> some View {
        List { sections() }
            .songsListStyle()
            .contentMargins(.horizontal, 10, for: .scrollContent)
            .contentMargins(.top, 6, for: .scrollContent)
    }
}
