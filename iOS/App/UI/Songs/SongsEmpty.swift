import SwiftUI

/// The songs face while the library has no songs and nothing plays: the cover flow with one sleeve in front, and the
/// ways to add songs on a glass panel over its lower half. The `--empty-look=grid` flag puts the same panel over a grid of
/// blank sleeves and records instead, for comparing the two in screenshots.
struct SongsEmpty: View {
    let state: SongsState

    static let cover = UIImage(named: "EmptyCover")
    private static let grid = ProcessInfo.processInfo.arguments.contains("--empty-look=grid")

    var body: some View {
        if Self.grid {
            SongsEmptyGrid(state: state)
        } else {
            SongsEmptyCover(state: state)
        }
    }

    /// The height kept free at the bottom for Search, Settings and Record.
    static let controls: CGFloat = 76
}

// MARK: Cover

/// The cover flow as the albums show it in portrait: the sleeve with the cover in front, as wide as the screen, and
/// blank sleeves stacked above and below it, with the ways to add songs over its lower half. In a row, as in landscape,
/// the stacks go left and right.
private struct SongsEmptyCover: View {
    let state: SongsState

    var body: some View {
        GeometryReader { geo in
            let layout = SleeveFlowLayout(size: geo.size, vertical: geo.size.height >= geo.size.width, insets: geo.safeAreaInsets)
            let geometry = layout.geometry
            let side = layout.side
            let count = Int(geometry.range.rounded(.down))
            ZStack(alignment: .topLeading) {
                ZStack {
                    ForEach(Array(-count ... count).filter { $0 != 0 }, id: \.self) { d in
                        let placement = geometry.place(Double(d))
                        SongsBlankSleeve(index: d + count, side: side, radius: layout.radius)
                            .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade)) }
                            .projectionEffect(ProjectionTransform(placement.transform))
                            .opacity(placement.opacity)
                            .zIndex(placement.zIndex)
                    }
                    sleeve(side, radius: layout.radius)
                        .zIndex(geometry.place(0).zIndex)
                }
                .frame(width: side, height: side)
                .offset(x: layout.front.minX, y: layout.front.minY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                SongsEmptyPanel(state: state)
                    .padding(10)
                    .frame(width: side, height: side, alignment: .bottom)
                    .offset(x: layout.front.minX, y: layout.front.minY)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
    }

    /// The cover printed on the sleeve in front, lit like the sleeves of the albums.
    private func sleeve(_ side: CGFloat, radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return cover
            .frame(width: side, height: side)
            .clipShape(shape)
            .overlay {
                LinearGradient(stops: [.init(color: .white.opacity(0.1), location: 0), .init(color: .clear, location: 0.45)],
                               startPoint: .leading, endPoint: .trailing)
                    .clipShape(shape)
            }
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
    }

    @ViewBuilder private var cover: some View {
        if let image = SongsEmpty.cover {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            SongsPalette.honey
        }
    }
}

// MARK: Grid

private struct SongsEmptyGrid: View {
    let state: SongsState
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width - 32
            let layout = SongsSleeveLayout(width: width)
            let rowHeight = layout.sleeve + 30
            let rows = Int(geo.size.height / (rowHeight + 14)) + 1
            ZStack {
                VStack(alignment: .leading, spacing: 14) {
                    // A shelf of sleeves with their records, then a shelf of records out of their sleeves.
                    ForEach(0 ..< rows, id: \.self) { row in
                        HStack(alignment: .top, spacing: SongsSleeveLayout.gutter) {
                            ForEach(0 ..< layout.columns, id: \.self) { column in
                                SongsBlankTile(index: row * layout.columns + column, layout: layout, vinyl: row % 2 == 1)
                            }
                        }
                    }
                }
                .padding(.top, 12)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .clipped()
                // One layer, so the records stay behind their sleeves when the grid fades.
                .compositingGroup()
                .opacity(colorScheme == .dark ? 0.5 : 0.7)
                .mask(LinearGradient(colors: [.black, .black.opacity(0.8), .black.opacity(0.15)], startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                SongsEmptyPanel(state: state)
                    .frame(maxWidth: min(width, 420))
                    .padding(.bottom, SongsEmpty.controls)
            }
        }
    }
}

/// A sleeve with nothing printed on it but a sunset, with its record pulled out, or the record alone with a sunset on its
/// label, where an album would be.
private struct SongsBlankTile: View {
    let index: Int
    let layout: SongsSleeveLayout
    let vinyl: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if vinyl {
                let sky = SongsBlankSleeve.sky(index)
                // About as wide as a sleeve, as a record is, in the middle of the room that a sleeve and its record take.
                SongsDisc(size: layout.sleeve, image: nil, blank: [sky.top, sky.bottom])
                    .frame(width: layout.sleeve, height: layout.sleeve)
                    .frame(width: layout.tile)
            } else {
                let disc = layout.sleeve * 0.92
                ZStack(alignment: .leading) {
                    SongsDisc(size: disc, image: nil, blank: [SongsBlankSleeve.sky(index + 3).top, SongsBlankSleeve.sky(index + 3).bottom])
                        .frame(width: disc, height: disc)
                        .offset(x: layout.sleeve * (1 + SongsSleeveLayout.pulledPeek) - disc)
                    SongsBlankSleeve(index: index, side: layout.sleeve, radius: SongsSleeve.radius)
                }
                .frame(width: layout.tile, height: layout.sleeve, alignment: .leading)
            }
            Capsule().fill(Theme.fill).frame(width: layout.tile * 0.7, height: 9)
            Capsule().fill(Theme.fill).frame(width: layout.tile * 0.45, height: 8)
        }
        .frame(width: layout.tile, alignment: .leading)
    }
}

/// A sleeve with nothing printed on it but a sunset and a pale sun.
private struct SongsBlankSleeve: View {
    let index: Int
    let side: CGFloat
    let radius: CGFloat

    /// The hues at the top and bottom of each sleeve: dusk skies over warm horizons.
    private static let skies: [(top: Double, bottom: Double)] = [(300, 40), (20, 70), (260, 10), (74, 30), (330, 60), (230, 330)]

    static func sky(_ index: Int) -> (top: Color, bottom: Color) {
        let sky = skies[((index * 5) % skies.count + skies.count) % skies.count]
        return (Color(Theme.oklch(0.82, 0.07, sky.top)), Color(Theme.oklch(0.8, 0.11, sky.bottom)))
    }

    var body: some View {
        let sky = Self.sky(index)
        LinearGradient(colors: [sky.top, sky.bottom], startPoint: .top, endPoint: .bottom)
            .overlay(alignment: .bottom) {
                Circle()
                    .fill(.white.opacity(0.35))
                    .frame(width: side * 0.36)
                    .offset(y: side * 0.06)
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: Panel

/// The ways to add songs: copy a folder from Files, open the Muskey folder in Files, paste a link in the search bar,
/// or pair a Mac.
private struct SongsEmptyPanel: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var copy = FolderCopy()
    @State private var choosing = false

    /// The current Mac, read with `version` since the Mac isn't observable.
    private var paired: Bool {
        _ = state.version
        return model.mac?.current != nil
    }

    var body: some View {
        VStack(spacing: 12) {
            // Two even lines on an iPhone, rather than a last line with two words.
            Text("Add songs from the Files app,\na link or a Mac")
                .font(Theme.font(15, .semibold))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("empty-line")
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    SongsCapsuleButton(title: "Choose Folder", systemImage: "folder", tint: SongsPalette.honey,
                                       textColor: SongsPalette.honeyInk, height: 40, fill: true) {
                        Haptics.tap()
                        choosing = true
                    }
                    .disabled(copy.copying)
                    .accessibilityIdentifier("empty-choose-folder")
                    SongsCapsuleButton(title: "Open Files", systemImage: "folder.badge.gearshape", tint: Theme.card.opacity(0.8),
                                       textColor: Theme.ink, height: 40, fill: true) {
                        FolderCopy.openFiles(openURL)
                    }
                    .accessibilityIdentifier("empty-open-files")
                }
                GridRow {
                    SongsCapsuleButton(title: "Add a Link", systemImage: "link", tint: Theme.card.opacity(0.8),
                                       textColor: Theme.ink, height: 40, fill: true) {
                        state.openSearch()
                    }
                    .gridCellColumns(paired ? 2 : 1)
                    .accessibilityIdentifier("empty-add-link")
                    if !paired {
                        SongsCapsuleButton(title: "Pair a Mac", systemImage: "qrcode.viewfinder", tint: Theme.card.opacity(0.8),
                                           textColor: Theme.ink, height: 40, fill: true) {
                            Haptics.tap()
                            state.showPairing = true
                        }
                        .accessibilityIdentifier("empty-pair")
                    }
                }
            }
            if copy.status != nil { FolderCopyStatus(copy: copy) }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .animation(.snappy(duration: 0.25), value: copy.status)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case let .success(folder) = result else { return }
            copy.copy(folder, model: model)
        }
    }
}
