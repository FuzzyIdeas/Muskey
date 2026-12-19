import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The sizes of the tag table, shared by its drawing and by the view that takes its clicks.
enum TagGrid {
    static let rowHeight: CGFloat = 30
    static let headerHeight: CGFloat = 26
    /// The handle at the start of each row that drags it into a new order.
    static let grip: CGFloat = 24
    static let inset: CGFloat = 10
    /// The site pill and the Keep and ✕ buttons of a download.
    static let source: CGFloat = 118
    static let actions: CGFloat = 98
    /// The progress of a song of an album that downloads.
    static let progress: CGFloat = 84
    /// Changed cells: a faint amber, the colour of a pencil mark.
    static let changed = Color(red: 0.89, green: 0.69, blue: 0.35)

    /// The track number is sized for two digits, and the year for its four digits and the chevron of its menu.
    @MainActor static func fixed(_ field: TagField, _ model: TagTableModel) -> CGFloat? {
        switch field {
        case .track: 44
        case .year: 72
        default: nil
        }
    }

    /// The width of the Year field among the album's fields above the table, which shows Mixed for songs that differ.
    static let yearField: CGFloat = 96
    /// The room that the chevron at the end of an editable year cell takes from the cell's text.
    static let yearChevronWidth: CGFloat = 14
    /// How far from the end of a year cell a click opens its menu of years, rather than selecting the cell.
    static let yearChevronHit: CGFloat = 18

    /// The wand at the end of a song's Title and Artist cells, which cleans up the cell with the language model. A cell
    /// that a cleanup changed has an arrow in its place, which puts back the value from before.
    static let wand: CGFloat = 18

    /// The room of the wand in this cell: none for other fields, for cells that can't be edited, and in the store build.
    @MainActor static func wand(_ model: TagTableModel, _ cell: TagCell) -> CGFloat {
        cell.row != nil && (cell.field == .title || cell.field == .artist) && model.editable(cell) && TagSuggest.canClean ? wand : 0
    }

    /// The tooltip of the wand in a cell.
    static func wandHelp(_ field: TagField) -> String {
        "Clean up this \(field.title.lowercased()) (⌘Z to undo)"
    }

    /// The tooltip of the wand above the handles.
    static let wandAllHelp = "Clean up the titles of every song (⌘Z to undo)"

    /// The tooltip of the arrow that puts back the value that a cleanup replaced.
    static func restoreHelp(_ field: TagField, _ original: String) -> String {
        "Restore the original \(field.title.lowercased()): \(original.isEmpty ? "empty" : quotedName(original))"
    }

    /// The widest that the value from before a cleanup gets at the end of a cell, so the new value keeps most of it.
    static let originalWidth: CGFloat = 150

    /// The room of the year chevron in this cell: none for other fields and for a year that can't be edited.
    @MainActor static func yearChevron(_ model: TagTableModel, _ cell: TagCell) -> CGFloat {
        cell.field == .year && model.editable(cell) ? yearChevronWidth : 0
    }

    struct Column: Equatable {
        let field: TagField
        let x: CGFloat
        let width: CGFloat
    }

    struct Layout: Equatable {
        let columns: [Column]
        let lead: CGFloat
        let trail: CGFloat
        let width: CGFloat
        let rows: Int

        var end: CGFloat { columns.last.map { $0.x + $0.width } ?? lead }

        func column(at x: CGFloat) -> TagField? {
            guard x >= lead - 2, x <= end + 2 else { return nil }
            return (columns.first { x < $0.x + $0.width } ?? columns.last)?.field
        }

        func row(at y: CGFloat) -> Int { min(max(Int(floor(y / TagGrid.rowHeight)), 0), max(rows - 1, 0)) }

        func frame(_ cell: TagCell) -> CGRect? {
            guard let row = cell.row, let column = columns.first(where: { $0.field == cell.field }) else { return nil }
            return CGRect(x: column.x, y: CGFloat(row) * TagGrid.rowHeight, width: column.width, height: TagGrid.rowHeight)
        }
    }

    /// How wide a text is in the rounded system font of the table.
    @MainActor static func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let key = "\(size)-\(weight.rawValue)"
        let font = fonts[key] ?? {
            let plain = NSFont.systemFont(ofSize: size, weight: weight)
            let font = plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
            fonts[key] = font
            return font
        }()
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    @MainActor private static var fonts: [String: NSFont] = [:]

    /// The width of the pill that says why a song wasn't written.
    @MainActor static func failureWidth(_ text: String) -> CGFloat { textWidth(text, size: 11, weight: .semibold) + 18 }

    /// How wide a column wants to be: its longest value as the file has it, with the chip of a suggestion or the pill of
    /// a failure beside it, and at least the room for its title or for typing into an empty column. Typed values don't
    /// count, so the columns stay still while cells are typed into. Only the three longest values of a column are sized.
    @MainActor static func want(_ field: TagField, _ model: TagTableModel) -> CGFloat {
        let weight: NSFont.Weight = field == .title ? .semibold : .medium
        let longest = model.rows.sorted { a, b in
            let one = field.value(of: a.original).count + (a.suggestion[field]?.count ?? 0) + (field == .title ? a.failure?.count ?? 0 : 0)
            let two = field.value(of: b.original).count + (b.suggestion[field]?.count ?? 0) + (field == .title ? b.failure?.count ?? 0 : 0)
            return one > two
        }.prefix(3)
        let widest = longest.map { row -> CGFloat in
            var width = textWidth(field.value(of: row.original), size: 13, weight: weight)
            if let suggestion = row.suggestion[field], !suggestion.isEmpty { width += textWidth(suggestion, size: 10.5, weight: .medium) + 12 + 6 }
            if field == .title, model.mode != .downloads, let failure = row.failure { width += failureWidth(failure) + 6 }
            return width
        }.max() ?? 0
        return max(widest + 18, textWidth(field.title, size: 11, weight: .semibold) + 18, 90)
    }

    /// The flexible columns share the width that the fixed ones leave. When their values don't fit, only the widest
    /// columns are cut, to the same width, and the narrower ones keep their whole values. Width left over goes to every
    /// column by how much it wants.
    @MainActor static func layout(_ model: TagTableModel, width: CGFloat, review: Bool) -> Layout {
        // The column of the handles holds the wand that cleans up every title, also where rows keep their order.
        let lead = model.orders || TagSuggest.canClean ? grip : inset
        let trail = model.mode == .downloads ? source + actions : review ? progress : inset
        let fixed = model.columns.compactMap { self.fixed($0, model) }.reduce(0, +)
        let flexible = max(width - lead - trail - fixed, 80)
        let fields = model.columns.filter { self.fixed($0, model) == nil }
        let wants = Dictionary(uniqueKeysWithValues: fields.map { ($0, want($0, model)) })
        let total = wants.values.reduce(0, +)
        var widths = wants
        if total > flexible {
            var left = flexible
            var count = CGFloat(fields.count)
            var level = flexible / max(count, 1)
            for want in wants.values.sorted() {
                guard want <= left / count else {
                    level = left / count
                    break
                }
                left -= want
                count -= 1
                level = want
            }
            for field in fields { widths[field] = min(wants[field] ?? 0, level) }
        } else {
            for field in fields { widths[field] = (wants[field] ?? 0) * flexible / max(total, 1) }
        }
        var x = lead
        var columns: [Column] = []
        for field in model.columns {
            let w = (self.fixed(field, model) ?? widths[field] ?? 0).rounded(.down)
            columns.append(Column(field: field, x: x, width: w))
            x += w
        }
        return Layout(columns: columns, lead: lead, trail: trail, width: width, rows: model.rows.count)
    }
}

// MARK: The grid

/// The column titles and the rows of the tag table, with the view on top that takes clicks, drags and keys.
struct TagGridView: View {
    @ObservedObject var model: TagTableModel
    let palette: Palette
    let width: CGFloat
    /// The rows that show at once, after which they scroll.
    var visibleRows = 12
    /// The songs of an album that downloads, with their progress.
    var review = false
    var keep: (String) -> Void = { _ in }
    var remove: (String) -> Void = { _ in }
    /// Retry of a song of an album that failed to download.
    var retry: (String) -> Void = { _ in }
    var actions = TagGridActions()
    @Environment(\.renderingPreview) private var renderingPreview

    private var layout: TagGrid.Layout { TagGrid.layout(model, width: width, review: review) }

    var body: some View {
        VStack(spacing: 0) {
            titles
            Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 1)
            if renderingPreview {
                // ImageRenderer draws nothing inside a scroll view.
                rows.frame(height: height, alignment: .top).clipped()
            } else {
                ScrollViewReader { reader in
                    ScrollView(.vertical) { rows.id("rows") }
                        .frame(height: height)
                        .onChange(of: model.active) { _, cell in
                            guard let row = cell?.row, model.rows.indices.contains(row) else { return }
                            reader.scrollTo(model.rows[row].id)
                        }
                }
            }
        }
    }

    private var height: CGFloat { CGFloat(max(min(model.rows.count, visibleRows), 1)) * TagGrid.rowHeight }

    private var titles: some View {
        let layout = layout
        return ZStack(alignment: .topLeading) {
            ForEach(layout.columns, id: \.field) { column in
                Text(column.field.title)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(width: column.width, height: TagGrid.headerHeight, alignment: column.field == .track ? .trailing : .leading)
                    .overlay(alignment: .trailing) {
                        // Album, Single or Live for the selected songs, where no Album field above the table has it.
                        if column.field == .album, !model.albumFields.contains(.album) {
                            TagReleaseMenu(model: model, palette: palette, labelled: false)
                                .padding(.trailing, 4)
                        }
                    }
                    .offset(x: column.x)
            }
            if TagSuggest.canClean, model.rows.contains(where: \.editable) {
                TagSheetWand(label: TagGrid.wandAllHelp, working: !model.cleaning.isEmpty, palette: palette) { [model] in
                    Task { await model.clean([.title]) }
                }
                .frame(width: TagGrid.grip, height: TagGrid.headerHeight)
            }
            if model.mode == .downloads {
                Text("Source")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 8)
                    .frame(width: TagGrid.source, height: TagGrid.headerHeight, alignment: .leading)
                    .offset(x: layout.end)
            }
        }
        .frame(width: width, height: TagGrid.headerHeight, alignment: .topLeading)
    }

    private var rows: some View {
        let layout = layout
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                    TagRowView(model: model, index: index, row: row, layout: layout, palette: palette, review: review, keep: keep, remove: remove,
                               retry: retry)
                        .id(row.id)
                }
            }
            if !renderingPreview {
                TagGridInput(model: model, layout: layout, actions: actions)
                    .frame(width: layout.end + 2, height: CGFloat(model.rows.count) * TagGrid.rowHeight)
            }
            if let drag = model.drag {
                // The place that the dragged rows go to.
                Capsule()
                    .fill(TagGrid.changed)
                    .frame(width: layout.end - layout.lead + 8, height: 2.5)
                    .offset(x: layout.lead - 4, y: CGFloat(drag.to) * TagGrid.rowHeight - 1.25)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, alignment: .topLeading)
    }
}

/// What the keys of the grid do beyond its cells, which the window that shows it decides.
struct TagGridActions {
    var save: () -> Void = {}
    var escape: () -> Void = {}
    /// ⌘⌫ in the Downloads list.
    var remove: () -> Void = {}
    /// ⌘Z with no change of the table to take back: the last save.
    var undoSaved: () -> Void = {}
    /// An image pasted: the cover.
    var pasteImage: (Data) -> Void = { _ in }
}

/// One song of the tag table.
private struct TagRowView: View {
    @ObservedObject var model: TagTableModel
    let index: Int
    let row: TagTableModel.Row
    let layout: TagGrid.Layout
    let palette: Palette
    let review: Bool
    let keep: (String) -> Void
    let remove: (String) -> Void
    let retry: (String) -> Void
    @Environment(\.renderingPreview) private var renderingPreview

    @Environment(\.colorScheme) private var colorScheme

    private var dragged: Bool { model.drag?.rows.contains(index) == true }
    private var selectedRow: Bool { model.active?.row == index }
    /// A song that can't be written shows why at the end of its Title cell, and keeps its other values in sight.
    private var failed: Bool { row.failure != nil && model.mode != .downloads }
    private var titleColumn: TagGrid.Column? { layout.columns.first { $0.field == .title } }
    /// About the width of the failure's text, and never more than 60% of the title's cell.
    private var pillWidth: CGFloat { min(TagGrid.failureWidth(row.failure ?? ""), (titleColumn?.width ?? 0) * 0.6) }

    private func width(of column: TagGrid.Column) -> CGFloat {
        failed && column.field == .title ? column.width - 4 - pillWidth - 4 : column.width - 4
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Every other song of the Downloads list has a faint fill, so the eye keeps to a row across its columns.
            if model.mode == .downloads, !index.isMultiple(of: 2) {
                Rectangle()
                    .fill(palette.ink.opacity(colorScheme == .light ? 0.035 : 0.045))
                    .frame(width: layout.width, height: TagGrid.rowHeight)
            }
            // The row of the cell that the keys act on.
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(palette.ink.opacity(selectedRow ? (colorScheme == .light ? 0.07 : 0.05) : 0))
                .frame(width: layout.width - 4, height: TagGrid.rowHeight - 2)
                .offset(x: 2, y: 1)
            if model.orders {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.muted.opacity(selectedRow ? 0.75 : 0.4))
                    .frame(width: TagGrid.grip, height: TagGrid.rowHeight)
                    .accessibilityLabel("Drag to reorder")
            }
            ForEach(layout.columns, id: \.field) { column in
                TagCellView(model: model, cell: TagCell(row: index, field: column.field), palette: palette)
                    .frame(width: width(of: column), height: TagGrid.rowHeight - 4)
                    .offset(x: column.x + 2, y: 2)
            }
            if failed, let failure = row.failure, let title = titleColumn {
                failurePill(failure)
                    .frame(width: pillWidth, height: TagGrid.rowHeight, alignment: .trailing)
                    .offset(x: title.x + title.width - 2 - pillWidth)
            }
            trailing.offset(x: layout.end)
        }
        .frame(width: layout.width, height: TagGrid.rowHeight, alignment: .topLeading)
        .opacity(dragged ? 0.45 : row.download == .queued || row.download == .skipped ? 0.6 : 1)
    }

    @ViewBuilder private var trailing: some View {
        if model.mode == .downloads {
            HStack(spacing: 6) {
                if let source = row.source {
                    Text(source)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Capsule().fill(palette.ink.opacity(0.07)))
                        // The pill of a long site name is cut before the buttons are.
                        .layoutPriority(-1)
                }
                Spacer(minLength: 0)
                if let failure = row.failure {
                    failurePill(failure)
                } else {
                    Button { keep(row.id) } label: {
                        Text("Keep")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.ink)
                            .padding(.horizontal, 11)
                            .frame(height: 22)
                            .background(Capsule().fill(palette.ink.opacity(selectedRow ? 0.14 : 0.08)))
                            .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .help("Keep in the library (⌘↩)")
                }
                Button { remove(row.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.muted)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(palette.ink.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .help("Remove download (⌘⌫)")
                .accessibilityLabel("Remove download")
            }
            .padding(.horizontal, 8)
            .frame(width: TagGrid.source + TagGrid.actions, height: TagGrid.rowHeight)
        } else if review {
            progress
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .padding(.horizontal, 10)
                .frame(width: TagGrid.progress, height: TagGrid.rowHeight, alignment: .trailing)
        }
    }

    @ViewBuilder private var progress: some View {
        switch row.download {
        case .queued: Text("Queued").foregroundStyle(palette.muted)
        case let .downloading(part): Text("\(Int((part * 100).rounded(.down)))%").foregroundStyle(palette.muted)
        // A song that failed shows as a red Retry, which downloads it again.
        case .failed:
            Button { retry(row.id) } label: {
                Text("Retry")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(StripColors.text(.red, colorScheme))
                    .padding(.horizontal, 9)
                    .frame(height: 20)
                    .background(Capsule().fill(StripColors.tint(.red, strong: false, colorScheme)))
                    .contentShape(Capsule())
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Download the song again")
            .accessibilityLabel("Failed, retry")
        case .skipped: Text("In library").foregroundStyle(palette.muted)
        case nil: Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(palette.muted)
        }
    }

    private func failurePill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.red.opacity(0.9))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill(Color.red.opacity(0.12)))
            .help(text)
    }
}

/// A cell: its value, the suggestion in its place when it is empty, its tint once changed, and the field that edits it,
/// or for a year the chevron of its menu of years.
struct TagCellView: View {
    @ObservedObject var model: TagTableModel
    let cell: TagCell
    let palette: Palette
    /// The album's fields above the table, which are larger and boxed.
    var boxed = false
    /// A field of the tag sheet's inspector, whose block shows where its value goes, so an empty one has no outline.
    var plain = false
    /// Room at the end of the field for the Release menu, which the text stops before.
    var trailingInset: CGFloat = 0
    /// A muted name that an empty field shows, like None in a Year field without a year.
    var placeholder: String?
    @Environment(\.renderingPreview) private var renderingPreview
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let selected = model.selection.contains(cell)
        let active = model.active == cell
        let changed = model.changed(cell)
        // The light glass is close to white, so its fills need more ink to show.
        let light = colorScheme == .light
        // An empty cell that takes a value looks like a field to type into.
        let empty = !plain && cell.row != nil && model.editable(cell) && model.value(cell).isEmpty && !model.mixed(cell)
        ZStack(alignment: cell.field == .track ? .trailing : .leading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(changed ? TagGrid.changed.opacity(light ? 0.28 : 0.2) : selected ? palette.ink.opacity(light ? 0.12 : 0.1)
                    : boxed ? palette.ink.opacity(light ? 0.07 : 0.06) : empty ? palette.ink.opacity(light ? 0.06 : 0.05) : .clear)
            if active {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(TagGrid.changed.opacity(0.9), lineWidth: 1.5)
            } else if selected, changed {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(palette.ink.opacity(0.18), lineWidth: 1)
            } else if empty, !selected, !changed {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(palette.ink.opacity(light ? 0.12 : 0.1), lineWidth: 1)
            }
            content
                .padding(.horizontal, 7)
                .padding(.trailing, trailingInset + TagGrid.yearChevron(model, cell) + wand)
        }
        .overlay(alignment: .trailing) {
            // The grid's input view takes the click on the wand, so it is only drawn here.
            if wand > 0 {
                let rowSelected = model.selection.contains { $0.row == cell.row } || model.active?.row == cell.row
                ZStack {
                    if model.cleaning.contains(cell) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: model.cleanedOriginal(cell) == nil ? "wand.and.sparkles" : "arrow.uturn.backward")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.muted.opacity(rowSelected || model.cleanedOriginal(cell) != nil ? 0.85 : 0.35))
                    }
                }
                .frame(width: TagGrid.wand)
                .padding(.trailing, 3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .trailing) {
            // A year is picked from a menu, which a click on this chevron opens, as Return, a double click and a key do.
            if TagGrid.yearChevron(model, cell) > 0 {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.muted.opacity(0.75))
                    .padding(.trailing, 6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background {
            // ImageRenderer draws no AppKit view.
            if TagGrid.yearChevron(model, cell) > 0, !renderingPreview {
                TagYearMenuAnchor(model: model, cell: cell, asked: model.yearMenu == cell)
            }
        }
        .contentShape(Rectangle())
    }

    /// The room of the wand, only in the cells of the songs' table.
    private var wand: CGFloat { plain || boxed || model.editing == cell ? 0 : TagGrid.wand(model, cell) }

    @ViewBuilder private var content: some View {
        if model.editing == cell {
            if renderingPreview {
                // ImageRenderer draws no AppKit view, so a render shows the text with a caret after it.
                HStack(spacing: 1) {
                    Text(model.draft).foregroundStyle(palette.ink)
                    Rectangle().fill(palette.ink).frame(width: 1.5, height: 14)
                }
                .font(font)
            } else if let original = model.cleanedOriginal(cell) {
                // The value from before the cleanup stays in sight while the cell is edited, to type from it.
                HStack(spacing: 6) {
                    TagCellEditor(model: model, cell: cell, palette: palette)
                    originalText(original)
                }
            } else {
                TagCellEditor(model: model, cell: cell, palette: palette)
            }
        } else {
            let value = model.value(cell)
            HStack(spacing: 6) {
                if model.mixed(cell) {
                    Text("Mixed").foregroundStyle(palette.muted.opacity(0.55)).italic()
                } else if value.isEmpty, let suggestion = model.suggestion(cell) {
                    Text(suggestion).foregroundStyle(palette.ink.opacity(0.36))
                } else if value.isEmpty, let placeholder {
                    Text(placeholder).foregroundStyle(palette.muted.opacity(0.55))
                } else {
                    Text(value).foregroundStyle(model.editable(cell) ? palette.ink : palette.muted)
                    if let original = model.cleanedOriginal(cell) {
                        Spacer(minLength: 0)
                        originalText(original)
                    } else if model.active?.row == cell.row, cell.row != nil, let suggestion = model.suggestion(cell) {
                        Spacer(minLength: 0)
                        Text(suggestion)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.ink.opacity(0.45))
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .frame(height: 16)
                            .background(Capsule().strokeBorder(palette.ink.opacity(0.18), lineWidth: 1))
                            .help("Suggested (⇥)")
                    }
                }
            }
            .font(font)
            .lineLimit(1)
            .truncationMode(.tail)
        }
    }

    private var font: Font {
        .system(size: boxed ? 13 : 12.5, weight: cell.field == .title ? .semibold : .medium, design: .rounded)
    }

    /// The value that a cleanup replaced, muted at the end of the cell, until the sheet is saved or closed.
    private func originalText(_ original: String) -> some View {
        Text(original.isEmpty ? "Empty" : original)
            .font(.system(size: 11, weight: .regular, design: .rounded))
            .foregroundStyle(palette.muted.opacity(0.75))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: TagGrid.originalWidth, alignment: .trailing)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            .help(TagGrid.restoreHelp(cell.field, original))
            .accessibilityLabel("Original \(cell.field.title.lowercased())")
            .accessibilityValue(original)
    }
}

// MARK: Editing a cell

/// The text field of the cell that is edited. Return and Tab end the edit and move on, Escape keeps the old text, and ↑
/// and ↓ end it and move a row.
struct TagCellEditor: NSViewRepresentable {
    @ObservedObject var model: TagTableModel
    let cell: TagCell
    let palette: Palette

    func makeCoordinator() -> Coordinator { Coordinator(model: model, cell: cell) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: model.draft)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 12.5, weight: cell.field == .title ? .semibold : .medium).rounded
        field.textColor = NSColor(palette.ink)
        field.alignment = cell.field == .track ? .right : .left
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        DispatchQueue.main.async {
            guard field.window != nil else { return }
            field.window?.makeFirstResponder(field)
            if let editor = field.currentEditor() {
                let end = (field.stringValue as NSString).length
                editor.selectedRange = model.draftTyped ? NSRange(location: end, length: 0) : NSRange(location: 0, length: end)
            }
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.model = model
        context.coordinator.cell = cell
        // Keys typed before the field took the keyboard.
        if field.currentEditor() == nil, field.stringValue != model.draft { field.stringValue = model.draft }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var model: TagTableModel
        var cell: TagCell

        /// The text as it was typed, without the part that a completion added, which tells typing apart from Delete.
        private var typed: String
        /// Plain lower-case letters that a completion showed in the name's spelling, and that spelling, for Delete to
        /// give the letters back as they were typed.
        private var respelled: (typed: String, shown: String)?

        init(model: TagTableModel, cell: TagCell) {
            self.model = model
            self.cell = cell
            typed = model.draft
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            complete(field)
            model.update(draft: field.stringValue)
        }

        /// An artist or an album that is typed is completed from the library's names, with the part that was added
        /// selected: typing on replaces it, Delete takes it away, and Return or Tab keep it.
        private func complete(_ field: NSTextField) {
            let text = field.stringValue
            let before = typed
            let wasRespelled = respelled
            typed = text
            respelled = nil
            guard let names = LibraryNames.completion(for: cell.field), let editor = field.currentEditor() as? NSTextView else { return }
            let length = (text as NSString).length
            let inserted = length > (before as NSString).length
            if !inserted, let wasRespelled, text == wasRespelled.shown {
                editor.replaceCharacters(in: NSRange(location: 0, length: length), with: wasRespelled.typed)
                typed = wasRespelled.typed
                return
            }
            let selection = editor.selectedRange()
            guard let done = names.complete(field: text, inserted: inserted,
                                            caretAtEnd: selection.length == 0 && selection.location == length, composing: editor.hasMarkedText())
            else { return }
            let shown = String(done.text[..<done.selection.lowerBound])
            if shown != text { respelled = (text, shown) }
            editor.replaceCharacters(in: NSRange(location: 0, length: length), with: done.text)
            editor.setSelectedRange(NSRange(done.selection, in: done.text))
        }

        func controlTextDidEndEditing(_ note: Notification) {
            // A click elsewhere keeps what was typed.
            guard model.editing == cell, let field = note.object as? NSTextField else { return }
            model.commit(field.stringValue, at: cell)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            let text = textView.string
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                model.commit(text, at: cell)
                // In the Downloads list, Return moves on to the next field of the song.
                if model.mode == .downloads { model.next(1, take: false) }
            case #selector(NSResponder.insertTab(_:)):
                model.commit(text, at: cell)
                model.next(1, take: false)
            case #selector(NSResponder.insertBacktab(_:)):
                model.commit(text, at: cell)
                model.next(-1, take: false)
            case #selector(NSResponder.cancelOperation(_:)):
                model.cancelEdit()
            case #selector(NSResponder.moveUp(_:)):
                model.commit(text, at: cell)
                model.move(0, -1)
            case #selector(NSResponder.moveDown(_:)):
                model.commit(text, at: cell)
                model.move(0, 1)
            default:
                return false
            }
            model.focusGrid()
            return true
        }
    }
}

extension NSFont {
    var rounded: NSFont {
        guard let descriptor = fontDescriptor.withDesign(.rounded) else { return self }
        return NSFont(descriptor: descriptor, size: pointSize) ?? self
    }
}

// MARK: Clicks and keys

/// The view over the grid's cells that takes clicks, drags across cells, drags of rows by their handle, right-clicks
/// and keys. Clicks on the cell that is edited go through to its field, and clicks right of the cells go to the
/// buttons there.
struct TagGridInput: NSViewRepresentable {
    @ObservedObject var model: TagTableModel
    let layout: TagGrid.Layout
    let actions: TagGridActions

    func makeNSView(context _: Context) -> TagGridInputView {
        let view = TagGridInputView()
        view.model = model
        view.layout = layout
        view.actions = actions
        model.focusGrid = { [weak view, weak model] in
            // A sheet that opens asks for the keyboard right away, and its grid is sometimes not in the panel yet.
            guard let view, let window = view.window else {
                model?.gridWantsFocus = true
                return
            }
            model?.gridWantsFocus = false
            window.makeFirstResponder(view)
        }
        return view
    }

    func updateNSView(_ view: TagGridInputView, context _: Context) {
        view.model = model
        view.layout = layout
        view.actions = actions
        view.updateWandTips()
    }
}

final class TagGridInputView: NSView {
    var model: TagTableModel!
    var layout: TagGrid.Layout!
    var actions = TagGridActions()

    private enum Drag {
        case cells(start: TagCell, base: Set<TagCell>)
        case rows([Int])
    }

    private var dragging: Drag?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, let model, model.gridWantsFocus else { return }
        model.gridWantsFocus = false
        window.makeFirstResponder(self)
    }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    private var wandTips: [NSRect] = []
    private var wandTexts: [String] = []

    /// A tooltip over the wand of each Title and Artist cell, or over the arrow that takes its place after a cleanup,
    /// whose clicks this view takes.
    func updateWandTips() {
        guard let model, let layout else { return }
        var tips: [(NSRect, String)] = []
        for row in model.rows.indices {
            for field in [TagField.title, .artist] {
                let cell = TagCell(row: row, field: field)
                guard TagGrid.wand(model, cell) > 0, let frame = layout.frame(cell) else { continue }
                let text = model.cleanedOriginal(cell).map { TagGrid.restoreHelp(field, $0) } ?? TagGrid.wandHelp(field)
                tips.append((NSRect(x: frame.maxX - 2 - TagGrid.wand - 3, y: frame.minY, width: TagGrid.wand + 3, height: frame.height), text))
            }
        }
        guard tips.map(\.0) != wandTips || tips.map(\.1) != wandTexts else { return }
        removeAllToolTips()
        wandTips = tips.map(\.0)
        wandTexts = tips.map(\.1)
        for (rect, text) in tips { addToolTip(rect, owner: text as NSString, userData: nil) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let model, let layout else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local), local.x <= layout.end else { return nil }
        // The field of the cell that is edited takes its own clicks.
        if let editing = model.editing, let frame = layout.frame(editing), frame.contains(local) { return nil }
        return self
    }

    private func cell(at point: NSPoint) -> TagCell? {
        guard let field = layout.column(at: point.x) ?? (point.x < layout.lead ? layout.columns.first?.field : layout.columns.last?.field) else { return nil }
        guard !model.rows.isEmpty else { return nil }
        return TagCell(row: layout.row(at: point.y), field: field)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if model.orders, point.x < layout.lead {
            let row = layout.row(at: point.y)
            var rows = model.selectedRows
            if !rows.contains(row) {
                model.selectRows([row], adding: flags.contains(.command))
                rows = model.selectedRows
            }
            dragging = .rows(rows)
            return
        }
        guard let cell = cell(at: point) else { return }
        // The wand at the end of a Title or Artist cell cleans up that cell with the language model, and the arrow in
        // its place after a cleanup puts back the value from before.
        if flags.isDisjoint(with: [.shift, .command]), model.editing != cell, TagGrid.wand(model, cell) > 0, let frame = layout.frame(cell),
           point.x >= frame.maxX - 2 - TagGrid.wand - 3, let row = cell.row
        {
            if model.cleanedOriginal(cell) != nil {
                model.restoreCleaned([cell])
            } else {
                Task { [model] in await model?.clean([cell.field], rows: [row]) }
            }
            dragging = nil
            return
        }
        // The chevron at the end of a year cell opens its menu of years, which writes into every selected year cell.
        if flags.isDisjoint(with: [.shift, .command]), TagGrid.yearChevron(model, cell) > 0, let frame = layout.frame(cell),
           point.x >= frame.maxX - 2 - TagGrid.yearChevronHit
        {
            if !model.selection.contains(cell) { model.click(cell) }
            model.openYearMenu(cell)
            dragging = nil
            return
        }
        if event.clickCount == 2 {
            model.click(cell)
            model.beginEdit()
            dragging = nil
            return
        }
        let base = flags.contains(.command) ? model.selection : []
        model.click(cell, shift: flags.contains(.shift), command: flags.contains(.command))
        dragging = flags.contains(.shift) ? nil : .cells(start: cell, base: base)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch dragging {
        case let .cells(start, base):
            guard let cell = cell(at: point), cell != start || model.selection.count > 1 else { return }
            model.drag(from: start, to: cell, adding: base)
        case let .rows(rows):
            let to = min(max(Int((point.y / TagGrid.rowHeight).rounded()), 0), model.rows.count)
            if model.drag?.to != to || model.drag?.rows != rows { model.drag = (rows, to) }
            autoscroll(with: event)
        case nil:
            break
        }
    }

    override func mouseUp(with _: NSEvent) {
        if case .rows = dragging, let drag = model.drag {
            model.drag = nil
            model.moveRows(drag.rows, to: drag.to)
        }
        model.drag = nil
        dragging = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
        if let cell = cell(at: point), !model.selection.contains(cell) { model.click(cell) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let copy = menu.addItem(withTitle: "Copy", action: #selector(copyCells), keyEquivalent: "c")
        copy.target = self
        let paste = menu.addItem(withTitle: "Paste", action: #selector(pasteCells), keyEquivalent: "v")
        paste.target = self
        paste.isEnabled = NSPasteboard.general.string(forType: .string) != nil || TagGridKeys.image(on: .general) != nil
        let clear = menu.addItem(withTitle: "Clear", action: #selector(clearCells), keyEquivalent: "\u{8}")
        clear.keyEquivalentModifierMask = []
        clear.target = self
        let cleaned = model.cleanedCells(Array(model.selection))
        if !cleaned.isEmpty {
            menu.addItem(.separator())
            let restore = menu.addItem(withTitle: Self.restoreTitle(cleaned), action: #selector(restoreCells), keyEquivalent: "")
            restore.target = self
            restore.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)
        }
        addShelves(to: menu)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    /// Album, Single and Live for the selected songs, as the menu in the Album column's header has them, ticked when
    /// every selected song shows as it.
    private func addShelves(to menu: NSMenu) {
        guard model.columns.contains(.album), model.offersRelease else { return }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Release"))
        let current = model.release
        for mark in TagReleaseMenu.marks {
            let item = menu.addItem(withTitle: TagReleaseMenu.title(mark, one: model.releaseOfOne), action: #selector(pickRelease(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mark.rawValue
            item.image = NSImage(systemSymbolName: TagReleaseMenu.symbol(mark), accessibilityDescription: nil)
            item.state = current == mark ? .on : .off
        }
    }

    @objc private func pickRelease(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let mark = AlbumShelfMark(rawValue: raw) else { return }
        model.pickRelease(mark)
    }

    @objc private func copyCells() { TagGridKeys.copy(model) }
    @objc private func pasteCells() { TagGridKeys.paste(model, actions: actions) }
    @objc private func clearCells() { model.clearSelection() }
    @objc private func restoreCells() { model.restoreCleaned(model.cleanedCells(Array(model.selection))) }

    /// The menu item that puts back what a cleanup replaced in the selected cells.
    static func restoreTitle(_ cells: [TagCell]) -> String {
        let fields = Set(cells.map(\.field))
        guard fields.count == 1, let field = fields.first else { return "Restore originals" }
        return "Restore original \(field.title.lowercased())\(cells.count == 1 ? "" : "s")"
    }

    override func keyDown(with event: NSEvent) {
        if !TagGridKeys.handle(event, model: model, actions: actions) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        return TagGridKeys.handle(event, model: model, actions: actions) || super.performKeyEquivalent(with: event)
    }
}

/// The keys of the tag table while no cell is edited.
@MainActor enum TagGridKeys {
    /// True when the key did something.
    static func handle(_ event: NSEvent, model: TagTableModel, actions: TagGridActions) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let code = Int(event.keyCode)
        let command = flags.contains(.command)
        if command {
            switch (code, flags.contains(.shift)) {
            case (36, _), (76, _):
                model.endEditing()
                actions.save()
            case (51, false), (117, false):
                actions.remove()
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c": copy(model)
                case "x":
                    copy(model)
                    model.clearSelection()
                case "v": paste(model, actions: actions)
                case "a": model.selectAll()
                case "z": if !model.undo() { actions.undoSaved() }
                default: return false
                }
            }
            return true
        }
        guard !flags.contains(.control), !flags.contains(.option) || code == 48 else { return false }
        let shift = flags.contains(.shift)
        switch code {
        case 123: model.move(-1, 0, extend: shift)
        case 124: model.move(1, 0, extend: shift)
        case 125: model.move(0, 1, extend: shift)
        case 126: model.move(0, -1, extend: shift)
        case 36, 76: model.beginEdit()
        case 48: model.next(shift ? -1 : 1, take: !shift)
        case 51, 117: model.clearSelection()
        case 53: actions.escape()
        default:
            guard let text = event.characters, !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 })
            else { return false }
            model.type(text)
        }
        return true
    }

    static func copy(_ model: TagTableModel) {
        let text = model.copy()
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    /// Pastes the text on the clipboard into the selected cells, or an image as the cover.
    static func paste(_ model: TagTableModel, actions: TagGridActions) {
        let board = NSPasteboard.general
        if let text = board.string(forType: .string), !text.isEmpty {
            model.paste(text)
        } else if let image = image(on: board) {
            actions.pasteImage(image)
        }
    }

    /// An image on a pasteboard: an image file, or image data as a browser or Preview copies it.
    static func image(on board: NSPasteboard) -> Data? {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first(where: { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }),
           let data = try? Data(contentsOf: url)
        {
            return data
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic")] {
            if let data = board.data(forType: type) { return data }
        }
        return nil
    }
}

/// An Album field with the Release menu at its end. The menu shows its name while the field has room for it beside
/// the text, and only its icon otherwise.
struct TagAlbumField<Field: View>: View {
    @ObservedObject var model: TagTableModel
    let cell: TagCell
    let palette: Palette
    /// The size of the field's text.
    let size: CGFloat
    /// The width before the field's box, like the column of names in the inspector.
    var lead: CGFloat = 0
    /// Room at the end of the field that something else takes, like the Use pill of a suggested value.
    var reserved: CGFloat = 0
    /// The field, given the room to keep free at its end.
    @ViewBuilder let field: (CGFloat) -> Field
    @State private var width: CGFloat = 0

    var body: some View {
        let one = model.releaseOfOne
        let text = model.editing == cell ? model.draft : model.mixed(cell) ? "Mixed" : model.value(cell)
        let labelled = width > 0 && TagReleaseMenu.fits(width: width - lead - reserved, text: text, size: size, one: one)
        field((labelled ? TagReleaseMenu.labelledWidth(one: one) : TagReleaseMenu.iconWidth) + 2)
            .overlay(alignment: .trailing) {
                TagReleaseMenu(model: model, palette: palette, labelled: labelled)
                    .padding(.trailing, 3)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// The Release menu at the end of the Album field: Album, Single or Live for the songs, with the pick's icon, and its
/// name while the field has room for it beside its text. The songs of a playlist show Playlist in its place, which
/// can't be changed.
struct TagReleaseMenu: View {
    @ObservedObject var model: TagTableModel
    let palette: Palette
    /// The name beside the icon, which `fits` measures.
    var labelled = true

    var body: some View {
        if model.playlist { playlistMark } else { menu }
    }

    /// Playlist, drawn as a value rather than a button since there is nothing to pick.
    private var playlistMark: some View {
        HStack(spacing: 4) {
            Image(systemName: AlbumShelfMark.playlistSymbol)
                .font(.system(size: 10, weight: .semibold))
            if labelled {
                Text(AlbumShelfMark.playlistTitle)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
            }
        }
        .foregroundStyle(palette.muted)
        .padding(.horizontal, labelled ? 8 : 6)
        .frame(height: 20)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Release")
        .accessibilityValue(AlbumShelfMark.playlistTitle)
        .accessibilityIdentifier("album-shelf")
    }

    private var menu: some View {
        let current = model.release
        let one = model.releaseOfOne
        return Menu {
            Picker("Album", selection: Binding(get: { current }, set: { mark in
                guard let mark else { return }
                if !model.pickRelease(mark) { model.focusGrid() }
            })) {
                ForEach(Self.marks, id: \.self) { mark in
                    Label(Self.title(mark, one: one), systemImage: Self.symbol(mark)).tag(AlbumShelfMark?.some(mark))
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: current.map(Self.symbol) ?? (model.offersRelease ? Self.mixedSymbol : Self.symbol(.album)))
                    .font(.system(size: 10, weight: .semibold))
                if labelled {
                    Text(current.map { Self.title($0, one: one) } ?? "Mixed")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                }
            }
            .foregroundStyle(palette.muted)
            .padding(.horizontal, labelled ? 8 : 6)
            .frame(height: 20)
            .background(Capsule().fill(palette.ink.opacity(0.07)))
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!model.offersRelease || model.busy)
        .help("Release")
        .accessibilityLabel("Release")
        .accessibilityValue(current.map { Self.title($0, one: one) } ?? "Mixed")
        .accessibilityIdentifier("album-shelf")
    }

    static let marks = AlbumShelfMark.menu
    static let mixedSymbol = AlbumShelfMark.mixedSymbol

    static func symbol(_ mark: AlbumShelfMark) -> String { mark.symbol }

    static func title(_ mark: AlbumShelfMark, one: Bool) -> String { mark.title(one: one) }

    /// The menu's width with its icon alone.
    static let iconWidth: CGFloat = 12 + 14

    /// The menu's width with its name, for the widest name it can show.
    static func labelledWidth(one: Bool) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let widest = ["Album", "Live", "Mixed", AlbumShelfMark.playlistTitle, one ? "Single" : "Singles"].map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 40
        return 16 + 14 + 4 + widest.rounded(.up)
    }

    /// The menu shows its name when the room that is left beside the field's text holds it.
    static func fits(width: CGFloat, text: String, size: CGFloat, one: Bool) -> Bool {
        let font = NSFont.systemFont(ofSize: size, weight: .medium)
        let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
        return width - textWidth - 16 - labelledWidth(one: one) >= 8
    }
}

// MARK: Menus of the cells

/// A menu item that runs a block, which keeps itself as its target.
final class TagMenuItem: NSMenuItem {
    private let block: @MainActor () -> Void

    init(_ title: String, _ block: @escaping @MainActor () -> Void) {
        self.block = block
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Menu actions arrive on the main thread.
    @objc func run() {
        MainActor.assumeIsolated { block() }
    }
}

/// The menu of years of a year cell: None, then the years from this one back to 1900, with a checkmark on the year that
/// the cells hold. It opens with that year over the cell, as a pop-up button does.
@MainActor enum TagYearMenu {
    /// How far a menu item's title starts from the item's leading edge, after the column of checkmarks, so the year's
    /// title sits about where the cell's text starts.
    static let titleInset: CGFloat = 24
    /// The height of a menu item, which is centred on the cell.
    static let itemHeight: CGFloat = 22

    static func popUp(_ model: TagTableModel, cell: TagCell, in view: NSView) {
        let (menu, positioned) = self.menu(model, cell: cell)
        // As wide as a narrow cell, which the menu starts left of. A wide field like the inspector's Year row would make
        // a menu of four-digit years half a screen wide, so the width stops at what a pop-up button of years needs.
        menu.minimumWidth = min(view.bounds.width + titleInset - 7, 120)
        let middle = max((view.bounds.height - itemHeight) / 2, 0)
        let point = NSPoint(x: 7 - titleInset, y: view.isFlipped ? middle : view.bounds.height - middle)
        menu.popUp(positioning: positioned, at: point, in: view)
        model.closedYearMenu()
        // The keys go back to the cells, also when the menu closed without a pick.
        model.focusGrid()
    }

    /// The menu, and the item that opens over the cell: the cell's year, or None.
    static func menu(_ model: TagTableModel, cell: TagCell) -> (NSMenu, positioned: NSMenuItem) {
        let current = model.year(at: cell)
        let held = current ?? TagEdit.clean(model.value(cell))
        let menu = NSMenu()
        menu.autoenablesItems = false
        let pick = { (year: String) in
            model.pickYear(year, at: cell)
            model.focusGrid()
        }
        let none = TagMenuItem("None") { pick("") }
        none.state = current == "" ? .on : .off
        menu.addItem(none)
        menu.addItem(.separator())
        var positioned: NSMenuItem = none
        for year in TagEdit.pickableYears(with: held.isEmpty ? nil : held) {
            let item = TagMenuItem(year) { pick(year) }
            item.state = year == current ? .on : .off
            if year == held { positioned = item }
            menu.addItem(item)
        }
        return (menu, positioned)
    }
}

/// A view behind a year cell that shows the cell's menu of years where the cell is, when the model asks for it: on
/// Return, a double click, a key or a click on the chevron at the cell's end. It takes no clicks.
struct TagYearMenuAnchor: NSViewRepresentable {
    let model: TagTableModel
    let cell: TagCell
    /// The model asks for the menu of this cell.
    let asked: Bool

    func makeNSView(context _: Context) -> TagYearMenuAnchorView {
        let view = TagYearMenuAnchorView()
        view.model = model
        view.cell = cell
        return view
    }

    func updateNSView(_ view: TagYearMenuAnchorView, context _: Context) {
        view.model = model
        view.cell = cell
        guard asked, !view.opening else { return }
        // The menu holds the run loop until it closes, which a view update can't do. A block of the main queue can't
        // either, since every other block and main actor task would wait for the menu, so it opens from the run loop.
        view.opening = true
        view.perform(#selector(TagYearMenuAnchorView.openAsked), with: nil, afterDelay: 0)
    }
}

final class TagYearMenuAnchorView: NSView {
    var model: TagTableModel?
    var cell: TagCell?
    var opening = false

    override var isFlipped: Bool { true }
    override func hitTest(_: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    /// Shows the menu that the model asked for, unless the request went away before the run loop came to it.
    @objc func openAsked() {
        defer { opening = false }
        guard let model, let cell, model.yearMenu == cell, window != nil else { return }
        TagYearMenu.popUp(model, cell: cell, in: self)
    }
}

/// A view over a glyph that shows a menu under it on a click, lined up with the glyph's trailing edge. It stands in for
/// a SwiftUI menu where the items need a subtitle, which only an AppKit menu shows.
struct TagMenuButton: NSViewRepresentable {
    /// The help and the accessibility label.
    let label: String
    let menu: @MainActor () -> NSMenu

    func makeNSView(context _: Context) -> TagMenuButtonView {
        let view = TagMenuButtonView()
        configure(view)
        return view
    }

    func updateNSView(_ view: TagMenuButtonView, context _: Context) {
        configure(view)
    }

    private func configure(_ view: TagMenuButtonView) {
        view.label = label
        view.toolTip = label
        view.makeMenu = menu
    }
}

final class TagMenuButtonView: NSView {
    var label = ""
    var makeMenu: @MainActor () -> NSMenu = { NSMenu() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    override func mouseDown(with _: NSEvent) {
        show()
    }

    private func show() {
        let menu = makeMenu()
        guard !menu.items.isEmpty else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.width - menu.size.width, y: bounds.height + 3), in: self)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menuButton }
    override func accessibilityLabel() -> String? { label }

    override func accessibilityPerformPress() -> Bool {
        show()
        return true
    }
}
