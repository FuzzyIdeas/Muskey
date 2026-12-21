import SwiftUI

/// The turn itself, drawn frame by frame: the bottom edge comes up towards the eye, as the finger pushed it, and a
/// turn back brings the top edge down again, as the pull down past the top of the list does. The recording screen's
/// field turns over to its recordings the same way, and the TV's record to the songs of its album.
struct DiscFlip<Back: View>: ViewModifier, Animatable {
    var progress: Double
    let back: Back

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let angle = progress * 180
        let front = angle <= 90
        ZStack {
            content
                .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
                .opacity(front ? 1 : 0)
                .allowsHitTesting(front)
                .accessibilityHidden(!front)
            // The list is only built while the disc turns or shows it.
            if progress > 0.001 {
                back
                    .rotation3DEffect(.degrees(angle - 180), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
                    .opacity(front ? 0 : 1)
                    .allowsHitTesting(!front)
                    .accessibilityHidden(front)
            }
        }
        // Drawn from `progress` alone, so the scroll view inside the list doesn't animate on its own (RootView).
        .transaction { $0.animation = nil }
    }
}
