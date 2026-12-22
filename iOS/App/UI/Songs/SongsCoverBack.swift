import QuartzCore
import SwiftUI

// MARK: Back

/// The back of the riffle's front cover, turned over: the album's title, its artist with Play, Queue and More, and its
/// songs in a list that scrolls inside the cover, over the cover blurred under a veil. Built only for the cover that is
/// turned, and drawn with the same turn and place as its front, which the sleeves draw.
struct SleeveFlowBack: View {
    let album: Album
    let index: Int
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let state: SongsState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let angle = flow.turn
        let radians = angle * .pi / 180
        // In a riffle the front sleeve stands at its place along the flow.
        let layout = layout.placed(flow)
        let geometry = layout.geometry
        let placement = geometry.place(Double(index) - flow.pos)
        let shows = cos(radians) < 0
        let ready = flow.backReady
        let transform = reduceMotion ? placement.transform : CATransform3DConcat(geometry.turn(angle - 180), placement.transform)
        SleeveFlowBackContent(album: album, side: layout.side, radius: layout.radius, state: state, flow: flow)
            .overlay {
                // Shaded as it turns edge-on, like the front.
                if !reduceMotion, !ready {
                    RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
                        .fill(.black.opacity(abs(sin(radians)) * 0.35 + placement.shade))
                        .allowsHitTesting(false)
                }
            }
            .projectionEffect(ProjectionTransform(transform))
            .opacity(reduceMotion ? (1 - cos(radians)) / 2 : shows ? placement.opacity : 0)
            // The list scrolls and its songs play once the cover stands still on its back.
            .allowsHitTesting(ready)
            .accessibilityHidden(!shows)
            .offset(x: layout.front.minX, y: layout.front.minY)
    }
}

/// The back's contents, which only change with the album, so a frame of the turn moves them without building the
/// list again.
private struct SleeveFlowBackContent: View {
    /// The space between the cover's edges and the well of songs, and between the well's edges and the rows.
    static let wellInset: CGFloat = 6
    static let rowInset: CGFloat = 12

    let album: Album
    let side: CGFloat
    let radius: CGFloat
    let state: SongsState
    let flow: SleeveFlowModel
    @Environment(AppModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let inset = max(16, (side * 0.055).rounded())
        let cover = image ?? album.coverSong.flatMap(model.artwork.cachedThumbnail)
        let tint = cover?.listTint()
        // The songs sit in a well tinted with the cover's colour, a little inside the cover's edges.
        let well = RoundedRectangle(cornerRadius: max(0, radius - Self.wellInset), style: .continuous)
        ZStack {
            SleeveFlowShadow(width: side, height: side, corner: radius, blur: side * 0.035, y: side * 0.025)
            VStack(alignment: .leading, spacing: 0) {
                SongsAlbumTitle(album: album, state: state, titleID: "cover-back-title")
                    .padding(.horizontal, inset)
                    .padding(.top, inset)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // A swipe across the heading turns the cover back, since a swipe across a song shows its buttons.
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { flow.backHeading = $0 }
                List {
                    SongsAlbumSongs(album: album, state: state, rowBackground: .clear, tint: tint)
                        .listRowInsets(EdgeInsets(top: 0, leading: Self.rowInset, bottom: 0, trailing: Self.rowInset))
                }
                .listStyle(.plain)
                .songsTwoFingerPick(state: state)
                .onDisappear { if state.albumSelecting == album.id { state.stopSelecting() } }
                .animation(.snappy(duration: 0.25), value: state.albumSelecting)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                // The mask fades the ends of the list. The blur that the system adds at its edges covers the first songs
                // until the cover has turned over.
                .scrollEdgeEffectHidden(true, for: .all)
                .environment(\.defaultMinListRowHeight, 40)
                .contentMargins(.vertical, 6, for: .scrollContent)
                // A short list doesn't scroll, so a swipe across the empty part under it turns the cover.
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height - $0.contentOffset.y } action: { _, end in
                    flow.backSongsEnd = end
                }
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                           .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .background {
                    well.fill((tint ?? Theme.ink).opacity(tint == nil ? 0.04 : 0.08))
                        .overlay { well.strokeBorder((tint ?? Theme.ink).opacity(tint == nil ? 0.1 : 0.2), lineWidth: 0.5) }
                }
                .padding([.horizontal, .bottom], Self.wellInset)
            }
            .frame(width: side, height: side)
            .background { CoverBackdrop(cover: cover, size: side) }
            .clipShape(shape)
            // The paper edge of the front.
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
        }
        .frame(width: side, height: side)
        .task(id: model.coverRequest(album.coverSong)) {
            guard let song = album.coverSong else { return }
            image = await model.artwork.thumbnail(for: song)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tracks")
        .accessibilityIdentifier("cover-back")
    }
}
