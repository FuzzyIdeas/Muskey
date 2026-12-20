import SwiftUI

/// Places its one child a little above the middle: the room above it and below it are as 1 to 1.6. The record and its
/// title sit this way on the iPhone's and iPad's player face, and on the TV's Now Playing.
struct RaisedCenter: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let size = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let free = max(0, bounds.height - size.height)
        child.place(at: CGPoint(x: bounds.midX, y: bounds.minY + free / 2.6), anchor: .top,
                    proposal: ProposedViewSize(width: bounds.width, height: size.height))
    }
}
