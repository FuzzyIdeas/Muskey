@testable import Muskey
import UIKit
import XCTest

/// Every text field and text view answers off for autocorrection, predictions, smart punctuation and Writing Tools,
/// whatever was set on it, while the keyboard type, secure entry and capitals stay as each field sets them.
@MainActor
final class QuietTextInputTests: XCTestCase {
    override func setUp() async throws {
        QuietTextInput.install()
    }

    /// Reads each trait through its getter, as the keyboard does.
    private func assertQuiet(_ object: NSObject, file: StaticString = #filePath, line: UInt = #line) {
        for (name, off) in QuietTextInput.traits {
            XCTAssertEqual((object.value(forKey: name) as? NSNumber)?.intValue, off, name, file: file, line: line)
        }
    }

    func testTextField() {
        let field = UITextField()
        assertQuiet(field)
        field.autocorrectionType = .yes
        field.spellCheckingType = .yes
        field.inlinePredictionType = .yes
        field.smartQuotesType = .yes
        field.writingToolsBehavior = .complete
        assertQuiet(field)
    }

    func testTextView() {
        let view = UITextView()
        assertQuiet(view)
        view.autocorrectionType = .yes
        view.inlinePredictionType = .yes
        view.writingToolsBehavior = .complete
        assertQuiet(view)
    }

    func testSearchField() {
        let field = UISearchTextField()
        field.autocorrectionType = .default
        assertQuiet(field)
    }

    func testKeyboardAndSecureEntryStay() {
        let number = UITextField()
        number.keyboardType = .numberPad
        XCTAssertEqual(number.keyboardType, .numberPad)
        let secure = UITextField()
        secure.isSecureTextEntry = true
        XCTAssertTrue(secure.isSecureTextEntry)
    }

    func testNoCapitals() {
        let names = UITextField()
        names.autocapitalizationType = .words
        XCTAssertEqual(names.autocapitalizationType, .none)
        let notes = UITextView()
        notes.autocapitalizationType = .sentences
        XCTAssertEqual(notes.autocapitalizationType, .none)
    }

    func testInstallTwice() {
        QuietTextInput.install()
        let field = UITextField()
        field.autocorrectionType = .yes
        XCTAssertEqual(field.autocorrectionType, .no)
    }
}
