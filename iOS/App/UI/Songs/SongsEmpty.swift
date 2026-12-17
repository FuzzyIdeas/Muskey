import SwiftUI

/// The songs face while the library has no songs and nothing plays: the cover flow with one sleeve in front, and the
/// ways to add songs as four square buttons over the whole of it. The `--empty-look=grid` flag puts the same buttons in
/// front of a blurred grid of blank sleeves and records instead, for comparing the two in screenshots.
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

/// The cover flow as the albums show it in portrait: the sleeve with the cover in front, as wide as the screen, one
/// blank sleeve above it and one below, and the ways to add songs over the whole cover. In a row, as in landscape, the
/// blank sleeves stand left and right.
private struct SongsEmptyCover: View {
    let state: SongsState

    var body: some View {
        GeometryReader { geo in
            let layout = SleeveFlowLayout(size: geo.size, vertical: geo.size.height >= geo.size.width, insets: geo.safeAreaInsets)
            let geometry = layout.geometry
            let side = layout.side
            ZStack(alignment: .topLeading) {
                ZStack {
                    ForEach([-1, 1], id: \.self) { d in
                        let placement = geometry.place(Double(d))
                        SongsBlankSleeve(index: d + 1, side: side, radius: layout.radius)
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
                SongsEmptyChoices(state: state, inset: 12)
                    .frame(width: side, height: side)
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
            // The square of buttons in the middle of the room above Search, Settings and Record.
            let choices = min(width, 380, geo.size.height - SongsEmpty.controls - 80)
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
                // One layer, so the records stay behind their sleeves when the grid fades, on a plane far behind the
                // buttons: smaller, out of focus and faded.
                .compositingGroup()
                .scaleEffect(0.92)
                .blur(radius: 9)
                .opacity(colorScheme == .dark ? 0.55 : 0.75)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                SongsEmptyChoices(state: state, inset: 0)
                    .frame(width: choices, height: choices)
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

// MARK: Choices

/// The ways to add songs, as square buttons in two rows that fill the square they are given: copy a folder from Files,
/// open the Muskey folder in Files, paste a link in the search bar, or pair a Mac. With a Mac paired, Add a Link takes
/// the whole second row. The state of a folder copy shows under the square.
private struct SongsEmptyChoices: View {
    let state: SongsState
    /// The room between the buttons and the edges of the square, which is the sleeve's cover in the cover flow.
    let inset: CGFloat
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
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                SongsChoiceTile(title: "Choose Folder", systemImage: "folder", primary: true) {
                    Haptics.tap()
                    choosing = true
                }
                .disabled(copy.copying)
                .accessibilityIdentifier("empty-choose-folder")
                SongsChoiceTile(title: "Open Files", systemImage: "folder.badge.gearshape") {
                    FolderCopy.openFiles(openURL)
                }
                .accessibilityIdentifier("empty-open-files")
            }
            GridRow {
                SongsChoiceTile(title: "Add a Link", systemImage: "link") {
                    state.openSearch()
                }
                .gridCellColumns(paired ? 2 : 1)
                .accessibilityIdentifier("empty-add-link")
                if !paired {
                    SongsChoiceTile(title: "Pair a Mac", systemImage: "qrcode.viewfinder") {
                        Haptics.tap()
                        state.showPairing = true
                    }
                    .accessibilityIdentifier("empty-pair")
                }
            }
        }
        .padding(inset)
        .overlay(alignment: .bottom) {
            if copy.status != nil {
                FolderCopyStatus(copy: copy)
                    .alignmentGuide(.bottom) { $0[.top] - 14 }
            }
        }
        .animation(.snappy(duration: 0.25), value: copy.status)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case let .success(folder) = result else { return }
            copy.copy(folder, model: model)
        }
    }
}

/// A square glass button with a large symbol over its title. Choose Folder is the honey one.
private struct SongsChoiceTile: View {
    let title: LocalizedStringKey
    let systemImage: String
    var primary = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 30, weight: .medium))
                    .frame(height: 34)
                Text(title)
                    .themeFont(16, .bold)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(primary ? SongsPalette.honeyInk : Theme.ink)
            .opacity(isEnabled ? 1 : 0.45)
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(primary ? SongsPalette.honey : Theme.card.opacity(0.6)).interactive(), in: shape)
    }
}
