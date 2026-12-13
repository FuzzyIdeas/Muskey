import AppKit
import ObjectiveC

/// Text typed in Muskey is names, titles, links and search queries, so its text fields and text views offer no Siri
/// button, no predicted text, no corrections or completions, and no spelling marks. AppKit decides each of these per
/// view, so the getters are replaced on NSTextView and NSTextField at launch, before any window is made. Field editors,
/// SwiftUI's text fields and every view made later inherit the answers. Writing Tools stays in the context menu.
enum QuietTextInput {
    static func install() {
        // The Siri button that macOS 27 floats beside the caret.
        answer(false, for: "allowsWritingToolsAffordance", in: NSTextView.self)
        answer(false, for: "allowsWritingToolsAffordance", in: NSTextField.self)
        answer(false, for: "isAutomaticTextCompletionEnabled", in: NSTextField.self)
        for getter in ["isAutomaticTextCompletionEnabled", "isAutomaticSpellingCorrectionEnabled", "isContinuousSpellCheckingEnabled",
                       "isGrammarCheckingEnabled"]
        {
            answer(false, for: getter, in: NSTextView.self)
        }
        // The text input traits, read by the predicted text and the completion list of macOS 14 and later.
        for getter in ["inlinePredictionType", "autocorrectionType", "spellCheckingType", "grammarCheckingType", "textCompletionType",
                       "mathExpressionCompletionType"]
        {
            answer(NSTextInputTraitType.no.rawValue, for: getter, in: NSTextView.self)
        }
    }

    private static func answer(_ value: Bool, for getter: String, in cls: AnyClass) {
        let block: @convention(block) (AnyObject) -> Bool = { _ in value }
        class_replaceMethod(cls, NSSelectorFromString(getter), imp_implementationWithBlock(block), "B16@0:8")
    }

    private static func answer(_ value: Int, for getter: String, in cls: AnyClass) {
        let block: @convention(block) (AnyObject) -> Int = { _ in value }
        class_replaceMethod(cls, NSSelectorFromString(getter), imp_implementationWithBlock(block), "q16@0:8")
    }
}
