import SwiftUI
import UIKit

/// Completes the Artist and Album artist fields of the tag editor from the artists of the library, the way iTunes did
/// and the Mac's tag editor does: typing at the end of the field fills in the rest of the first matching artist and
/// selects it. Typing on narrows it, Delete takes it away, and Return, ⇥ or a tap elsewhere keeps it. `LibraryCompletion`
/// picks the artist: case and diacritics don't count, and the artist with the most songs wins.
///
/// SwiftUI's TextField can't select text after a change of its text, so the completion works on the `UITextField`
/// under it. A field asks for it with `.completesArtists()`, which marks the UITextField with a content type of its
/// own, and `install()` watches every text field's edits for that mark. After a completion, the field sends its
/// editing-changed action and `muskeyArtistCompleted`, so the view writes the whole name into its tags.
@MainActor enum ArtistCompletion {
    /// The library's artists, most songs first.
    static var names: () -> LibraryCompletion = { AppModel.shared?.library.artistCompletion ?? LibraryCompletion(names: []) }
    /// Set by the iPad's table right before it opens a cell with the letter that was typed on the picked cell, so that
    /// letter completes as if it was typed into the field.
    static var completeNextBegin = false

    private static weak var field: UITextField?
    private static var typing = CompletionTyping(text: "")
    /// The field is being changed here, not by typing.
    private static var applying = false
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let center = NotificationCenter.default
        // No queue: UIKit posts these on the main thread while the edit happens, and the completion has to be in the
        // field before the next key arrives.
        center.addObserver(forName: UITextField.textDidBeginEditingNotification, object: nil, queue: nil) { note in
            let field = note.object as? UITextField
            MainActor.assumeIsolated { began(field) }
        }
        center.addObserver(forName: UITextField.textDidChangeNotification, object: nil, queue: nil) { note in
            let field = note.object as? UITextField
            MainActor.assumeIsolated { changed(field) }
        }
    }

    private static func began(_ field: UITextField?) {
        let complete = completeNextBegin
        completeNextBegin = false
        guard let field, field.textContentType == .muskeyArtist else { return }
        self.field = field
        typing = CompletionTyping(text: complete ? "" : field.text ?? "")
        if complete { changed(field) }
    }

    private static func changed(_ field: UITextField?) {
        guard !applying, let field, field.textContentType == .muskeyArtist else { return }
        if field !== self.field {
            self.field = field
            typing = CompletionTyping(text: "")
        }
        let text = field.text ?? ""
        let caretAtEnd = field.selectedTextRange.map { $0.isEmpty && field.compare($0.end, to: field.endOfDocument) == .orderedSame } ?? false
        let inserted = typing.inserted(text)
        // Delete took the completion away, and with it the name's spelling of the letters typed before it.
        if !inserted, let typed = typing.restored(after: text) {
            typing.edited(typed)
            show(typed, selectingFrom: typed.utf16.count, in: field)
            return
        }
        guard let completion = names().complete(field: text, inserted: inserted, caretAtEnd: caretAtEnd, composing: field.markedTextRange != nil) else {
            typing.edited(text)
            return
        }
        typing.completed(typed: String(completion.text[..<completion.selection.lowerBound]), shown: completion.text, raw: text)
        show(completion.text, selectingFrom: completion.text.utf16.distance(from: completion.text.startIndex, to: completion.selection.lowerBound), in: field)
    }

    /// Writes `text` into the field with the part from `start` selected, and tells the view about it.
    private static func show(_ text: String, selectingFrom start: Int, in field: UITextField) {
        applying = true
        defer { applying = false }
        field.text = text
        select(from: start, in: field)
        field.sendActions(for: .editingChanged)
        NotificationCenter.default.post(name: .muskeyArtistCompleted, object: field, userInfo: ["text": text])
        // SwiftUI can write the same text back into the field as it updates the view, which leaves the caret at the
        // end, so the rest of the name is selected again after that.
        DispatchQueue.main.async {
            guard field.isFirstResponder, field.text == text, typing.last == text, self.field === field else { return }
            select(from: start, in: field)
        }
    }

    private static func select(from start: Int, in field: UITextField) {
        guard let from = field.position(from: field.beginningOfDocument, offset: start),
              let range = field.textRange(from: from, to: field.endOfDocument), field.selectedTextRange != range
        else { return }
        field.selectedTextRange = range
    }
}

/// What a field of names knows about its last edit, which tells typing at the end apart from Delete. UIKit reports
/// only the text after an edit, and Delete has to take the selected completion away without it coming back.
struct CompletionTyping: Equatable {
    /// The text before the completion that shows after it.
    private(set) var typed: String
    /// The text with the completion, while it shows.
    private(set) var shown: String?
    /// The letters as they were typed before the completion, which can have taken the name's spelling.
    private(set) var raw: String
    /// The field's text after the last edit.
    private(set) var last: String

    init(text: String) {
        typed = text
        shown = nil
        raw = text
        last = text
    }

    /// The letters as they were typed, when Delete took away a completion that had given them the name's spelling:
    /// `mi` showed `Mira Vale`, and Delete leaves `mi` rather than `Mi`.
    func restored(after text: String) -> String? {
        guard shown != nil, last == shown, text == typed, raw != typed else { return nil }
        return raw
    }

    /// Whether the edit that left `text` typed or pasted something, rather than deleting.
    func inserted(_ text: String) -> Bool {
        if let shown, last == shown {
            // Delete took the selected completion away.
            if text == typed { return false }
            // Backspace at the end of a completion that a tap kept: the whole name less its last character. When that
            // is also the typed text and one more letter, typing wins.
            if text.count == shown.count - 1, shown.hasPrefix(text), text.count != typed.count + 1 { return false }
            // Typing over the selected completion.
            if text.count > typed.count, text.hasPrefix(typed) { return true }
        }
        // Text cut from the end is a deletion, and anything else was typed or pasted.
        return !(text.count < last.count && last.hasPrefix(text))
    }

    /// After an edit that showed no completion.
    mutating func edited(_ text: String) {
        typed = text
        shown = nil
        raw = text
        last = text
    }

    /// After a completion: `shown` is the field's text, `typed` the part of it before the selection, and `raw` the text
    /// that was typed.
    mutating func completed(typed: String, shown: String, raw: String) {
        self.typed = typed
        self.shown = shown
        self.raw = raw
        last = shown
    }
}

extension UITextContentType {
    /// Marks a field that completes from the library's artists. iOS doesn't know it, so it offers nothing for it.
    static let muskeyArtist = UITextContentType(rawValue: "com.lowtechguys.muskey.artist")
}

extension Notification.Name {
    /// A field of artists completed a name: `userInfo["text"]` is the field's whole text now.
    static let muskeyArtistCompleted = Notification.Name("com.lowtechguys.Muskey.artistCompleted")
}

extension TagField {
    /// The fields that complete from the library's artists.
    var completesArtists: Bool { self == .artist || self == .albumArtist }
}

extension View {
    /// Completes the text field from the library's artists while typing, as `ArtistCompletion` describes.
    func completesArtists(_ completes: Bool = true) -> some View {
        textContentType(completes ? .muskeyArtist : nil)
    }
}
