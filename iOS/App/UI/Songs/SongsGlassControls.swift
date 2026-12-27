import SwiftUI

/// The songs face's controls in one Liquid Glass button at the bottom right, beside the playing record, with Record
/// beside it at all times. In a wide iPad window, and with fewer than five songs, Search, Settings and the album
/// controls show from the start and the button isn't there; in the wide window the album view and order sit at the
/// left end of the same row, so the controls take a single row. Otherwise a tap grows Search and Settings out of it, and
/// above them the album view and the album order (with Shuffle in Smart and Random), over the vinyl cabinet and over the
/// grid alike, so the switch between the two stays in the same place. The glass morphs between the shapes. Search turns
/// into the search bar at the bottom, which rides over the keyboard.
/// The Mac and its pairing live in Settings, and the button gets a red dot while the Mac doesn't answer or refuses the
/// pairing key.
/// In the two columns of an upright iPad window, the row reaches across both columns, the sidebar button ends it, and
/// Search and Add a Link open their tabs of the sidebar.
struct SongsFloatingControls: View {
    @Bindable var state: SongsState
    /// The library has albums, which show as the vinyl cabinet or the grid, and the controls carry the album view, the
    /// album order and Shuffle.
    let albums: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var glass
    @FocusState private var focused: Bool
    /// A long press on Record just opened the recordings, so the tap that UIKit sends when the finger lifts does nothing.
    @State private var pressedLong = false
    /// The width that the controls can take, which decides whether Add a Link fits in the row beside Search.
    @State private var width: CGFloat = 0

    /// The side of a round control, and the space between two of them.
    static let size: CGFloat = 48
    static let spacing: CGFloat = 10
    /// Room under the last rows of a list for the glass button, while no record floats beside it.
    static let room: CGFloat = size + 32
    /// About the width of the album view, the album order and Shuffle side by side.
    static let albumControlsWidth: CGFloat = 250
    /// The symbol of Add a Link, on its button and on the card it opens.
    static let linkSymbol = "arrow.down.circle.dotted"

    private var morph: Animation { Self.morph(reduceMotion) }
    /// The glass morphing between the controls, Search and the search bar.
    static func morph(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .bouncy(duration: 0.42, extraBounce: 0.05)
    }

    var body: some View {
        let song = model.player.song != nil
        let toast = state.toast != nil
        // The sidebar of an upright iPad window has its own search bar, and the row keeps its buttons beside it.
        let searchShown = !state.padColumns && (state.searching || !state.query.isEmpty)
        // Beside the record and on its middle line, or over the keyboard, where the record doesn't follow. The two
        // columns of an upright iPad window have the player above the row instead of the record.
        let columns = state.padColumns
        let beside = song && !focused && !columns ? SongsMiniPlayer.outer + Self.spacing : 0
        let edge = columns ? PadSongsLayout.margin : 16
        let lift = (SongsMiniPlayer.outer - Self.size) / 2
        GlassEffectContainer(spacing: Self.spacing) {
            if searchShown {
                HStack(spacing: Self.spacing) {
                    homeButton
                    searchBar
                }
            } else if !state.bottomCleared {
                // Taken out while a row's swipe buttons or the Select bar show, like the record beside it.
                controls
            }
        }
        // The copied link pill's ✕, over the pill's top left corner and above every glass shape.
        .overlayPreferenceValue(SongsCopiedDismiss.Spot.self) { place in
            GeometryReader { proxy in
                if let place {
                    let bounds = proxy[place.bounds]
                    SongsCopiedDismiss(state: state)
                        .opacity(1 - min(0.8, place.fade))
                        .position(x: bounds.minX + 4, y: bounds.minY + 4)
                }
            }
        }
        .padding(.leading, edge)
        .padding(.trailing, edge + beside)
        .padding(.bottom, focused ? 8 : SongsMiniPlayer.bottom(toast: toast) + lift)
        .animation(.spring(duration: 0.35), value: toast)
        .animation(.spring(duration: 0.35), value: song)
        .animation(.spring(duration: 0.4, bounce: 0.1), value: focused)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        // Work that a swipe took out of the pill shows again in its next run, or once it fails.
        .onChange(of: SongsWork.collect(model, state).map(\.swept)) { _, keys in
            if !state.sweptWork.isEmpty { state.sweptWork.formIntersection(keys) }
        }
        .songsFadeForSwipes(state)
    }

    // MARK: Controls

    private var controls: some View {
        let pinned = state.controlsPinned
        let open = state.controlsOpen || pinned
        // A wide iPad window has the width for the album view and order at the left of the buttons' row.
        let inRow = pinned && state.wideWindow
        let albumControls = open && albums && state.path.isEmpty
        // The two columns of an upright iPad window keep the player above the right end of the row, so the pills that
        // would float there go above the left end, over the foot of the riffle.
        let columns = state.padColumns
        let record = model.player.song != nil && !focused && !columns ? SongsMiniPlayer.outer + Self.spacing : 0
        return VStack(alignment: .trailing, spacing: Self.spacing) {
            if albumControls, !inRow {
                HStack(spacing: Self.spacing) {
                    viewSwitch
                    orderMenu
                    if model.settings.songsAlbums.draws { shuffleButton }
                }
            }
            // A copied link's pill: above the buttons while they are open, beside Record and the glass button while
            // they are closed.
            // Above the row, the pill also takes the column of the record, which stays beside the row. Closed, it goes
            // beside Record and the glass button while a title fits there, as on most iPhones, and above them
            // otherwise.
            let closedButtons = (model.studio != nil ? 1 : 0) + (pinned ? 0 : 1)
            let closedRoom = width - 32 - (model.player.song != nil ? SongsMiniPlayer.outer + Self.spacing : 0)
                - CGFloat(closedButtons) * (Self.size + Self.spacing)
            let pillBeside = !open && (width == 0 || closedRoom >= 200)
            if !pillBeside, let copied = state.copiedLink {
                SongsCopiedPill(copied: copied, state: state, wide: true, glass: glass)
                    .frame(maxWidth: columns ? PadSongsLayout.columnWidth(width) : 560 + record)
                    .padding(.trailing, -record)
                    .frame(maxWidth: columns ? .infinity : nil, alignment: .leading)
            }
            // The long operations take the place beside the buttons, or go above them while the copied link's pill or
            // the open controls take that place.
            // The Activity tab of the sidebar lists the same work while it is open.
            let work = SongsWorkPill.shows(model, state) && !(columns && state.padSidebar == .activity)
            let workBeside = work && pillBeside && state.copiedLink == nil
            if work, !workBeside {
                SongsWorkPill(state: state, glass: glass)
                    .frame(maxWidth: columns ? PadSongsLayout.columnWidth(width) : 560 + record)
                    .padding(.trailing, -record)
                    .frame(maxWidth: columns ? .infinity : nil, alignment: .leading)
            }
            // Add a Link and New preset go before Search, or above it when the row wouldn't fit beside the record, as on
            // an iPhone while a song plays.
            let others = (open ? 2 : 0) + (model.studio != nil ? 1 : 0) + (pinned ? 0 : 1) + (columns ? 1 : 0)
            let beside = model.player.song != nil && !columns ? SongsMiniPlayer.outer + Self.spacing : 0
            let row = CGFloat(others + 2) * Self.size + CGFloat(others + 1) * Self.spacing
            let edges = columns ? 2 * PadSongsLayout.margin : 32
            let fits = width == 0 || edges + beside + row + (inRow && albumControls ? Self.albumControlsWidth : 0) <= width
            if open, !fits {
                HStack(spacing: Self.spacing) {
                    linkButton
                    presetButton
                }
                .alignmentGuide(.trailing) { $0[.trailing] + CGFloat(others - 2) * (Self.size + Self.spacing) }
            }
            HStack(spacing: Self.spacing) {
                if inRow {
                    if albumControls {
                        viewSwitch
                        orderMenu
                        if model.settings.songsAlbums.draws { shuffleButton }
                    }
                    Spacer(minLength: Self.spacing)
                }
                if pillBeside, let copied = state.copiedLink {
                    SongsCopiedPill(copied: copied, state: state, wide: false, glass: glass)
                        .frame(maxWidth: 560)
                }
                if workBeside {
                    SongsWorkPill(state: state, glass: glass)
                        .frame(maxWidth: 560)
                }
                if open {
                    if fits {
                        linkButton
                        presetButton
                    }
                    searchButton
                    settingsButton
                }
                // Always beside the toggle, so recording is one tap away and the button never moves when the others
                // grow out.
                if model.studio != nil { recordButton }
                // Nothing to hide while the controls stay open for a few songs.
                if !pinned { toggle }
                if columns {
                    Capsule()
                        .fill(Theme.separator)
                        .frame(width: 1.5, height: 24)
                        .accessibilityHidden(true)
                    sidebarButton
                }
            }
        }
    }

    /// Add a Link: the search bar opens for a pasted link, with a card above it that says what a link adds.
    private var linkButton: some View {
        Button {
            Haptics.tap()
            if state.padColumns {
                withAnimation(PadSongsLayout.sidebarMotion(reduceMotion)) { state.toggleSidebar(.activity) }
            } else {
                withAnimation(morph) { state.openLinkBar() }
            }
        } label: {
            glyph(Self.linkSymbol, on: state.padColumns && state.padSidebar == .activity)
        }
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .glassEffectID("link", in: glass)
        .accessibilityLabel("Add a Link")
        .accessibilityIdentifier("songs-add-link")
    }

    /// New preset, which opens on its screen.
    private var presetButton: some View {
        Button {
            setOpen(false)
            state.newPreset()
        } label: {
            glyph("dial.medium")
        }
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .glassEffectID("preset", in: glass)
        .accessibilityLabel("New preset")
        .accessibilityIdentifier("songs-new-preset")
    }

    private func setOpen(_ open: Bool) {
        withAnimation(morph) { state.controlsOpen = open }
    }

    private var toggle: some View {
        let open = state.controlsOpen
        let reminder = state.macReminder
        let album = state.albumReminder
        return Button {
            Haptics.tap()
            setOpen(!open)
        } label: {
            Image(systemName: open ? "xmark" : "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.size, height: Self.size)
                .overlay(alignment: .topTrailing) {
                    if reminder != nil || album != nil, !open {
                        SongsReminderDot()
                            .accessibilityIdentifier("controls-badge")
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .glassEffectID("toggle", in: glass)
        .accessibilityLabel(open ? "Close controls" : "Controls")
        .accessibilityValue(open ? "" : reminder?.text ?? album?.failure ?? "")
        .accessibilityIdentifier("songs-controls")
    }

    /// Search, with a red dot while an album that was added stopped or failed: Search brings its link back.
    private var searchButton: some View {
        let album = state.albumReminder
        return Button {
            Haptics.tap()
            if state.padColumns {
                withAnimation(PadSongsLayout.sidebarMotion(reduceMotion)) { state.toggleSidebar(.search) }
            } else {
                withAnimation(morph) { state.openSearch() }
            }
        } label: {
            glyph("magnifyingglass", on: state.padColumns && state.padSidebar == .search)
                .overlay(alignment: .topTrailing) {
                    if album != nil {
                        SongsReminderDot()
                            .accessibilityIdentifier("search-badge")
                    }
                }
        }
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .glassEffectID("search", in: glass)
        .accessibilityLabel("Search")
        .accessibilityValue(album?.failure ?? "")
        .accessibilityIdentifier("songs-search")
    }

    /// A red dot like a recorder's button. A tap pauses the player, opens the recording screen and starts a new
    /// recording; a long press opens the screen paused, on the recordings. Recording is what it does by default, and the
    /// recordings stay one long press away.
    private var recordButton: some View {
        Button {
            if pressedLong {
                pressedLong = false
                return
            }
            Haptics.tap()
            setOpen(false)
            model.openRecordingScreen(onList: false)
        } label: {
            Circle()
                .fill(Theme.failed)
                .frame(width: 22, height: 22)
                .frame(width: Self.size, height: Self.size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .glassEffectID("record", in: glass)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                pressedLong = true
                Haptics.flip()
                setOpen(false)
                model.openRecordingScreen(onList: true)
            }
        )
        .accessibilityLabel("Record")
        .accessibilityAction(named: "Recordings") {
            setOpen(false)
            model.openRecordingScreen(onList: true)
        }
        .accessibilityIdentifier("songs-record")
        #if APPSTORE
            .disabled(model.carPlayConnected)
            .opacity(model.carPlayConnected ? 0.4 : 1)
        #endif
    }

    private var settingsButton: some View {
        let failure = state.macReminder
        return Button {
            Haptics.tap()
            setOpen(false)
            state.showSettings = true
        } label: {
            glyph("gearshape")
                .overlay(alignment: .topTrailing) {
                    if failure != nil {
                        SongsReminderDot()
                            .accessibilityIdentifier("settings-badge")
                    }
                }
        }
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .glassEffectID("settings", in: glass)
        .accessibilityLabel("Settings")
        .accessibilityValue(failure?.text ?? "")
    }

    /// The vinyl cabinet or the grid, as on the grid's first heading. The controls stay open after a tap, so the switch
    /// is still under the finger in the other view, where the eye goes right after the switch.
    private var viewSwitch: some View {
        AlbumViewSwitch(state: state, height: Self.size - 6) {}
            .faceGlass(.regular.interactive(), in: .capsule)
            .glassEffectID("view", in: glass)
    }

    /// The album order, as on the first heading of the list in A–Z.
    private var orderMenu: some View {
        let order = model.settings.songsAlbums
        return Menu {
            // The controls stay open after a pick, like after a view switch.
            Picker("Album order", selection: Binding(get: { order }, set: { new in
                withAnimation(.snappy(duration: 0.3)) { state.setAlbumOrder(new) }
            })) {
                ForEach(AlbumOrder.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        } label: {
            HStack(spacing: 5) {
                Text(order.title).font(Theme.font(16, .bold))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 18)
            .frame(height: Self.size)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .faceGlass(.regular.interactive(), in: .capsule)
        .glassEffectID("order", in: glass)
        .accessibilityLabel("Album order")
        .accessibilityValue(order.title)
        .accessibilityIdentifier("albums-order")
    }

    /// Another Smart or Random order, which the sleeves riffle back to the start of. Smart draws familiar and new albums
    /// in turns rather than a plain shuffle, so its button carries a star instead of the shuffle arrows.
    private var shuffleButton: some View {
        let smart = model.settings.songsAlbums == .smart
        return Button {
            Haptics.tick()
            setOpen(false)
            withAnimation(.snappy(duration: 0.3)) { state.drawAlbumsAgain() }
        } label: {
            glyph(smart ? "sparkle" : "shuffle")
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .glassEffectID("shuffle", in: glass)
        .accessibilityLabel(smart ? "Smart shuffle" : "Shuffle albums")
        .accessibilityIdentifier("albums-shuffle")
    }

    /// The sidebar of an upright iPad window, on the tab that it showed last, at the right end of the row. Honey while
    /// the sidebar is open.
    private var sidebarButton: some View {
        let open = state.padSidebar
        return Button {
            Haptics.tap()
            withAnimation(PadSongsLayout.sidebarMotion(reduceMotion)) { state.toggleSidebar() }
        } label: {
            glyph("sidebar.right", on: open != nil)
        }
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .glassEffectID("sidebar", in: glass)
        .accessibilityLabel("Sidebar")
        .accessibilityValue(open?.title ?? "")
        .accessibilityAddTraits(open != nil ? .isSelected : [])
        .accessibilityIdentifier("songs-sidebar")
    }

    private func glyph(_ name: String, on: Bool = false) -> some View {
        Self.glyph(name, ink: on ? Theme.honeyText : Theme.ink)
    }

    /// A glyph on a round glass button of the songs face, `size` points wide. Honey ink marks a button whose panel is
    /// open.
    static func glyph(_ name: String, size: CGFloat = SongsFloatingControls.size, ink: Color = Theme.ink) -> some View {
        Image(systemName: name)
            .font(.system(size: (size * 17 / 48).rounded(), weight: .semibold))
            .foregroundStyle(ink)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: size, height: size)
            .contentShape(.circle)
    }

    // MARK: Search bar

    /// The search bar at the bottom, which Search morphs into. Its close button clears it and goes back to the
    /// controls, and so does the keyboard going down while it has no text. Add a Link opens it for a link, without the
    /// keyboard, and only its close button closes it then.
    /// Home, left of the search bar: closes search or Add a Link, back to the songs or the albums.
    private var homeButton: some View {
        Button {
            Haptics.tap()
            withAnimation(morph) { state.closeSearch() }
        } label: {
            glyph("house")
        }
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .glassEffectID("home", in: glass)
        .accessibilityLabel(state.linkMode ? "Close Add a Link" : "Close search")
        .accessibilityIdentifier("search-close")
    }

    private var searchBar: some View {
        let link = state.linkMode
        return SongsSearchField(state: state, link: link, focused: $focused, animation: morph) {
            withAnimation(morph) { state.closeSearch() }
        } editingEnded: {
            if state.query.isEmpty, state.searching, !state.linkMode { withAnimation(morph) { state.searching = false } }
        }
        .faceGlass(.regular.interactive(), in: .capsule)
        .glassEffectID(link ? "link" : "search", in: glass)
        .task {
            // Search opens with the keyboard up. A link from the Share sheet fills the bar without it, and so does Add a
            // Link, whose card has the Paste button.
            guard state.searching, state.query.isEmpty, !link else { return }
            try? await Task.sleep(for: .milliseconds(60))
            focused = true
        }
    }
}

/// The search bar's field: the magnifier, the text and the ✕ that clears it. A link reads as its title over its site and
/// what it holds while nobody edits it, and a tap shows the address to edit. The glass controls put it in the bar at the
/// bottom, and the iPad's sidebar at the top of its Search and Activity tabs.
struct SongsSearchField: View {
    @Bindable var state: SongsState
    /// The field takes a link, for Add a Link.
    let link: Bool
    @FocusState.Binding var focused: Bool
    var height: CGFloat = SongsFloatingControls.size
    var animation: Animation = .snappy(duration: 0.25)
    /// The return key on an empty field.
    var submitEmpty: () -> Void = {}
    /// The keyboard went down, after the link that was edited without a new one was put back.
    var editingEnded: () -> Void = {}

    var body: some View {
        // A link reads as its title over its site and what it holds while nobody edits it. A tap shows the address to edit.
        let readable = focused ? nil : state.linkInQuery
        HStack(spacing: 10) {
            if let readable {
                SongsLinkBarMark(site: CopiedLink.site(of: readable))
            } else {
                Image(systemName: link || readable != nil ? SongsFloatingControls.linkSymbol : "magnifyingglass")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.6))
            }
            TextField(link ? "Paste a link" : "Search", text: $state.query)
                .font(Theme.font(17))
                .foregroundStyle(readable == nil ? Theme.ink : .clear)
                .overlay(alignment: .leading) {
                    if let readable {
                        SongsLinkBarLabel(url: readable, state: state)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                // VoiceOver reads the link as the bar shows it, and the address once the bar is edited.
                .accessibilityValue(readable.map { SongsLinkBarLabel.spoken($0, state) } ?? state.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(link ? .URL : .default)
                .submitLabel(link ? .done : .search)
                .focused($focused)
                .onSubmit {
                    if state.query.isEmpty {
                        submitEmpty()
                    } else if !link {
                        state.playFirstResult()
                    }
                }
                .accessibilityIdentifier("search")
            // Clears the text and leaves the bar open; Home beside the bar closes it.
            if !state.query.isEmpty {
                Button {
                    withAnimation(animation) { state.query = "" }
                    if !link { focused = true }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 36, height: 36)
                        .background(Theme.fill, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .transition(.scale.combined(with: .opacity))
                .accessibilityLabel(link ? "Clear link" : "Clear search")
                .accessibilityIdentifier("search-clear")
            }
        }
        // The mark's tile sits as far from the bar's edge as from its top and bottom.
        .padding(.leading, readable != nil ? (height - SongsLinkBarMark.size) / 2 : 16)
        .padding(.trailing, state.query.isEmpty ? 16 : 6)
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .onChange(of: focused) { _, now in
            if now {
                state.barEditing = true
                state.linkBeforeEdit = state.linkInQuery != nil ? state.query : nil
                return
            }
            state.endBarEditing()
            editingEnded()
        }
        // A tap outside the bar ends the editing of a link.
        .onChange(of: state.barEditing) { _, now in
            if !now, focused { focused = false }
        }
    }
}

/// The red dot on the gear, and on the glass button while it is closed, while the Mac doesn't answer or refuses the
/// pairing key. Search and the glass button have it too while an album that was added stopped or failed.
private struct SongsReminderDot: View {
    var body: some View {
        Circle()
            .fill(Theme.failed)
            .frame(width: 9, height: 9)
            .padding(1.5)
            .background(Theme.background, in: .circle)
            .offset(x: -6, y: 6)
            .transition(.scale.combined(with: .opacity))
    }
}

/// While a link in the search bar is edited, a tap or a drag anywhere else on the songs face only ends the editing, so the
/// tap that hides the keyboard never plays or downloads the song under it.
struct SongsEditCatcher: View {
    let state: SongsState

    var body: some View {
        if state.barEditing, state.linkBeforeEdit != nil {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { state.barEditing = false }
                .gesture(DragGesture(minimumDistance: 6).onChanged { _ in state.barEditing = false })
                .accessibilityHidden(true)
        }
    }
}

/// While the glass controls are open, a tap or a drag anywhere else on the songs face closes them.
struct SongsControlsCatcher: View {
    let state: SongsState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if state.controlsOpen {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { close() }
                .gesture(DragGesture(minimumDistance: 6).onChanged { _ in close() })
                .accessibilityHidden(true)
        }
    }

    private func close() {
        guard state.controlsOpen else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .bouncy(duration: 0.42, extraBounce: 0.05)) { state.controlsOpen = false }
    }
}

/// A link in the search bar while nobody edits it: its title, and under it the site and what the link holds.
private struct SongsLinkBarLabel: View {
    let url: URL
    let state: SongsState

    var body: some View {
        let title = Self.title(of: url, state)
        VStack(alignment: .leading, spacing: 1) {
            Text(title ?? "Reading link…")
                .themeFont(15, .semibold)
                .foregroundStyle(title == nil ? Theme.muted.opacity(0.6) : Theme.ink)
            Text("\(CopiedLink.site(of: url)) · \(Self.kind(of: url, state))")
                .themeFont(12)
                .foregroundStyle(Theme.muted.opacity(0.75))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The title of the song or the list once the link is read. A link that couldn't be read shows its site instead.
    static func title(of url: URL, _ state: SongsState) -> String? {
        switch state.lookup {
        case let .ready(details): details.song?.title ?? details.title
        case .reading: nil
        default: CopiedLink.site(of: url)
        }
    }

    /// What the link holds: a song once the link is read as one, else what its address says.
    static func kind(of url: URL, _ state: SongsState) -> String {
        if case let .ready(details) = state.lookup { return details.song != nil ? "Track" : CopiedLink.kind(of: url, list: true) }
        return CopiedLink.kind(of: url)
    }

    static func spoken(_ url: URL, _ state: SongsState) -> String {
        "\(title(of: url, state) ?? "Reading link"), \(CopiedLink.site(of: url)), \(kind(of: url, state))"
    }
}

/// The site's mark on a faint tile of its colour, as tall as the two lines beside it.
private struct SongsLinkBarMark: View {
    static let size: CGFloat = 34
    let site: String

    var body: some View {
        let tag = LinkTagPill(site: site)
        ZStack {
            // Concentric with the bar's capsule: the tile sits as far from the bar's edge as from its top and bottom,
            // so its corners take the bar's radius less that gap, which makes it round, like the ✕ at the other end.
            Circle()
                .fill(tag.hue.map(Theme.tagTint) ?? Theme.fill)
            if let mark = tag.mark {
                Image(mark)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: SongsFloatingControls.linkSymbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.7))
            }
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityHidden(true)
    }
}
