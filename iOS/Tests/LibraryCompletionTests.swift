@testable import Muskey
import XCTest

final class LibraryCompletionTests: XCTestCase {
    private let library = LibraryCompletion(names: [
        ("Mira Vale", 40), ("Mira Venn", 12), ("Mirabel", 3), ("June Harlow", 5), ("June Arden", 5),
        ("Björk", 7), ("Beyoncé", 9), ("Pink Floyd", 90), ("Pink", 2), ("Straße", 1),
    ])

    func testMostSongsWin() {
        XCTAssertEqual(library.complete("M"), "Mira Vale")
        XCTAssertEqual(library.complete("Mira Ve"), "Mira Venn")
        XCTAssertEqual(library.complete("Mirab"), "Mirabel")
        XCTAssertEqual(library.complete("Pi"), "Pink Floyd")
    }

    func testAlphabeticalOnATie() {
        XCTAssertEqual(library.complete("June"), "June Arden")
        XCTAssertEqual(library.complete("June H"), "June Harlow")
    }

    func testCaseAndDiacritics() {
        XCTAssertEqual(library.complete("bjo"), "Björk")
        XCTAssertEqual(library.complete("BJÖ"), "Björk")
        XCTAssertEqual(library.complete("mira v"), "Mira Vale")
        // A typed é made of an e and a combining accent.
        XCTAssertEqual(library.complete("Beyonce\u{301}"), "Beyoncé")
        XCTAssertEqual(library.complete("beyon"), "Beyoncé")
    }

    func testWholeNameKeepsItself() {
        XCTAssertEqual(library.complete("pink"), "Pink")
        XCTAssertEqual(library.complete("Pink "), "Pink Floyd")
    }

    func testNothingToComplete() {
        XCTAssertNil(library.complete(""))
        XCTAssertNil(library.complete("   "))
        XCTAssertNil(library.complete("Zed"))
        XCTAssertNil(library.complete(" Mira"))
        XCTAssertNil(LibraryCompletion(names: []).complete("M"))
    }

    /// `stras` ends in the middle of ß, whose key is `ss`, so the field couldn't select the rest of the name.
    func testSharpS() {
        XCTAssertNil(library.complete("Stras"))
        XCTAssertEqual(library.complete("Strass"), "Straße")
        XCTAssertEqual(library.complete("Straß"), "Straße")
    }

    func testSpellingsCountAsOneName() {
        let names = LibraryCompletion(names: [("Mira Vale", 10), ("mira vale", 2), ("Mira Valentine", 11), ("", 50), ("  Mira Vale ", 1)])
        XCTAssertEqual(names.entries.map(\.name), ["Mira Vale", "Mira Valentine"])
        XCTAssertEqual(names.entries.map(\.count), [13, 11])
        XCTAssertEqual(names.complete("Mira V"), "Mira Vale")
    }

    func testCountingSongs() {
        let names = LibraryCompletion(counting: ["June Harlow", "Mira Vale", "Mira Vale", "June Arden"])
        XCTAssertEqual(names.entries.map(\.name), ["Mira Vale", "June Arden", "June Harlow"])
        XCTAssertEqual(names.complete("J"), "June Arden")
    }

    func testEndOfPrefix() {
        let name = "Björk"
        XCTAssertEqual(LibraryCompletion.end(of: "bjo", in: name), name.index(name.startIndex, offsetBy: 3))
        XCTAssertEqual(LibraryCompletion.end(of: "Björk", in: name), name.endIndex)
        XCTAssertNil(LibraryCompletion.end(of: "bjx", in: name))
        XCTAssertNil(LibraryCompletion.end(of: "", in: name))
        XCTAssertNil(LibraryCompletion.end(of: "Björks", in: name))
        let sharp = "Straße"
        XCTAssertNil(LibraryCompletion.end(of: "stras", in: sharp))
        XCTAssertEqual(LibraryCompletion.end(of: "strass", in: sharp), sharp.index(sharp.startIndex, offsetBy: 5))
    }

    /// What a field shows after typing: the name with the part that the completion adds selected.
    func testField() throws {
        let typed = try XCTUnwrap(library.complete(field: "mi", inserted: true, caretAtEnd: true))
        XCTAssertEqual(typed.text, "Mira Vale")
        XCTAssertEqual(String(typed.text[typed.selection]), "ra Vale")

        let whole = try XCTUnwrap(library.complete(field: "mira vale", inserted: true, caretAtEnd: true))
        XCTAssertEqual(whole.text, "Mira Vale")
        XCTAssertTrue(whole.selection.isEmpty)
        XCTAssertEqual(whole.selection.lowerBound, whole.text.endIndex)

        XCTAssertNil(library.complete(field: "Mi", inserted: false, caretAtEnd: true), "Delete takes the completion away")
        XCTAssertNil(library.complete(field: "Mi", inserted: true, caretAtEnd: false))
        XCTAssertNil(library.complete(field: "Mi", inserted: true, caretAtEnd: true, composing: true))
        XCTAssertNil(library.complete(field: "Mira Vale", inserted: true, caretAtEnd: true), "A whole name in the library's capitals stays as it is")
        XCTAssertNil(library.complete(field: "Zed", inserted: true, caretAtEnd: true))
    }
}
