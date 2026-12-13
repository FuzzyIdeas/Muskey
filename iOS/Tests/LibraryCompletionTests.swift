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

        let plain = try XCTUnwrap(library.complete(field: "bjo", inserted: true, caretAtEnd: true))
        XCTAssertEqual(plain.text, "Björk")
        XCTAssertEqual(String(plain.text[plain.selection]), "rk")

        XCTAssertNil(library.complete(field: "Mi", inserted: false, caretAtEnd: true), "Delete takes the completion away")
        XCTAssertNil(library.complete(field: "Mi", inserted: true, caretAtEnd: false))
        XCTAssertNil(library.complete(field: "Mi", inserted: true, caretAtEnd: true, composing: true))
        XCTAssertNil(library.complete(field: "Zed", inserted: true, caretAtEnd: true))
    }

    /// Letters typed with capitals or accents stay as they were typed, so a library name can be spelled again.
    func testFieldKeepsTypedSpelling() throws {
        let names = LibraryCompletion(names: [("Bjork", 4), ("the beatles", 9), ("Mira Vale", 2)])
        let accent = try XCTUnwrap(names.complete(field: "Bjö", inserted: true, caretAtEnd: true))
        XCTAssertEqual(accent.text, "Björk")
        XCTAssertEqual(String(accent.text[accent.selection]), "rk")
        let capital = try XCTUnwrap(names.complete(field: "T", inserted: true, caretAtEnd: true))
        XCTAssertEqual(capital.text, "The beatles")
        XCTAssertEqual(String(capital.text[capital.selection]), "he beatles")
        let shouted = try XCTUnwrap(names.complete(field: "MI", inserted: true, caretAtEnd: true))
        XCTAssertEqual(shouted.text, "MIra Vale")
        // A capital typed at the start only, as names are usually typed, leaves the plain letters after it to the name.
        let second = try XCTUnwrap(names.complete(field: "Mira v", inserted: true, caretAtEnd: true))
        XCTAssertEqual(second.text, "Mira Vale")
        XCTAssertEqual(String(second.text[second.selection]), "ale")
        let mixed = try XCTUnwrap(names.complete(field: "bJö", inserted: true, caretAtEnd: true))
        XCTAssertEqual(mixed.text, "BJörk")
        // A whole name, typed or pasted in other capitals or accents, has nothing to add and stays as it is.
        XCTAssertNil(names.complete(field: "The Beatles", inserted: true, caretAtEnd: true))
        XCTAssertNil(names.complete(field: "Björk", inserted: true, caretAtEnd: true))
        XCTAssertNil(names.complete(field: "mira vale", inserted: true, caretAtEnd: true))
        XCTAssertNil(names.complete(field: "Mira Vale", inserted: true, caretAtEnd: true))
    }
}
