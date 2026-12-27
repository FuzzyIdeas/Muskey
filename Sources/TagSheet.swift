import AppKit
import SwiftUI
import UniformTypeIdentifiers
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Tags")

/// What the tag sheet shows: the tags of songs of the library, or an album that downloads from a link.
@MainActor final class TagSheetModel: ObservableObject {
    enum Kind: Equatable {
        /// ⌘I: songs of the library, saved with ⌘↩.
        case edit
        /// An album that an older version downloaded into Downloads, whose songs wait until Keep. The id of its job.
        case review(String)
        /// An album of Add Album that downloads into the library, saved with ⌘↩ once its songs are written. The id of
        /// its job.
        case adding(String)
    }

    @Published var table: TagTableModel
    @Published var title: String
    @Published var kind: Kind
    /// A short note on the footer: Unsaved changes, Saving 12 songs.
    @Published var notice: String?
    /// Songs of an album that downloads that are done, and every song of the album, also the ones that the library has.
    @Published var downloaded = 0
    @Published var total = 0
    /// Songs that the add wrote, which Keep keeps.
    @Published var written = 0
    /// Songs of the album that failed to download, which Retry downloads again.
    @Published var failed = 0
    /// The album's add ended, so Save writes its songs, or Keep keeps the songs that wait in Downloads.
    @Published var ready = false
    /// Escape was pressed once over changes that aren't saved.
    var warned = false
    /// What the file name, the page and Noiseblend suggest for the inspector's fields, each with Use.
    @Published var suggestions: [TagSuggest.Suggestion] = []

    init(table: TagTableModel, title: String, kind: Kind = .edit) {
        self.table = table
        self.title = title
        self.kind = kind
    }

    /// The values that the suggestions give a field, once each, surest source first: the value that the field shows
    /// dimmed, the one that Use fills in, and the items of the menu of suggested values. None for a field that can't be
    /// edited.
    func alternatives(_ cell: TagCell) -> [TagSuggest.Alternative] {
        guard table.editable(cell) else { return [] }
        return TagSuggest.alternatives(suggestions) { TagSheetView.text(of: cell.field, in: $0) }
    }

    /// What the end of a field offers from the suggestions: nothing while the field is typed into.
    func offer(_ cell: TagCell) -> TagOffer {
        guard table.editing != cell else { return .none }
        let alternatives = alternatives(cell)
        guard let surest = alternatives.first else { return .none }
        let held = TagEdit.clean(table.value(cell))
        if held.isEmpty, !table.mixed(cell) { return .use(surest, more: alternatives.count > 1) }
        return table.mixed(cell) || alternatives.contains { $0.text != held } ? .others : .none
    }

    var review: Bool { if case .review = kind { true } else { false } }
    /// ⌘I's sheet of one song or of an album, which shows its fields as an inspector: their names in a column and the
    /// values beside them.
    var inspects: Bool { kind == .edit && table.stacked }
    /// The add of an album that downloads.
    var jobID: String? {
        switch kind {
        case .edit: nil
        case let .review(id), let .adding(id): id
        }
    }
    /// An album that downloads: each row shows how its song downloads.
    var downloads: Bool { if case .edit = kind { false } else { true } }

    var saveTitle: String {
        if review { return written > 0 ? "Keep \(written) \(written == 1 ? "Song" : "Songs")" : "Keep" }
        let count = table.changedRows.count
        return count == 0 ? "Save" : "Save \(count) \(count == 1 ? "Song" : "Songs")"
    }

    /// Save works without edits too, and only closes the sheet then, since people press Save after looking over the
    /// tags rather than Close.
    var canSave: Bool {
        switch kind {
        case .edit: !table.busy
        case .review, .adding: ready && !table.busy
        }
    }
}

/// The tag sheet over the library window: ⌘I on an album or on songs, or the album that Add Album downloads. It stays
/// over the library until ⌘↩ saves or Escape closes it, and the HUD's keys stay off while it shows.
@MainActor final class TagSheet: NSObject, NSWindowDelegate {
    static let shared = TagSheet()

    var onShown: (Bool) -> Void = { _ in }
    /// Keep of a review: the typed tags were written into the album's waiting songs.
    var onKeepAlbum: (String) -> Void = { _ in }
    /// Remove of a review: the album's songs go and its download stops.
    var onRemoveAlbum: (String) -> Void = { _ in }
    /// Save of an album that downloaded into the library: the library shows the album, by a file of it, or by the
    /// album's name, its artist and the titles of its songs that the library had.
    var onShowAlbum: (_ file: URL?, _ album: String, _ artist: String, _ titles: [String]) -> Void = { _, _, _, _ in }

    static let width: CGFloat = 760
    static let margin: CGFloat = 20
    static let headerHeight: CGFloat = 112
    static let titleHeight: CGFloat = 46
    /// The title row of Singles or Live as a whole, which has the shelf's cover before the title.
    static let shelfTitleHeight: CGFloat = 72
    static let shelfCoverSize: CGFloat = 52
    /// The notice and the buttons. The sheet shows no key hints, since its keys are the usual ones of a table.
    static let footerHeight: CGFloat = 46

    private(set) var sheet: TagSheetModel?
    private var panel: TagSheetPanel?
    private weak var parent: NSWindow?

    var isShown: Bool { panel?.isVisible == true }

    static let inspectorRow: CGFloat = 30
    static let inspectorPadding: CGFloat = 14
    static let coverSize: CGFloat = 86
    /// Wide enough for "Album", the longest name in the column.
    static let nameWidth: CGFloat = 46

    /// The fields' rows of the inspector.
    static func inspectorRows(_ table: TagTableModel) -> Int {
        table.suggestedCells.count
    }

    /// The cover beside the block of fields. A suggestion sits inside its field, so it never changes the height.
    static func inspectorHeight(for sheet: TagSheetModel) -> CGFloat {
        let fields = CGFloat(inspectorRows(sheet.table)) * inspectorRow
        return max(coverSize, fields) + inspectorPadding * 2
    }

    static func height(for sheet: TagSheetModel) -> CGFloat {
        if sheet.inspects {
            var height = inspectorHeight(for: sheet)
            if sheet.table.mode == .album {
                height += 1 + TagGrid.headerHeight + 1 + CGFloat(max(min(sheet.table.rows.count, 12), 3)) * TagGrid.rowHeight + 8
            }
            return height + 1 + footerHeight
        }
        let top = sheet.table.mode == .album ? headerHeight : sheet.table.onShelf ? shelfTitleHeight : titleHeight
        let rows = CGFloat(max(min(sheet.table.rows.count, 12), 3)) * TagGrid.rowHeight
        return top + 1 + TagGrid.headerHeight + 1 + rows + 8 + 1 + footerHeight
    }

    /// Shows the sheet over `window`, the library window, or in the middle of the screen without one.
    func show(_ sheet: TagSheetModel, over window: NSWindow?) {
        if isShown { close(force: true) }
        self.sheet = sheet
        sheet.table.log = { log.info("\($0, privacy: .public)") }
        let size = CGSize(width: Self.width + Self.margin * 2, height: Self.height(for: sheet) + Self.margin * 2)
        let panel = TagSheetPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.delegate = self
        panel.tags = sheet
        panel.actions = actions
        panel.contentView = FirstClickHostingView(rootView: TagSheetView(sheet: sheet, table: sheet.table, actions: actions))
        self.panel = panel
        parent = window
        panel.show(over: window, margin: Self.margin) { [weak self] in self?.panel === panel }
        onShown(true)
        log.info("tag sheet: \(sheet.table.rows.count) songs\(sheet.downloads ? " of an album that downloads" : "", privacy: .public)")
        // The grid may not exist yet, so the request stays until it is in the panel.
        sheet.table.gridWantsFocus = true
        DispatchQueue.main.async { sheet.table.focusGrid() }
    }

    /// The table grew or shrank, as an album's page names its songs.
    func resize() {
        guard let panel, let sheet else { return }
        let height = Self.height(for: sheet) + Self.margin * 2
        guard abs(panel.frame.height - height) > 1 else { return }
        var frame = panel.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }

    func close(force: Bool = false) {
        guard let panel else { return }
        if !force, let sheet, sheet.table.hasChanges, !sheet.review, !sheet.warned {
            sheet.warned = true
            sheet.notice = "Unsaved changes"
            return
        }
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        // An album in the library that finished needs its sheet no more.
        if let sheet, case let .adding(id) = sheet.kind, sheet.ready { TagEditorApp.forgetReview(id) }
        sheet = nil
        onShown(false)
        parent?.makeKeyAndOrderFront(nil)
        log.info("tag sheet closed")
    }

    func windowDidResignKey(_: Notification) {}

    private var actions: TagGridActions {
        TagGridActions(
            save: { [weak self] in self?.save() },
            escape: { [weak self] in self?.close() },
            remove: { [weak self] in self?.remove() },
            undoSaved: { [weak self] in self?.undoSaved() },
            pasteImage: { [weak self] data in self?.setCover(data) }
        )
    }

    func setCover(_ data: Data, joining step: Int? = nil) {
        guard let sheet, sheet.table.mode == .album || sheet.inspects || sheet.table.onShelf else { return }
        if !sheet.table.setCover(data, joining: step) { sheet.notice = "That image can't be read" }
    }

    /// ⌘↩: writes the changes, or keeps the album of a review.
    func save() {
        guard let sheet else { return }
        sheet.table.endEditing()
        if case let .review(id) = sheet.kind {
            guard sheet.ready else { return }
            return keepReview(id, sheet)
        }
        // The songs of an album in the library are saved once they are all written.
        if case .adding = sheet.kind, !sheet.ready { return }
        let edits = sheet.table.edits()
        guard !edits.isEmpty else {
            close(force: true)
            return showAlbum(of: sheet)
        }
        sheet.table.busy = true
        sheet.notice = "Saving \(edits.count) \(edits.count == 1 ? "song" : "songs")"
        Task { @MainActor in
            let result = await TagEdit.apply(edits)
            sheet.table.saved(result)
            sheet.table.busy = false
            sheet.notice = nil
            log.info("tag sheet: saved \(result.done.count) songs, \(result.failed.count) not written")
            if result.failed.isEmpty, self.sheet === sheet {
                close(force: true)
                showAlbum(of: sheet)
            }
        }
    }

    /// Save of an album that downloaded into the library shows the album in the library, with the files that the save
    /// moved the songs to.
    private func showAlbum(of sheet: TagSheetModel) {
        guard case .adding = sheet.kind else { return }
        let table = sheet.table
        onShowAlbum(table.rows.lazy.compactMap(\.url).first, table.albumValue(.album) ?? sheet.title, table.albumValue(.artist) ?? table.rows.first?.value(.artist) ?? "",
                    table.rows.filter { $0.download == .skipped }.map { $0.value(.title) })
    }

    /// The typed tags go into the album's waiting songs, then the songs move into the library.
    private func keepReview(_ id: String, _ sheet: TagSheetModel) {
        let edits = sheet.table.edits()
        sheet.table.busy = true
        sheet.notice = "Keeping \(sheet.written) \(sheet.written == 1 ? "song" : "songs")"
        Task { @MainActor in
            if !edits.isEmpty {
                let result = await TagEdit.apply(edits, move: false)
                sheet.table.saved(result)
                guard result.failed.isEmpty else {
                    sheet.table.busy = false
                    sheet.notice = nil
                    return
                }
            }
            sheet.table.busy = false
            sheet.notice = nil
            onKeepAlbum(id)
            if self.sheet === sheet { close(force: true) }
        }
    }

    /// Retry of the song of a row that failed, or of every song that failed: they download again into the album, and
    /// the other rows stay as they are, with what was typed into them.
    func retry(_ rowID: String? = nil) {
        guard let sheet, let job = sheet.jobID else { return }
        let song = rowID.flatMap { Int($0.dropFirst(job.count + 1)) }
        if AlbumAdder.shared.retry(job, songs: song.map { [$0] }) {
            log.info("tag sheet: retry of \(song.map { "song \($0 + 1)" } ?? "every song that failed", privacy: .public)")
        } else {
            log.error("tag sheet: the album's add can't retry its songs any more")
        }
    }

    private func remove() {
        guard let sheet, case let .review(id) = sheet.kind else { return }
        onRemoveAlbum(id)
        close(force: true)
    }

    private func undoSaved() {
        guard let sheet, !sheet.review else { return }
        Task { @MainActor in
            guard let result = await TagEdit.undo() else { return }
            log.info("tag sheet: took back the last save of \(result.done.count) songs")
            sheet.table.saved(result)
        }
    }
}

extension NSPanel {
    /// Shows a sheet under the title bar of `window`, the library, or in the middle of the screen without one. `margin` is
    /// the room for the shadow around its glass, which may reach past the edges of the screen. `shown` is false once
    /// another sheet took its place.
    @MainActor func show(over window: NSWindow?, margin: CGFloat, while shown: @escaping @MainActor () -> Bool) {
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        let size = frame.size
        var origin: NSPoint
        if let window {
            origin = NSPoint(x: window.frame.midX - size.width / 2, y: window.frame.maxY - 40 - size.height + margin)
        } else {
            let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            level = .floating
        }
        if let visible = (window?.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX - margin), visible.maxX - size.width + margin)
            origin.y = min(max(origin.y, visible.minY - margin), visible.maxY - size.height + margin)
        }
        setFrame(NSRect(origin: origin, size: size), display: false)
        NSApp.takeFocus()
        // ⌘I over the HUD works with another app in front, and the library then stayed behind that app's windows with
        // the sheet on it. The library comes to the front with the sheet, and Muskey asks once more when macOS kept the
        // other app in front.
        window?.orderFrontRegardless()
        window?.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, shown(), NSWorkspace.shared.frontmostApplication != .current else { return }
            NSApp.takeFocus()
            window?.orderFrontRegardless()
            makeKeyAndOrderFront(nil)
        }
    }
}

extension NSEvent {
    /// What an editing shortcut does in the field of a panel, in case the main menu doesn't answer it.
    var editingAction: Selector? {
        switch (modifierFlags.intersection(.deviceIndependentFlagsMask), charactersIgnoringModifiers?.lowercased()) {
        case (.command, "v"): #selector(NSText.paste(_:))
        case (.command, "c"): #selector(NSText.copy(_:))
        case (.command, "x"): #selector(NSText.cut(_:))
        case (.command, "a"): #selector(NSText.selectAll(_:))
        case (.command, "z"): Selector(("undo:"))
        case ([.command, .shift], "z"): Selector(("redo:"))
        default: nil
        }
    }

    /// ⌘↩, with Return or the Enter key of the keypad.
    var isCommandReturn: Bool {
        let flags = modifierFlags.intersection(.deviceIndependentFlagsMask)
        return (flags == .command || flags == [.command, .numericPad]) && (keyCode == 36 || keyCode == 76)
    }
}

/// Takes the keyboard as a borderless panel. ⌘↩ saves from the field of a cell too, and the editing shortcuts reach
/// the field in case the main menu doesn't answer them.
final class TagSheetPanel: NSPanel {
    var tags: TagSheetModel?
    var actions = TagGridActions()

    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.isCommandReturn {
            MainActor.assumeIsolated {
                tags?.table.endEditing()
                actions.save()
            }
            return true
        }
        if firstResponder is NSTextView {
            if let action = event.editingAction, NSApp.sendAction(action, to: nil, from: self) { return true }
        } else if let tags, event.modifierFlags.contains(.command) {
            if MainActor.assumeIsolated({ TagGridKeys.handle(event, model: tags.table, actions: actions) }) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_: Any?) {
        MainActor.assumeIsolated { actions.escape() }
    }
}

/// What the end of an inspector field offers from the suggestions.
enum TagOffer: Equatable {
    case none
    /// An empty field: the surest value dimmed in it, with Use, and a menu of the other values when there are more.
    case use(TagSuggest.Alternative, more: Bool)
    /// A field that holds a value, or Mixed, while a suggestion gives another one: a tag icon that opens the menu.
    case others

    /// The width of the pill or the icon at the end of the field.
    @MainActor var width: CGFloat {
        switch self {
        case .none: 0
        case let .use(_, more): more ? TagSuggestPill.split : TagSuggestPill.use
        case .others: TagSuggestPill.icon
        }
    }

    /// The room that the field's text leaves for the pill or the icon, with a gap before it.
    @MainActor var room: CGFloat { self == .none ? 0 : width + 4 }
}

/// The sizes of the Use pill, the split pill and the tag icon at the end of a field, which their drawing and the room
/// that the field's text leaves them share.
@MainActor enum TagSuggestPill {
    static let height: CGFloat = 20
    static let divider: CGFloat = 1
    static let chevronHalf: CGFloat = 20
    static let icon: CGFloat = 22
    static var useText: CGFloat { TagGrid.textWidth("Use", size: 11, weight: .semibold) }
    /// Use alone, with 10 points on each side.
    static var use: CGFloat { useText + 20 }
    /// The Use half of the split pill, with less room after it, before the divider.
    static var useHalf: CGFloat { useText + 17 }
    static var split: CGFloat { useHalf + divider + chevronHalf }
}

// MARK: The view

struct TagSheetView: View {
    @ObservedObject var sheet: TagSheetModel
    @ObservedObject var table: TagTableModel
    var actions = TagGridActions()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.renderingPreview) private var renderingPreview
    @State private var coverTargeted = false
    @State private var pickingCover = false
    /// The suggested cover that Use took, which the tile no longer offers.
    @State private var usedCover: URL?

    private var palette: Palette { Palette.of(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            if sheet.inspects {
                inspector
                if table.mode == .album {
                    Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 1)
                    grid
                }
            } else {
                if table.mode == .album { header } else { titleRow }
                Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 1)
                grid
            }
            Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 1)
            footer
        }
        .frame(width: TagSheet.width, height: TagSheet.height(for: sheet))
        .modifier(HUDBackground(tint: .current, scheme: colorScheme))
        .padding(TagSheet.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var grid: some View {
        TagGridView(model: table, palette: palette, width: TagSheet.width - 16, review: sheet.downloads, retry: { TagSheet.shared.retry($0) },
                    actions: actions)
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
    }

    // MARK: Inspector

    /// The cover, then the fields in a block beside it: each row names its field in a column, with the value beside the
    /// name, and the suggested values inside the field.
    private var inspector: some View {
        HStack(alignment: .top, spacing: 16) {
            cover
            block {
                ForEach(Array(table.suggestedCells.enumerated()), id: \.element) { index, cell in
                    inspectorRow(cell, first: index == 0)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, TagSheet.inspectorPadding)
        .frame(height: TagSheet.inspectorHeight(for: sheet), alignment: .top)
        // One song has no table, so the keys of its fields go to a grid input of no size, which takes no clicks.
        .background(alignment: .topLeading) {
            if !renderingPreview, table.mode != .album {
                TagGridInput(model: table, layout: TagGrid.layout(table, width: 0, review: false), actions: actions)
                    .frame(width: 0, height: 0)
            }
        }
    }

    private func block(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.ink.opacity(colorScheme == .light ? 0.05 : 0.06)))
    }

    /// The line between two rows of a block, which starts at the values.
    private var separator: some View {
        Rectangle()
            .fill(palette.ink.opacity(0.08))
            .frame(height: 1)
            .padding(.leading, TagSheet.nameWidth + 16)
    }

    private func name(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .foregroundStyle(palette.muted)
            .lineLimit(1)
            .frame(width: TagSheet.nameWidth, alignment: .trailing)
    }

    private func inspectorRow(_ cell: TagCell, first: Bool) -> some View {
        HStack(spacing: 8) {
            let offer = sheet.offer(cell)
            if cell.field == .album {
                // The menu sits over the end of the field, outside the clicks that pick the field.
                TagAlbumField(model: table, cell: cell, palette: palette, size: 12.5, lead: TagSheet.nameWidth + 8, reserved: offer.room) { inset in
                    suggestedField(cell, offer: offer, inset: inset)
                }
            } else {
                suggestedField(cell, offer: offer, inset: 0)
            }
            if cell.field == .title, let row = cell.row, table.rows.indices.contains(row), let failure = table.rows[row].failure {
                Text(failure)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(StripColors.text(.red, colorScheme))
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .frame(height: 20)
                    .background(Capsule().fill(StripColors.tint(.red, strong: false, colorScheme)))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: TagSheet.inspectorRow)
        .overlay(alignment: .top) { if !first { separator } }
    }

    /// A field's name and its value, which a click selects and a double click opens for typing.
    private func inspectorField(_ cell: TagCell, inset: CGFloat, placeholder: String? = nil) -> some View {
        HStack(spacing: 8) {
            name(cell.field == .track ? "Track" : cell.field.title)
            TagCellView(model: table, cell: cell, palette: palette, plain: true, trailingInset: inset, placeholder: placeholder)
                .frame(height: 24)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            table.click(cell)
            table.beginEdit()
        }
        .simultaneousGesture(TapGesture().onEnded {
            let flags = NSEvent.modifierFlags
            table.click(cell, shift: flags.contains(.shift), command: flags.contains(.command))
            table.focusGrid()
        })
        .contextMenu { cellMenu(cell) }
    }

    /// Copy, Paste and Clear for the field that was right-clicked, as the table's menu has them.
    @ViewBuilder private func cellMenu(_ cell: TagCell) -> some View {
        Button("Copy") {
            if !table.selection.contains(cell) { table.click(cell) }
            TagGridKeys.copy(table)
        }
        Button("Paste") {
            if !table.selection.contains(cell) { table.click(cell) }
            TagGridKeys.paste(table, actions: actions)
        }
        Button("Clear") {
            if !table.selection.contains(cell) { table.click(cell) }
            table.clearSelection()
        }
    }

    /// A field's value in a suggestion, nil when the suggestion has none. A year is only its four digits.
    static func text(of field: TagField, in change: TagEdit.Change) -> String? {
        guard let text = field.value(of: change)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return text
    }

    /// Where a suggestion comes from, for the help of its Use pill.
    static func source(_ source: TagSuggest.Suggestion.Source) -> String {
        switch source {
        case .fileName: "From the file name"
        case .page: "From the web page"
        case .noiseblend: "From Noiseblend"
        case .model: "From the language model"
        case .cleaned: "From the cleaned title"
        }
    }

    /// A field with what the suggestions offer at its end. An empty field shows the surest value dimmed where the value
    /// goes, with Use, and with a menu of the other values when there are more. A field that holds a value, or Mixed,
    /// shows only a tag icon with that menu, when a suggestion gives another value.
    private func suggestedField(_ cell: TagCell, offer: TagOffer, inset: CGFloat) -> some View {
        // The chevron of a year's menu stays at the end of the field, after the pill or the icon.
        let end = inset + TagGrid.yearChevron(table, cell)
        // An empty Year shows None, the first item of its menu, unless a suggested year is dimmed there.
        let suggesting = if case .use = offer { true } else { false }
        let magic = TagSuggest.canClean && [.title, .artist].contains(cell.field) && (cell.row != nil || cell.field == .artist)
        let wand: CGFloat = magic ? TagSheetWand.width : 0
        return inspectorField(cell, inset: inset + offer.room + wand, placeholder: Self.noYear(table, cell) && !suggesting ? "None" : nil)
            .overlay(alignment: .leading) {
                if case let .use(surest, _) = offer {
                    Text(surest.text)
                        .font(.system(size: 12.5, weight: cell.field == .title ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(palette.ink.opacity(0.36))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, TagSheet.nameWidth + 8 + 7)
                        .padding(.trailing, end + offer.room + wand + 7)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .trailing) {
                Group {
                    switch offer {
                    case .none: EmptyView()
                    case let .use(surest, more):
                        if more {
                            splitPill(surest, cell: cell)
                        } else {
                            usePill(help: Self.source(surest.sources[0]), label: useLabel(cell)) { use(surest.text, in: cell) }
                        }
                    case .others: tagIcon(cell)
                    }
                }
                .padding(.trailing, end + 4 + wand)
            }
            .overlay(alignment: .trailing) {
                if magic {
                    // After a cleanup changed the field, an arrow takes the wand's place and puts back the value from
                    // before, which the field shows at its end.
                    if let original = table.cleanedOriginal(cell), !table.cleaning.contains(where: { $0.field == cell.field }) {
                        TagSheetWand(label: TagGrid.restoreHelp(cell.field, original), symbol: "arrow.uturn.backward", palette: palette) { [table] in
                            table.restoreCleaned([cell])
                        }
                        .padding(.trailing, end + 2)
                    } else {
                        TagSheetWand(label: "Clean up the \(cell.field.title.lowercased()) (⌘Z to undo)", working: table.cleaning.contains { $0.field == cell.field && (cell.row == nil || $0.row == cell.row) },
                                     palette: palette) { [table] in Task { await table.clean([cell.field], rows: cell.row.map { [$0] }) } }
                            .padding(.trailing, end + 2)
                    }
                }
            }
            .overlay(alignment: .trailing) { yearChevron(cell) }
    }

    /// The click area of the chevron at the end of a year field, outside the field's own clicks, which opens the menu of
    /// years. The field draws the chevron.
    @ViewBuilder private func yearChevron(_ cell: TagCell) -> some View {
        if TagGrid.yearChevron(table, cell) > 0 {
            Button {
                if !table.selection.contains(cell) { table.click(cell) }
                table.openYearMenu(cell)
            } label: {
                Color.clear
                    .frame(width: TagGrid.yearChevronHit)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityLabel("Year")
            .accessibilityValue(table.year(at: cell).map { $0.isEmpty ? "None" : $0 } ?? "Mixed")
        }
    }

    /// A Year field that can be edited, whose menu has None as its pick. The cells of the songs' table stay empty.
    private static func noYear(_ table: TagTableModel, _ cell: TagCell) -> Bool {
        TagGrid.yearChevron(table, cell) > 0 && table.year(at: cell) == ""
    }

    private func useLabel(_ cell: TagCell) -> String {
        "Use the suggested \(cell.field == .track ? "track" : cell.field.title.lowercased())"
    }

    private func use(_ text: String, in cell: TagCell) {
        table.set(text, cells: [cell])
        table.focusGrid()
    }

    private func usePill(help: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("Use")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
                .frame(width: TagSuggestPill.use, height: TagSuggestPill.height)
                .background(Capsule().fill(palette.ink.opacity(0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .accessibilityLabel(label)
    }

    /// Use for the surest value, and a chevron after a thin divider that opens the menu of every suggested value.
    private func splitPill(_ surest: TagSuggest.Alternative, cell: TagCell) -> some View {
        HStack(spacing: 0) {
            Button { use(surest.text, in: cell) } label: {
                Text("Use")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .padding(.leading, 2)
                    .frame(width: TagSuggestPill.useHalf, height: TagSuggestPill.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(Self.source(surest.sources[0]))
            .accessibilityLabel(useLabel(cell))
            Rectangle()
                .fill(palette.ink.opacity(0.18))
                .frame(width: TagSuggestPill.divider, height: 12)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(palette.ink.opacity(0.7))
                .padding(.trailing, 2)
                .frame(width: TagSuggestPill.chevronHalf, height: TagSuggestPill.height)
                .accessibilityHidden(true)
                .overlay { suggestionsMenu(cell, label: "More suggested values") }
        }
        .background(Capsule().fill(palette.ink.opacity(0.1)))
    }

    /// The tag icon at the end of a field that holds a value, which opens the menu of suggested values.
    private func tagIcon(_ cell: TagCell) -> some View {
        Image(systemName: "tag")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(palette.muted)
            .frame(width: TagSuggestPill.icon, height: TagSuggestPill.height)
            .accessibilityHidden(true)
            .overlay { suggestionsMenu(cell, label: "Suggested values") }
    }

    /// The AppKit view over the chevron or the tag icon that shows the menu, since only an AppKit menu shows each value's
    /// sources under it. ImageRenderer draws no AppKit view, so renders show only the glyph.
    @ViewBuilder private func suggestionsMenu(_ cell: TagCell, label: String) -> some View {
        if !renderingPreview {
            TagMenuButton(label: label) { [sheet, table] in Self.suggestionsMenu(sheet: sheet, table: table, cell: cell) }
        }
    }

    /// One item for each suggested value of the field, surest first, with the names of its sources under it, and a
    /// checkmark on the value that the field holds. A pick writes the value into the field.
    static func suggestionsMenu(sheet: TagSheetModel, table: TagTableModel, cell: TagCell) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let held = table.mixed(cell) ? nil : TagEdit.clean(table.value(cell))
        for alternative in sheet.alternatives(cell) {
            let item = TagMenuItem(alternative.text) {
                table.set(alternative.text, cells: [cell])
                table.focusGrid()
            }
            item.subtitle = alternative.sourceNames
            item.state = alternative.text == held ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            cover
            VStack(alignment: .leading, spacing: 8) {
                field(.album, width: nil)
                HStack(spacing: 10) {
                    field(.year, width: TagGrid.yearField)
                    Spacer(minLength: 0)
                    if sheet.downloads {
                        HStack(spacing: 6) {
                            reviewCount
                            if sheet.failed > 0 { failedSongs }
                        }
                        .frame(height: 42, alignment: .bottom)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(height: TagSheet.headerHeight, alignment: .top)
    }

    private var reviewCount: some View {
        Text("\(sheet.downloaded) of \(sheet.total) songs")
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 9)
            .frame(height: 20)
            .background(Capsule().fill(palette.ink.opacity(0.07)))
            .fixedSize()
    }

    /// The songs that failed, in red, with Retry beside them, which downloads them again.
    private var failedSongs: some View {
        HStack(spacing: 6) {
            Text("\(sheet.failed) failed")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(StripColors.text(.red, colorScheme))
                .padding(.horizontal, 9)
                .frame(height: 20)
                .background(Capsule().fill(StripColors.tint(.red, strong: false, colorScheme)))
                .fixedSize()
            Button { TagSheet.shared.retry() } label: {
                Text("Retry")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 20)
                    .background(Capsule().fill(palette.ink.opacity(0.08)))
                    .contentShape(Capsule())
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Download the failed songs again")
        }
    }

    private var titleRow: some View {
        HStack(spacing: 12) {
            if table.onShelf { cover(side: TagSheet.shelfCoverSize) }
            Text(sheet.title)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 18)
        .frame(height: table.onShelf ? TagSheet.shelfTitleHeight : TagSheet.titleHeight)
    }

    /// The cover of the surest suggestion that has one, while the songs have none.
    private var suggestedCover: URL? {
        guard table.coverImage == nil, let url = TagSuggest.surest(sheet.suggestions, having: { _ in true }, cover: true)?.cover, url != usedCover else { return nil }
        return url
    }

    private var cover: some View { cover(side: TagSheet.coverSize) }

    @ViewBuilder private func cover(side: CGFloat) -> some View {
        let tile = ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.ink.opacity(0.07))
            if let image = table.coverImage {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else if let url = suggestedCover {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fill).opacity(0.4)
                } placeholder: {
                    Image(systemName: "photo")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(palette.muted.opacity(0.6))
                }
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(palette.muted.opacity(0.6))
            }
            if table.cover != nil || table.rows.contains(where: \.coverChanged) {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(TagGrid.changed.opacity(0.9), lineWidth: 2)
            } else if coverTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.ink.opacity(0.4), lineWidth: 2)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if table.picksCover {
                Image(systemName: "photo.stack")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 20, height: 20)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .padding(side < TagSheet.coverSize ? 3 : 5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if table.picksCover { pickingCover = true } }
        .popover(isPresented: $pickingCover, arrowEdge: .leading) {
            AlbumCoverPicker(table: table) { pickingCover = false }
        }
        .help(table.picksCover ? "Choose the album cover, or drop or paste an image (⌘V)" : "Drop or paste an image to set the cover (⌘V)")
        .accessibilityLabel(table.picksCover ? "Album cover" : "Cover")
        .accessibilityAddTraits(table.picksCover ? .isButton : [])
        .overlay(alignment: .bottom) {
            if let url = suggestedCover, let suggestion = TagSuggest.surest(sheet.suggestions, having: { _ in true }, cover: true) {
                usePill(help: Self.source(suggestion.source), label: "Use the suggested cover") {
                    usedCover = url
                    Task { @MainActor in
                        guard let (data, _) = try? await URLSession.shared.data(from: url) else {
                            usedCover = nil
                            return
                        }
                        TagSheet.shared.setCover(data)
                    }
                }
                .padding(.bottom, 6)
            }
        }
        if renderingPreview {
            tile
        } else {
            tile.onDrop(of: [.image, .fileURL], isTargeted: $coverTargeted) { providers in
                TagSheetView.loadImage(providers) { data in TagSheet.shared.setCover(data) }
                return true
            }
        }
    }

    /// The image of a drop: an image file, or image data.
    static func loadImage(_ providers: [NSItemProvider], done: @escaping @MainActor (Data) -> Void) {
        guard let provider = providers.first else { return }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, let data = try? Data(contentsOf: url) else { return }
                Task { @MainActor in done(data) }
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data else { return }
                Task { @MainActor in done(data) }
            }
        }
    }

    private func field(_ field: TagField, width: CGFloat?) -> some View {
        let cell = TagCell(row: nil, field: field)
        return VStack(alignment: .leading, spacing: 3) {
            Text(field.title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.muted)
            if field == .album {
                TagAlbumField(model: table, cell: cell, palette: palette, size: 13) { inset in
                    headerCell(cell, inset: inset)
                }
            } else {
                headerCell(cell, inset: 0)
            }
        }
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
    }

    private func headerCell(_ cell: TagCell, inset: CGFloat) -> some View {
        TagCellView(model: table, cell: cell, palette: palette, boxed: true, trailingInset: inset, placeholder: Self.noYear(table, cell) ? "None" : nil)
            .frame(height: 26)
            .onTapGesture(count: 2) {
                table.click(cell)
                table.beginEdit()
            }
            .simultaneousGesture(TapGesture().onEnded {
                table.click(cell)
                table.focusGrid()
            })
            .overlay(alignment: .trailing) { yearChevron(cell) }
    }

    private var footer: some View {
        Group {
            if case .edit = sheet.kind { halves } else { buttons }
        }
        .padding(.horizontal, 16)
        .frame(height: TagSheet.footerHeight)
    }

    /// ⌘I's footer: Cancel and Save share the width, after the notice.
    private var halves: some View {
        HStack(spacing: 8) {
            if let notice = sheet.notice { SheetNotice(text: notice, palette: palette) }
            wideButton("Cancel", key: escape, cancel: true, enabled: true) { TagSheet.shared.close(force: true) }
            wideButton(sheet.saveTitle, key: "⌘↩", cancel: false, enabled: sheet.canSave) { actions.save() }
        }
    }

    /// A button of half the footer: Cancel tinted red, Save in the ink of the sheet's other buttons.
    private func wideButton(_ title: String, key: String, cancel: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
                if !key.isEmpty {
                    Text(key)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .opacity(0.6)
                }
            }
            .foregroundStyle(cancel ? StripColors.text(.red, colorScheme) : palette.ink.opacity(enabled ? 1 : 0.4))
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(Capsule().fill(cancel ? StripColors.tint(.red, strong: false, colorScheme) : palette.ink.opacity(enabled ? 0.14 : 0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Spacer(minLength: 0)
            if let notice = sheet.notice { SheetNotice(text: notice, palette: palette) }
            if sheet.review {
                // Close leaves the album downloading into Downloads, and Remove stops it and throws its songs away.
                button("Remove Album", key: "⌘⌫", primary: false, enabled: true) { actions.remove() }
                button("Close", key: escape, primary: false, enabled: true) { TagSheet.shared.close(force: true) }
            } else if sheet.downloads {
                // The album keeps downloading into the library after the sheet closes.
                button("Close", key: escape, primary: false, enabled: true) { TagSheet.shared.close() }
            } else {
                button("Cancel", key: escape, primary: false, enabled: true) { TagSheet.shared.close(force: true) }
            }
            button(sheet.saveTitle, key: "⌘↩", primary: true, enabled: sheet.canSave) { actions.save() }
        }
    }

    /// Escape cancels the edit of a cell while one is typed into, so the button that closes the sheet doesn't name it then.
    private var escape: String { table.editing == nil ? "esc" : "" }

    private func button(_ title: String, key: String, primary: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        SheetButton(title: title, key: key, primary: primary, enabled: enabled, palette: palette, action: action)
    }
}

/// A short note in the footer of a sheet over the library, such as Unsaved changes.
struct SheetNotice: View {
    let text: String
    let palette: Palette

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 9)
            .frame(height: 20)
            .background(Capsule().fill(palette.ink.opacity(0.07)))
            .fixedSize()
    }
}

/// A button in the footer of a sheet over the library, with its key after its name.
struct SheetButton: View {
    let title: String
    var key = ""
    var primary = false
    /// Tinted red, for a button that deletes.
    var deletes = false
    var enabled = true
    let palette: Palette
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
                if !key.isEmpty {
                    Text(key)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink.opacity(0.55))
                }
            }
            .foregroundStyle(deletes ? StripColors.text(.red, colorScheme) : palette.ink.opacity(enabled ? 1 : 0.4))
            .padding(.horizontal, 12)
            .frame(height: 26)
            // A disabled button keeps its pill, which the light glass would wash out with the whole button dimmed.
            .background(Capsule().fill(deletes ? StripColors.tint(.red, strong: false, colorScheme) : palette.ink.opacity(primary ? (enabled ? 0.14 : 0.08) : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .fixedSize()
    }
}

/// The wand that cleans up titles and artists with the language model, at the end of a field and in the footer. A
/// spinner takes its place while the model answers.
struct TagSheetWand: View {
    static let width: CGFloat = 20

    let label: String
    var working = false
    /// The wand, or the arrow that puts back what a cleanup replaced.
    var symbol = "wand.and.sparkles"
    let palette: Palette
    var size: CGFloat = 11
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if working {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: size, weight: .medium))
                        .foregroundStyle(palette.muted)
                }
            }
            .frame(width: Self.width + (size > 11 ? 8 : 0), height: TagSuggestPill.height + (size > 11 ? 8 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(working)
        .help(label)
        .accessibilityLabel(label)
    }
}
