@testable import Muskey
import XCTest

/// Typing at the end of an Artist field completes it, Delete takes the completion away, and typing on narrows it. The
/// steps follow the texts that UIKit reports after each key, as `ArtistCompletion` gets them.
final class ArtistCompletionTests: XCTestCase {
    private let artists = LibraryCompletion(names: [("Mira Vale", 40), ("Mira Venn", 12), ("June Harlow", 5)])

    /// One edit of the field: the text after it, whether the caret is at the end, and what the field shows then.
    private func edit(_ typing: inout CompletionTyping, _ text: String, caretAtEnd: Bool = true) -> (text: String, selected: String)? {
        let inserted = typing.inserted(text)
        if !inserted, let typed = typing.restored(after: text) {
            typing.edited(typed)
            return (typed, "")
        }
        guard let completion = artists.complete(field: text, inserted: inserted, caretAtEnd: caretAtEnd) else {
            typing.edited(text)
            return nil
        }
        typing.completed(typed: String(completion.text[..<completion.selection.lowerBound]), shown: completion.text, raw: text)
        return (completion.text, String(completion.text[completion.selection]))
    }

    func testTypingNarrowsAndDeleteTakesItAway() {
        var typing = CompletionTyping(text: "")
        let first = edit(&typing, "m")
        XCTAssertEqual(first?.text, "Mira Vale")
        XCTAssertEqual(first?.selected, "ira Vale")
        // The next letter replaces the selection, in the capitals that the completion gave the first one.
        XCTAssertEqual(edit(&typing, "Mi")?.selected, "ra Vale")
        XCTAssertEqual(edit(&typing, "Mira Ve")?.text, "Mira Venn")
        // Delete takes the selected rest away, and it doesn't come back.
        XCTAssertNil(edit(&typing, "Mira Ve"))
        // Backspace after that is a deletion too.
        XCTAssertNil(edit(&typing, "Mira V"))
        // Typing again completes again.
        XCTAssertEqual(edit(&typing, "Mira Va")?.text, "Mira Vale")
    }

    /// Plain letters take the name's spelling while the completion shows, and get their own back when Delete takes it away.
    func testDeleteGivesBackTheTypedLetters() {
        var typing = CompletionTyping(text: "")
        XCTAssertEqual(edit(&typing, "mi")?.text, "Mira Vale")
        let deleted = edit(&typing, "Mi")
        XCTAssertEqual(deleted?.text, "mi")
        XCTAssertEqual(deleted?.selected, "")
        XCTAssertEqual(edit(&typing, "mir")?.selected, "a Vale")
    }

    func testCaretBeforeTheEnd() {
        var typing = CompletionTyping(text: "Mira")
        XCTAssertNil(edit(&typing, "Mira V", caretAtEnd: false))
    }

    func testTypingOverEverything() {
        var typing = CompletionTyping(text: "Old Artist")
        XCTAssertEqual(edit(&typing, "J")?.text, "June Harlow")
    }

    func testBackspaceAfterATapKeptTheCompletion() {
        var typing = CompletionTyping(text: "")
        XCTAssertEqual(edit(&typing, "M")?.text, "Mira Vale")
        // A tap at the end keeps the whole name, and Backspace then takes its last letter.
        XCTAssertNil(edit(&typing, "Mira Val"))
    }

    func testTypingPastTheName() {
        var typing = CompletionTyping(text: "")
        XCTAssertEqual(edit(&typing, "June")?.text, "June Harlow")
        XCTAssertNil(edit(&typing, "June Harlowe"))
        XCTAssertNil(edit(&typing, "Junebug"))
    }
}
