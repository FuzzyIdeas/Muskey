import SwiftUI
import UIKit

/// The drawn covers of the presets, kept while the app runs. A cover that isn't drawn yet is drawn off the main thread, and
/// the views that asked for it show it once it is.
@MainActor @Observable
final class PresetPictures {
    static let shared = PresetPictures()

    private var pictures: [String: UIImage] = [:]
    @ObservationIgnored private var drawing: Set<String> = []
    /// The last cover of each preset and size, which stays until a changed one is drawn.
    @ObservationIgnored private var last: [String: UIImage] = [:]
    /// The painted pictures that came, which draw the covers that wait for them again.
    private(set) var arrivals = 0

    private init() {
        NotificationCenter.default.addObserver(forName: PresetArt.arrived, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PresetPictures.shared.arrivals += 1 }
        }
    }

    /// The cover `pixels` wide, with the name printed on it when `named`.
    func picture(of preset: SongPreset, named: Bool, pixels: Int) -> UIImage? {
        _ = arrivals
        let look = Self.look(of: preset)
        let key = "\(look.key)|\(named ? preset.name : "")|\(pixels)", place = "\(preset.id)|\(named)|\(pixels)"
        if let picture = pictures[key] { return picture }
        guard drawing.insert(key).inserted else { return last[place] }
        let name = named ? preset.name : nil
        Task {
            let drawn = await Task.detached(priority: .userInitiated) { PresetCover.draw(look, name: name, pixels: pixels).map { UIImage(cgImage: $0) } }.value
            drawing.remove(key)
            // Covers of presets that changed since, and of other sizes.
            if pictures.count > 60 { (pictures, last) = ([:], [:]) }
            last[place] = drawn
            pictures[key] = drawn
        }
        return last[place]
    }

    /// Reading the measures of the examples takes a moment, which every frame of a riffle would wait for.
    @ObservationIgnored private static var looks: [String: (changed: Double, songs: Int, art: String?, arrivals: Int, look: PresetCover.Look)] = [:]

    private static func look(of preset: SongPreset) -> PresetCover.Look {
        let art = preset.art?.id, arrivals = art == nil ? 0 : PresetArt.arrivals
        if let known = looks[preset.id], known.changed == preset.changed, known.songs == preset.examples.count, known.art == art, known.arrivals == arrivals {
            return known.look
        }
        let look = PresetCover.Look(preset)
        looks[preset.id] = (preset.changed, preset.examples.count, art, arrivals, look)
        return look
    }
}

extension SleeveFlowOpener {
    /// The sleeves before the first album of a flow: the Recordings box while there are recordings, then the presets, the
    /// newest nearest to the albums. None until the flow has room for them (`SleeveFlowModel.lead`).
    @MainActor static func all(box: Bool, boxImage: UIImage?, presets: [SongPreset], lead: Int, side: CGFloat, scale: CGFloat) -> [SleeveFlowOpener] {
        guard lead > 0, lead == presets.count + (box ? 1 : 0) else { return [] }
        // Smaller than the screen's pixels: the drawing is soft lines, and a dozen of them stay in memory.
        let pixels = min(Int(side * scale), 720)
        return (box ? [SleeveFlowOpener(id: RecordingsBox.flipID, image: boxImage)] : [])
            + presets.map { SleeveFlowOpener(id: $0.id, image: PresetPictures.shared.picture(of: $0, named: true, pixels: pixels)) }
    }
}

/// A preset's cover at a size in points.
struct PresetCoverView: View {
    let preset: SongPreset
    let side: CGFloat
    var radius: CGFloat = 10
    var named = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if let picture = PresetPictures.shared.picture(of: preset, named: named, pixels: Int(side * scale)) {
                Image(uiImage: picture).resizable()
            } else {
                Theme.fill
            }
            if PresetPainting.shared.running.contains(preset.id) {
                Color.black.opacity(0.35)
                ProgressView().tint(.white)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
        .accessibilityHidden(true)
    }
}

/// A preset in the grid: its cover as one sleeve with its name under it. The iPhone's, the iPad's and the Apple TV's grids
/// show it.
struct PresetTileFace: View {
    let preset: SongPreset
    let layout: SongsSleeveLayout
    var playing = false
    var titleFont = Theme.font(13, .semibold)
    var textGap: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            PresetCoverView(preset: preset, side: layout.sleeve, radius: SongsSleeve.radius)
                .background {
                    SleeveFlowShadow(width: layout.sleeve, height: layout.sleeve, corner: SongsSleeve.radius,
                                     blur: layout.sleeve * 0.035, y: layout.sleeve * 0.025)
                }
                .padding(.bottom, textGap)
            Text(verbatim: preset.name)
                .font(titleFont)
                .foregroundStyle(playing ? Theme.honeyText : Theme.ink)
                // A single long word shrinks on a narrow tile, where two lines would break it in the middle.
                .lineLimit(preset.name.contains(" ") ? 2 : 1)
                .minimumScaleFactor(0.75)
                .frame(width: layout.sleeve, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: layout.tile, alignment: .topLeading)
    }
}
