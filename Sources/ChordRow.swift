import SwiftUI

/// The chords of a line, each as far along the line as it comes in time, and never over the chord before it.
struct ChordRow: Layout {
    let fractions: [CGFloat]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            let fraction = fractions.indices.contains(index) ? fractions[index] : 0
            x = max(x, bounds.minX + fraction * max(0, bounds.width - size.width))
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: .unspecified)
            x += size.width + 8
        }
    }
}
