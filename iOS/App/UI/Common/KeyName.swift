import SwiftUI
import UIKit

/// Key names as the HUD and the web remote spell them: flats for the major keys that have them, C♯ and G♯ for the
/// minor keys, so a key reads the way a chord chart writes it.
enum KeySpelling {
    static func tonic(_ key: MusicKey) -> String { key.tonicName }

    /// "F♯ major", "C♯ minor", for VoiceOver.
    static func spoken(_ key: MusicKey) -> String { key.longName }

    /// The key that is heard: the song's key moved by the shift, named in the other mode when `relative` is set.
    static func heard(_ key: MusicKey, shift: Int, relative: Bool) -> MusicKey {
        let moved = key.transposed(shift)
        return relative ? moved.relative : moved
    }
}

/// A key's tonic with its sharp or flat faded, so the letter reads first, and a small m after a minor key.
struct KeyNameText: View {
    let key: MusicKey
    var size: CGFloat
    var weight: Font.Weight = .semibold
    /// How much the sharp or flat shows: the ring fades it less than the pills.
    var accidental: Double = 0.45

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            ForEach(Array(KeySpelling.tonic(key).enumerated()), id: \.offset) { _, character in
                Text(String(character)).opacity("♯♭".contains(character) ? accidental : 1)
            }
            if key.minor {
                Text("m")
                    .font(Theme.font(size * 0.74, .semibold))
                    .opacity(0.72)
                    .padding(.leading, size * 0.04)
            }
        }
        .font(Theme.font(size, weight))
        .fixedSize()
    }

    /// The width that the name takes at `size` in bold, measured with the same fonts, for fitting it in a circle.
    static func width(of key: MusicKey, size: CGFloat) -> CGFloat {
        let tonic = KeySpelling.tonic(key).map { TextWidth.of(String($0), size: size, weight: .bold) }.reduce(0, +)
        return tonic + (key.minor ? TextWidth.of("m", size: size * 0.74, weight: .semibold) + size * 0.04 : 0)
    }
}

/// The width of a line in the app's rounded font, as `Theme.font` sets it.
enum TextWidth {
    static func of(_ text: String, size: CGFloat, weight: UIFont.Weight, digits: Bool = false) -> CGFloat {
        let base = digits ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }
}
