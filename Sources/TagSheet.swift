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
    /// The notice and the buttons. The sheet shows no key hints, since its keys are the usual ones of a table.
    static let footerHeight: CGFloat = 46

    private(set) var sheet: TagSheetModel?
    private var panel: TagSheetPanel?
    private weak var parent: NSWindow?

    var isShown: Bool { panel?.isVisible == true }

    static let inspectorRow: CGFloat = 30
    static let inspectorPadding: CGFloat = 14
    static let coverSize: CGFloat = 86
    /// Wide enough for "Album artist" and "Noiseblend".
    static let nameWidth: CGFloat = 76

    /// The fields' rows of the inspector, with Release for a song that is the only one of its album.
    static func inspectorRows(_ table: TagTableModel) -> Int {
        table.suggestedCells.count + (table.releaseRows.isEmpty ? 0 : 1)
    }

    /// The cover beside the blocks of suggestions and fields.
    static func inspectorHeight(for sheet: TagSheetModel) -> CGFloat {
        let fields = CGFloat(inspectorRows(sheet.table)) * inspectorRow
        let suggestions = sheet.suggestions.isEmpty ? 0 : CGFloat(sheet.suggestions.count) * inspectorRow + 8
        return max(coverSize, fields + suggestions) + inspectorPadding * 2
    }

    static func height(for sheet: TagSheetModel) -> CGFloat {
        if sheet.inspects {
            var height = inspectorHeight(for: sheet)
            if sheet.table.mode == .album {
                height += 1 + TagGrid.headerHeight + 1 + CGFloat(max(min(sheet.table.rows.count, 12), 3)) * TagGrid.rowHeight + 8
            }
            return height + 1 + footerHeight
        }
        let top = sheet.table.mode == .album ? headerHeight : titleHeight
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
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.delegate = self
        panel.tags = sheet
        panel.actions = actions
        panel.contentView = FirstClickHostingView(rootView: TagSheetView(sheet: sheet, table: sheet.table, actions: actions))
        var origin: NSPoint
        if let window {
            origin = NSPoint(x: window.frame.midX - size.width / 2, y: window.frame.maxY - 40 - size.height + Self.margin)
        } else {
            let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            panel.level = .floating
        }
        if let visible = (window?.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX - Self.margin), visible.maxX - size.width + Self.margin)
            origin.y = min(max(origin.y, visible.minY - Self.margin), visible.maxY - size.height + Self.margin)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        self.panel = panel
        parent = window
        NSApp.takeFocus()
        // ⌘I over the HUD works with another app in front, and the library then stayed behind that app's windows with
        // the sheet on it. The library comes to the front with the sheet, and Muskey asks once more when macOS kept the
        // other app in front.
        window?.orderFrontRegardless()
        window?.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.panel === panel, NSWorkspace.shared.frontmostApplication != .current else { return }
            NSApp.takeFocus()
            window?.orderFrontRegardless()
            panel.makeKeyAndOrderFront(nil)
        }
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
        guard let sheet, sheet.table.mode == .album || sheet.inspects else { return }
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
        onShowAlbum(table.rows.lazy.compactMap(\.url).first, table.albumValue(.album) ?? sheet.title, table.albumValue(.albumArtist) ?? "",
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

/// Takes the keyboard as a borderless panel. ⌘↩ saves from the field of a cell too, and the editing shortcuts reach
/// the field in case the main menu doesn't answer them.
final class TagSheetPanel: NSPanel {
    var tags: TagSheetModel?
    var actions = TagGridActions()

    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command || flags == [.command, .numericPad], event.keyCode == 36 || event.keyCode == 76 {
            MainActor.assumeIsolated {
                tags?.table.endEditing()
                actions.save()
            }
            return true
        }
        if firstResponder is NSTextView {
            let action: Selector? = switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
            case (.command, "v"): #selector(NSText.paste(_:))
            case (.command, "c"): #selector(NSText.copy(_:))
            case (.command, "x"): #selector(NSText.cut(_:))
            case (.command, "a"): #selector(NSText.selectAll(_:))
            case (.command, "z"): Selector(("undo:"))
            case ([.command, .shift], "z"): Selector(("redo:"))
            default: nil
            }
            if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        } else if let tags, flags.contains(.command) {
            if MainActor.assumeIsolated({ TagGridKeys.handle(event, model: tags.table, actions: actions) }) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_: Any?) {
        MainActor.assumeIsolated { actions.escape() }
    }
}

// MARK: The view

struct TagSheetView: View {
    @ObservedObject var sheet: TagSheetModel
    @ObservedObject var table: TagTableModel
    var actions = TagGridActions()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.renderingPreview) private var renderingPreview
    @State private var coverTargeted = false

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

    /// The cover, then the suggestions and the fields in blocks beside it: each row names its field in a column, with
    /// the value beside the name.
    private var inspector: some View {
        HStack(alignment: .top, spacing: 16) {
            cover
            VStack(spacing: 8) {
                if !sheet.suggestions.isEmpty {
                    block {
                        ForEach(Array(sheet.suggestions.enumerated()), id: \.offset) { index, suggestion in
                            suggestionRow(suggestion, first: index == 0)
                        }
                    }
                }
                block {
                    ForEach(Array(table.suggestedCells.enumerated()), id: \.element) { index, cell in
                        inspectorRow(cell, first: index == 0)
                    }
                    if !table.releaseRows.isEmpty {
                        HStack(spacing: 8) {
                            name("Release")
                            releases(named: false)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: TagSheet.inspectorRow)
                        .overlay(alignment: .top) { separator }
                    }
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
            HStack(spacing: 8) {
                name(cell.field == .track ? "Track" : cell.field.title)
                TagCellView(model: table, cell: cell, palette: palette, plain: true)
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
            if cell.field == .album, table.releaseRows.isEmpty {
                shelves(named: false)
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

    static func source(_ source: TagSuggest.Suggestion.Source) -> String {
        switch source {
        case .fileName: "File name"
        case .page: "Web page"
        case .noiseblend: "Noiseblend"
        }
    }

    /// Where a suggestion comes from, the values that it fills, and Use, which fills them in as one step of ⌘Z.
    private func suggestionRow(_ suggestion: TagSuggest.Suggestion, first: Bool) -> some View {
        let values = table.suggestedCells.compactMap { cell -> String? in
            guard let value = cell.field.value(of: suggestion.change)?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
            return cell.field == .track ? "#\(value)" : value
        }
        return Button {
            let step = table.accept(suggestion.change)
            if let url = suggestion.cover {
                Task { @MainActor in
                    if let (data, _) = try? await URLSession.shared.data(from: url) { TagSheet.shared.setCover(data, joining: step) }
                }
            }
            table.focusGrid()
        } label: {
            HStack(spacing: 8) {
                name(Self.source(suggestion.source))
                Text(values.joined(separator: " · "))
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 7)
                Spacer(minLength: 8)
                Text("Use")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 20)
                    .background(Capsule().fill(palette.ink.opacity(0.1)))
            }
            .padding(.horizontal, 8)
            .frame(height: TagSheet.inspectorRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("Fill in the tags from \(Self.source(suggestion.source))")
        .overlay(alignment: .top) { if !first { separator } }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            cover
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    field(.album, width: 300)
                    field(.albumArtist, width: nil)
                }
                HStack(spacing: 10) {
                    field(.year, width: TagGrid.yearWidth(table.rows.map { TagField.year.value(of: $0.original) }, least: 90))
                    field(.genre, width: 200)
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
        HStack {
            Text(sheet.title)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 18)
        .frame(height: TagSheet.titleHeight)
    }

    @ViewBuilder private var cover: some View {
        let tile = ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.ink.opacity(0.07))
            if let image = table.coverImage {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(palette.muted.opacity(0.6))
            }
            if table.cover != nil {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(TagGrid.changed.opacity(0.9), lineWidth: 2)
            } else if coverTargeted {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.ink.opacity(0.4), lineWidth: 2)
            }
        }
        .frame(width: 86, height: 86)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help("Drop or paste an image to set the cover (⌘V)")
        .accessibilityLabel("Cover")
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
            TagCellView(model: table, cell: cell, palette: palette, boxed: true)
                .frame(height: 26)
                .onTapGesture(count: 2) {
                    table.click(cell)
                    table.beginEdit()
                }
                .simultaneousGesture(TapGesture().onEnded {
                    table.click(cell)
                    table.focusGrid()
                })
        }
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil)
    }

    private var footer: some View {
        Group {
            if case .edit = sheet.kind { halves } else { buttons }
        }
        .padding(.horizontal, 16)
        .frame(height: TagSheet.footerHeight)
    }

    /// ⌘I's footer: Cancel and Save share the width, after the notice and, for songs in a table, their Album pills.
    private var halves: some View {
        HStack(spacing: 8) {
            if !sheet.inspects {
                if !table.releaseRows.isEmpty { releases() } else { shelves() }
            }
            if let notice = sheet.notice { noticePill(notice) }
            wideButton("Cancel", key: escape, cancel: true, enabled: true) { TagSheet.shared.close(force: true) }
            wideButton(sheet.saveTitle, key: "⌘↩", cancel: false, enabled: sheet.canSave) { actions.save() }
        }
    }

    private func noticePill(_ notice: String) -> some View {
        Text(notice)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 9)
            .frame(height: 20)
            .background(Capsule().fill(palette.ink.opacity(0.07)))
            .fixedSize()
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
            if !table.releaseRows.isEmpty {
                releases()
            } else if case .edit = sheet.kind {
                shelves()
            }
            Spacer(minLength: 0)
            if let notice = sheet.notice {
                Text(notice)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 9)
                    .frame(height: 20)
                    .background(Capsule().fill(palette.ink.opacity(0.07)))
                    .fixedSize()
            }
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

    /// Singles and Live as the album of the selected songs, or of every song under the album's fields, which puts them
    /// on that shelf of their artist in the library. A picked pill takes them off again.
    /// `named` puts the name of the field before the pills, where no name column does it.
    @ViewBuilder private func shelves(named: Bool = true) -> some View {
        if table.albumFields.contains(.album) || table.columns.contains(.album) {
            HStack(spacing: 6) {
                if named {
                    Text("Album")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.muted)
                }
                ForEach(AlbumShelf.allCases, id: \.self) { shelf in
                    let on = table.onShelf(shelf)
                    Button {
                        table.toggleShelf(shelf)
                        table.focusGrid()
                    } label: {
                        Text(shelf.title)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(on ? palette.ink : palette.muted)
                            .padding(.horizontal, 9)
                            .frame(height: 20)
                            .background(Capsule().fill(palette.ink.opacity(on ? 0.16 : 0.06)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(table.shelfRows.isEmpty || table.busy)
                    .help(on ? "Take the songs out of \(shelf.title)"
                        : table.mode == .album ? "Move every song to \(shelf.title)" : "Move the selected songs to \(shelf.title)")
                    .accessibilityLabel("Album: \(shelf.title)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .fixedSize()
        }
    }

    /// Single, Live or Album for the only song of an album, in place of the shelves: an album that downloads with one
    /// song, or songs that are each the only song of their album. Single and Live put the song on that shelf of its
    /// artist and keep its album's name, and Album shows it as an album.
    private func releases(named: Bool = true) -> some View {
        HStack(spacing: 6) {
            if named {
                Text("Release")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.muted)
            }
            ForEach(AlbumShelfMark.allCases, id: \.self) { mark in
                let on = table.isRelease(mark)
                Button {
                    table.setRelease(mark)
                    table.focusGrid()
                } label: {
                    Text(mark.title)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(on ? palette.ink : palette.muted)
                        .padding(.horizontal, 9)
                        .frame(height: 20)
                        .background(Capsule().fill(palette.ink.opacity(on ? 0.16 : 0.06)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(table.busy)
                .help(mark.shelf.map { "Move the song to \($0.title)" } ?? "Show the song as an album")
                .accessibilityLabel("Release: \(mark.title)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    /// Escape cancels the edit of a cell while one is typed into, so the button that closes the sheet doesn't name it then.
    private var escape: String { table.editing == nil ? "esc" : "" }

    private func button(_ title: String, key: String, primary: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
                if !key.isEmpty {
                    Text(key)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink.opacity(0.55))
                }
            }
            .foregroundStyle(palette.ink.opacity(enabled ? 1 : 0.4))
            .padding(.horizontal, 12)
            .frame(height: 26)
            // A disabled button keeps its pill, which the light glass would wash out with the whole button dimmed.
            .background(Capsule().fill(palette.ink.opacity(primary ? (enabled ? 0.14 : 0.08) : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .fixedSize()
    }
}
