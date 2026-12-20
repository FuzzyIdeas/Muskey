import SwiftUI
import UIKit

/// Haptic ticks: each semitone of the ring, each 1% of tempo, the flip of the page and the snap of a loop's ends.
@MainActor
enum Haptics {
    private static let selection = UISelectionFeedbackGenerator()
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let notification = UINotificationFeedbackGenerator()

    static func tick() { selection.selectionChanged() }
    static func tap() { light.impactOccurred() }
    static func flip() { medium.impactOccurred() }
    /// Something that was asked for didn't happen: a list with nothing to shuffle, an order that wasn't saved.
    static func warning() { notification.notificationOccurred(.warning) }
    /// Something slow that was asked for is done: the library was deleted.
    static func success() { notification.notificationOccurred(.success) }
}

/// The round glass button of the top row (Songs, Share), as in the web remote.
struct GlassCircleButton: View {
    let systemImage: String
    let label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
        }
        .faceGlass(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

extension EnvironmentValues {
    /// Set on the Settings sheet, its Help pages and the pairing sheet, whose text is a step smaller than the faces'.
    @Entry var compactText = false
}

extension Theme {
    /// A text size of the faces, a step smaller with `compactText`: 17 and 16 become 15 and 14, 15 to 13 lose a point,
    /// and the smaller sizes half a point.
    static func size(_ size: CGFloat, compact: Bool) -> CGFloat {
        guard compact else { return size }
        return size >= 16 ? size - 2 : size >= 13 ? size - 1 : size - 0.5
    }
}

/// `Theme.font`, or a symbol's size, read against `compactText`.
private struct ThemeFont: ViewModifier {
    @Environment(\.compactText) private var compact
    let size: CGFloat
    let weight: Font.Weight
    let rounded: Bool

    func body(content: Content) -> some View {
        let size = Theme.size(size, compact: compact)
        content.font(rounded ? Theme.font(size, weight) : .system(size: size, weight: weight))
    }
}

extension View {
    /// `Theme.font(size, weight)`, a step smaller on the Settings sheet and its pages.
    func themeFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(ThemeFont(size: size, weight: weight, rounded: true))
    }

    /// A symbol's `.system(size:weight:)`, a step smaller on the Settings sheet and its pages.
    func symbolFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(ThemeFont(size: size, weight: weight, rounded: false))
    }
}

/// A small capsule with a value or a state, like the web remote's pills.
struct Pill: View {
    let text: String
    var tint: Color = Theme.fill
    var textColor: Color = Theme.ink
    /// The height of the buttons beside the pill, which it takes so that their tops and bottoms line up.
    var height: CGFloat?
    /// Whether the pill widens to its share of the row, with its whole text centred on one line.
    var fill = false
    /// The corner radius beside buttons that match a cover's corners. Without one, the pill is a capsule.
    var radius: CGFloat?

    var body: some View {
        Text(text)
            .monospacedDigit()
            .themeFont(13, .semibold)
            .foregroundStyle(textColor)
            .fixedSize(horizontal: fill, vertical: false)
            .padding(.horizontal, height == nil ? 10 : 12)
            .padding(.vertical, 5)
            .frame(maxWidth: fill ? .infinity : nil, minHeight: height)
            .background(tint, in: radius.map { AnyShape(RoundedRectangle(cornerRadius: $0, style: .continuous)) } ?? AnyShape(Capsule()))
    }
}

/// The name of a song or an album inside a pill's sentence, in quotes, so that `Added 2 songs to “Road Trip”` reads as
/// a name, as the Mac's pills write it. The words that stand in before a name is known (`album`, `song`, `3 songs`)
/// stay bare.
func quotedName(_ name: String) -> String {
    let words = name.split(separator: " ")
    let standIn = ["album", "song", "songs"].contains(name.lowercased())
        || words.count == 2 && Int(words[0]) != nil && ["song", "songs"].contains(words[1].lowercased())
    return standIn ? name : "“\(name)”"
}

/// Time as m:ss, or h:mm:ss from an hour, so a long mix or session never reads as hundreds of minutes.
func timeText(_ t: TimeInterval) -> String {
    let s = max(0, Int(t.rounded(.down)))
    guard s >= 3600 else { return "\(s / 60):" + String(format: "%02d", s % 60) }
    return "\(s / 3600):" + String(format: "%02d:%02d", s / 60 % 60, s % 60)
}
