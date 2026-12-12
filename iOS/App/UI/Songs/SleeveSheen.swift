import SwiftUI

/// The shrink wrap's sheen over a sleeve of the riffle, once its cover is loaded. A sleeve without a cover gets no
/// styles, so it gets no sheen either.
struct SleeveSheen: View {
    let song: Song?
    let shape: SleeveSheenShape
    let side: CGFloat
    let radius: CGFloat
    /// How far the sleeve stands from the front one, in albums, which sets its tilt.
    let offset: Double
    let vertical: Bool
    @Environment(AppModel.self) private var model
    @State private var covered = false

    var body: some View {
        if covered || song.map({ model.artwork.cachedThumbnail($0) != nil }) == true {
            SleeveSheenBands(shape: shape, side: side, radius: radius, offset: offset, vertical: vertical)
        } else {
            Color.clear
                .allowsHitTesting(false)
                .task(id: song?.coverID) {
                    guard let song else { return }
                    covered = await model.artwork.thumbnail(for: song) != nil
                }
        }
    }
}
