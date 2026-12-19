import SwiftUI

extension EnvironmentValues {
    /// The face is up and its page turn has ended, so its controls can be Liquid Glass. While the page turns, each face
    /// is faded and tipped as a whole, and on an iPhone the glass of a faded face is drawn out of place: the songs face's
    /// pill rose and merged with the buttons under it into one tall blob, and the dock reached past the bottom of the
    /// screen, both until the face was fully opaque again. The simulator draws it right, so only a device shows it.
    @Entry var pageGlass = true
}

extension View {
    /// Liquid Glass for a control of the player or the songs face, and a plain shape that looks like it while the page
    /// turns (`pageGlass`). The glass comes back once the turn ends, under the stand-in, which fades out over it.
    func faceGlass(_ glass: Glass = .regular, in shape: some Shape, tint: Color? = nil) -> some View {
        modifier(FaceGlass(glass: glass, shape: shape, tint: tint))
    }
}

private struct FaceGlass<S: Shape>: ViewModifier {
    let glass: Glass
    let shape: S
    let tint: Color?
    @Environment(\.pageGlass) private var on

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(Theme.glassStandIn)
                    if let tint { shape.fill(tint.opacity(0.6)) }
                    shape.stroke(Theme.glassStandInEdge, lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
                .opacity(on ? 0 : 1)
                // In place at once when a turn starts, and fading out over the glass once the turn has ended.
                .animation(on ? .easeOut(duration: 0.25) : nil, value: on)
                .allowsHitTesting(false)
            }
            .glassEffect(on ? glass : .identity, in: shape)
    }
}
