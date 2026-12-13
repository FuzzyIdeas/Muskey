import SwiftUI

/// The tags of a link download that waits for Keep, which the back of the record shows once the song downloaded.
struct TagsDraft: Equatable {
    /// The id of the waiting song.
    var id: String
    var values: [TagField: String]
    /// The tags of the file, which a changed field is tinted against.
    var original: [TagField: String]
    /// The site that the song came from, like YouTube.
    var source: String?
}

/// The back of the record after a link download: #, Title, Artist and Album as fields. A click on a field or Tab starts
/// typing, Tab moves to the next field, Return and ⌘↩ write the tags into the song and keep it in the library, and
/// Escape turns the record back without changing the tags.
struct TagsBack: View {
    let draft: TagsDraft
    let palette: Palette
    var compact = false
    /// Counts the presses of Tab over the HUD, which start typing in the Title.
    var focusRequest = 0
    /// Counts the presses of Return over the HUD with no field typed into, which keep the song like ⌘↩.
    var keepRequest = 0
    /// Typing takes the keyboard from the HUD's keys, and gives it back.
    var typing: (Bool) -> Void = { _ in }
    var keep: ([TagField: String]) -> Void = { _ in }
    var close: () -> Void = {}
    /// Room at the start of the title row, for the ✕ of the card in its corner.
    var headerInset: CGFloat = 0
    @State private var values: [TagField: String] = [:]
    @State private var active = false
    @FocusState private var focus: TagField?
    /// The text of the field as it was typed, without the part that a completion added.
    @State private var typed: (field: TagField, text: String)?
    /// Plain lower-case letters that a completion showed in the name's spelling, for Delete to give them back.
    @State private var respelled: (field: TagField, typed: String, shown: String)?
    @Environment(\.renderingPreview) private var renderingPreview

    private static let order: [TagField] = [.title, .track, .artist, .album]

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            HStack(spacing: 8) {
                Text("Tags")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                if let source = draft.source {
                    Text(source)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.muted)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(Capsule().fill(palette.ink.opacity(0.07)))
                        .fixedSize()
                }
                Spacer(minLength: 0)
            }
            .frame(height: 20)
            .padding(.leading, headerInset)
            HStack(alignment: .bottom, spacing: 8) {
                field(.title, width: nil)
                field(.track, width: 34)
            }
            field(.artist, width: nil)
            field(.album, width: nil)
            // The card keeps the buttons at its foot, under the fields.
            if !compact { Spacer(minLength: 0) }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                button("Cancel", key: "esc", primary: false, help: "Turn the record back without changing the tags (esc)") { finish(close) }
                button("Keep", key: "↩", primary: true, help: "Keep the song in the library (↩)") { finish { keep(values) } }
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onAppear { values = draft.values }
        .onChange(of: draft.id) { _, _ in values = draft.values }
        .onChange(of: focusRequest) { _, _ in start(.title) }
        .onChange(of: keepRequest) { _, _ in finish { keep(values) } }
        .onChange(of: focus) { _, field in
            // A click elsewhere ends the typing, and the HUD's keys come back.
            if field == nil, active {
                active = false
                typing(false)
            }
        }
    }

    private func field(_ field: TagField, width: CGFloat?) -> some View {
        let changed = TagEdit.clean(values[field] ?? "") != (draft.original[field] ?? "")
        return VStack(alignment: .leading, spacing: 3) {
            Text(field.title)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.muted)
            ZStack(alignment: field == .track ? .trailing : .leading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(changed ? TagGrid.changed.opacity(0.17) : palette.ink.opacity(0.06))
                if focus == field {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(TagGrid.changed.opacity(0.9), lineWidth: 1.5)
                } else if (values[field] ?? "").isEmpty {
                    // An empty field, outlined like the empty cells of the tag table.
                    RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(palette.ink.opacity(0.12), lineWidth: 1)
                }
                HStack(spacing: 0) {
                    if renderingPreview || !active {
                        Text(values[field] ?? "")
                            .font(.system(size: 12.5, weight: field == .title ? .semibold : .medium, design: .rounded))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                    } else {
                        TextField("", text: Binding(get: { values[field] ?? "" }, set: { set($0, in: field) }))
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5, weight: field == .title ? .semibold : .medium, design: .rounded))
                            .foregroundStyle(palette.ink)
                            .multilineTextAlignment(field == .track ? .trailing : .leading)
                            .focused($focus, equals: field)
                            .padding(.horizontal, 7)
                            .onSubmit { finish { keep(values) } }
                            .onExitCommand { finish(close) }
                            .onKeyPress(.tab, phases: .down) { press in
                                step(from: field, by: press.modifiers.contains(.shift) ? -1 : 1)
                                return .handled
                            }
                    }
                    if field == .album {
                        Spacer(minLength: 0)
                        shelves.padding(.trailing, 3)
                    }
                }
            }
            .frame(width: width, height: 24)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .contentShape(Rectangle())
            .onTapGesture { start(field) }
        }
    }

    /// An artist or an album that is typed is completed from the library's names, as in the tag table, with the part
    /// that was added selected once the field shows it.
    private func set(_ text: String, in field: TagField) {
        let before = typed?.field == field ? typed?.text ?? "" : values[field] ?? ""
        let wasRespelled = respelled?.field == field ? respelled : nil
        values[field] = text
        typed = (field, text)
        respelled = nil
        let length = (text as NSString).length
        let inserted = length > (before as NSString).length
        if !inserted, let wasRespelled, text == wasRespelled.shown {
            values[field] = wasRespelled.typed
            typed = (field, wasRespelled.typed)
            return
        }
        guard let names = LibraryNames.completion(for: field), let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
        let selection = editor.selectedRange()
        guard let done = names.complete(field: text, inserted: inserted,
                                        caretAtEnd: selection.length == 0 && selection.location == length, composing: editor.hasMarkedText())
        else { return }
        let shown = String(done.text[..<done.selection.lowerBound])
        if shown != text { respelled = (field, text, shown) }
        values[field] = done.text
        let added = NSRange(done.selection, in: done.text)
        DispatchQueue.main.async {
            guard editor.string == done.text else { return }
            editor.setSelectedRange(added)
        }
    }

    /// Singles and Live as the album, which moves the song to that shelf of its artist in the library. A picked pill
    /// takes it off again: back to the album of the file, or to none when the file names the shelf.
    private var shelves: some View {
        HStack(spacing: 3) {
            ForEach(AlbumShelf.allCases, id: \.self) { shelf in
                let on = AlbumShelf(albumTag: values[.album]) == shelf
                Button {
                    let original = draft.original[.album] ?? ""
                    values[.album] = on ? (AlbumShelf(albumTag: original) == shelf ? "" : original) : shelf.title
                } label: {
                    Text(shelf.title)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(on ? palette.ink : palette.muted)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(Capsule().fill(palette.ink.opacity(on ? 0.16 : 0.07)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(on ? "Take the song out of \(shelf.title)" : "Move the song to \(shelf.title)")
                .accessibilityLabel("Album: \(shelf.title)")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    private func start(_ field: TagField) {
        if !active {
            active = true
            typing(true)
        }
        DispatchQueue.main.async { focus = field }
    }

    private func step(from field: TagField, by: Int) {
        let all = Self.order
        let at = all.firstIndex(of: field) ?? 0
        focus = all[((at + by) % all.count + all.count) % all.count]
    }

    private func finish(_ action: () -> Void) {
        focus = nil
        if active {
            active = false
            typing(false)
        }
        action()
    }

    private func button(_ title: String, key: String, primary: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 11.5, weight: .semibold, design: .rounded))
                Text(key).font(.system(size: 9.5, weight: .semibold, design: .rounded)).foregroundStyle(palette.ink.opacity(0.55))
            }
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Capsule().fill(palette.ink.opacity(primary ? 0.12 : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .fixedSize()
    }
}
