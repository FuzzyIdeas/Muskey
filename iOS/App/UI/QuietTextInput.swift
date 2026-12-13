import ObjectiveC
import UIKit

/// Turns off what iOS adds to typing, in every text field and text view of the app: capitals, autocorrection, spell and
/// grammar checking, inline predictions (the grey text after the caret), smart quotes, dashes and spaces, math completion
/// and Writing Tools with its Siri button. With autocorrection and spell checking off, iOS also leaves out the QuickType
/// bar above the keyboard. Every field of the app holds a name, a link or a search, where those only get in the way.
///
/// There is no app-wide switch for these, so `install()` replaces their getters and setters on `UITextField` and
/// `UITextView` at launch, the way Muskey's Mac app hides the Siri button. Views made later, SwiftUI's fields among
/// them, inherit the change. Whatever a view sets, its getter answers off and its setter stores off, and every field
/// writes the values once more as it becomes first responder, so the keyboard reads them off on either path. The
/// keyboard type and secure entry are left alone.
@MainActor enum QuietTextInput {
    /// The property, and the value that turns it off. All of them are `NSInteger` enums of `UITextInputTraits`.
    static let traits: [(name: String, off: Int)] = [
        ("autocapitalizationType", UITextAutocapitalizationType.none.rawValue),
        ("autocorrectionType", UITextAutocorrectionType.no.rawValue),
        ("spellCheckingType", UITextSpellCheckingType.no.rawValue),
        ("grammarCheckingType", UITextGrammarCheckingType.no.rawValue),
        ("inlinePredictionType", UITextInlinePredictionType.no.rawValue),
        ("smartQuotesType", UITextSmartQuotesType.no.rawValue),
        ("smartDashesType", UITextSmartDashesType.no.rawValue),
        ("smartInsertDeleteType", UITextSmartInsertDeleteType.no.rawValue),
        ("mathExpressionCompletionType", UITextMathExpressionCompletionType.no.rawValue),
        ("writingToolsBehavior", UIWritingToolsBehavior.none.rawValue),
    ]

    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        for base in [UITextField.self, UITextView.self] as [AnyClass] {
            quiet(base, since: nil)
            quietBecomingFirstResponder(base)
        }
        // Subclasses that implement a getter or a setter of their own, which the change on their superclass misses.
        for name in ["UISearchTextField", "SwiftUI.UIKitTextField", "_TtC7SwiftUI14UIKitTextField", "SwiftUI.UIKitTextView",
                     "_TtC7SwiftUI13UIKitTextView", "SwiftUI.TextEditorTextView", "_TtC7SwiftUI18TextEditorTextView"]
        {
            guard let subclass = NSClassFromString(name), let superclass = class_getSuperclass(subclass) else { continue }
            quiet(subclass, since: superclass)
        }
    }

    /// Replaces the getter and the setter of every trait on `cls`. With `superclass`, only the ones that `cls`
    /// implements itself.
    private static func quiet(_ cls: AnyClass, since superclass: AnyClass?) {
        for (name, off) in traits {
            let getter = NSSelectorFromString(name)
            let setter = Self.setter(for: name)
            if own(cls, getter, since: superclass) {
                let answer: @convention(block) (AnyObject) -> Int = { _ in off }
                class_replaceMethod(cls, getter, imp_implementationWithBlock(answer), "q16@0:8")
            }
            if own(cls, setter, since: superclass), class_getInstanceMethod(cls, setter) != nil {
                typealias Setter = @convention(c) (AnyObject, Selector, Int) -> Void
                let original = unsafeBitCast(class_getMethodImplementation(cls, setter), to: Setter.self)
                let store: @convention(block) (AnyObject, Int) -> Void = { object, _ in original(object, setter, off) }
                class_replaceMethod(cls, setter, imp_implementationWithBlock(store), "v24@0:8q16")
            }
        }
    }

    /// `setAutocorrectionType:` for `autocorrectionType`.
    static func setter(for name: String) -> Selector {
        NSSelectorFromString("set\(name.prefix(1).uppercased())\(name.dropFirst()):")
    }

    /// Whether `cls` should get its own replacement of `selector`: always for a base class, which adds the getter when
    /// it has none, and for a subclass only when it implements the method itself.
    private static func own(_ cls: AnyClass, _ selector: Selector, since superclass: AnyClass?) -> Bool {
        guard let superclass else { return true }
        guard let method = class_getInstanceMethod(cls, selector) else { return false }
        return method != class_getInstanceMethod(superclass, selector)
    }

    /// Writes every trait off through its setter right before the view takes the keyboard, for a keyboard that reads
    /// the stored traits rather than the getters. Secure fields are left as they are.
    private static func quietBecomingFirstResponder(_ cls: AnyClass) {
        let selector = #selector(UIResponder.becomeFirstResponder)
        guard class_getInstanceMethod(cls, selector) != nil else { return }
        typealias Become = @convention(c) (AnyObject, Selector) -> Bool
        typealias Setter = @convention(c) (AnyObject, Selector, Int) -> Void
        let original = unsafeBitCast(class_getMethodImplementation(cls, selector), to: Become.self)
        let setters = traits.map { (selector: Self.setter(for: $0.name), off: $0.off) }
        let become: @convention(block) (AnyObject) -> Bool = { object in
            let secure = (object as? UITextField)?.isSecureTextEntry == true || (object as? UITextView)?.isSecureTextEntry == true
            if !secure, let cls = object_getClass(object) {
                for (setter, off) in setters where object.responds(to: setter) {
                    unsafeBitCast(class_getMethodImplementation(cls, setter), to: Setter.self)(object, setter, off)
                }
            }
            return original(object, selector)
        }
        class_replaceMethod(cls, selector, imp_implementationWithBlock(become), "B16@0:8")
    }
}
