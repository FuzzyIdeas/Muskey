import SwiftUI

/// Like and Dislike for the song that plays in a preset: what was said about it there, and what a click says.
struct BlendVerdict {
    var kind: SongPreset.Verdict.Kind?
    var judge: (SongPreset.Verdict.Kind) -> Void
}

extension EnvironmentValues {
    /// Nil while no preset plays, which leaves the buttons out.
    @Entry var blendVerdict: BlendVerdict?
}

/// The two buttons in the bottom corners of the square around a circle, which the circle leaves empty: under the record of
/// the wide layout and under the card's ring of keys. Nothing moves when a preset starts or ends.
struct BlendVerdictCorners: ViewModifier {
    let palette: Palette
    @Environment(\.blendVerdict) private var verdict

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottomLeading) { button(.excluded).transition(.opacity) }
            .overlay(alignment: .bottomTrailing) { button(.liked).transition(.opacity) }
            .animation(.easeOut(duration: 0.2), value: verdict == nil)
            .animation(.easeOut(duration: 0.12), value: verdict?.kind)
    }

    @ViewBuilder private func button(_ kind: SongPreset.Verdict.Kind) -> some View {
        if let verdict {
            let like = kind == .liked, on = verdict.kind == kind, name = like ? "Like" : "Dislike", key = like ? "Y" : "X"
            RoundButton(symbol: (like ? "hand.thumbsup" : "hand.thumbsdown") + (on ? ".fill" : ""), help: "\(name) (\(key))", label: name, key: key, isOn: on,
                        size: 22, labelAfter: !like, palette: palette) { verdict.judge(kind) }
                .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}
