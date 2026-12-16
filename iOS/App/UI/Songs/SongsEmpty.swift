import SwiftUI

/// The songs face while the library has no songs and nothing plays: a record sleeve with a glowing cover, and the ways
/// to add songs on a glass panel over its lower half. The `--empty-look=grid` flag puts the same panel over a grid of
/// blank sleeves instead, for comparing the two in screenshots.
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

private struct SongsEmptyCover: View {
    let state: SongsState
    @Environment(\.colorScheme) private var colorScheme

    /// The share of the sleeve's width that the record shows beside it.
    private let peek: CGFloat = 0.1

    var body: some View {
        GeometryReader { geo in
            let side = min((geo.size.width - 40) / (1 + peek), (geo.size.height - SongsEmpty.controls) * 0.8, 440)
            let disc = side * 0.94
            VStack(spacing: 0) {
                Spacer(minLength: 12)
                ZStack(alignment: .leading) {
                    SongsDisc(size: disc, image: SongsEmpty.cover)
                        .modifier(SongsShadow(on: true, radius: disc * 0.04, y: disc * 0.03))
                        .offset(x: side * (1 + peek) - disc)
                    sleeve(side)
                        .overlay(alignment: .bottom) {
                            SongsEmptyPanel(state: state).padding(10)
                        }
                }
                .frame(width: side * (1 + peek), height: side, alignment: .leading)
                .background { glow(side) }
                Spacer(minLength: 12)
                Color.clear.frame(height: SongsEmpty.controls)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    /// The cover printed on a sleeve, lit like the sleeves of the albums.
    private func sleeve(_ side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return cover
            .frame(width: side, height: side)
            .clipShape(shape)
            .overlay {
                LinearGradient(stops: [.init(color: .white.opacity(0.1), location: 0), .init(color: .clear, location: 0.45)],
                               startPoint: .leading, endPoint: .trailing)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
            .modifier(SongsShadow(on: true, radius: side * 0.035, y: side * 0.025))
    }

    /// The cover's colours spread out behind the sleeve, as the record's glow on the player.
    private func glow(_ side: CGFloat) -> some View {
        cover
            .frame(width: side * 1.3, height: side * 1.3)
            .saturation(1.5)
            .blur(radius: side * 0.2)
            .opacity(colorScheme == .dark ? 0.7 : 0.95)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
                    ForEach(0 ..< rows, id: \.self) { row in
                        HStack(alignment: .top, spacing: SongsSleeveLayout.gutter) {
                            ForEach(0 ..< layout.columns, id: \.self) { column in
                                SongsBlankTile(index: row * layout.columns + column, layout: layout)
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

/// A sleeve with nothing printed on it but a sunset, and a record peeking out, where an album would be.
private struct SongsBlankTile: View {
    let index: Int
    let layout: SongsSleeveLayout

    /// The hues at the top and bottom of each sleeve: dusk skies over warm horizons.
    private static let skies: [(top: Double, bottom: Double)] = [(300, 40), (20, 70), (260, 10), (74, 30), (330, 60), (230, 330)]

    var body: some View {
        let sky = Self.skies[(index * 5) % Self.skies.count]
        let disc = layout.sleeve * 0.92
        let shape = RoundedRectangle(cornerRadius: SongsSleeve.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .leading) {
                Circle()
                    .fill(Theme.vinyl)
                    .frame(width: disc, height: disc)
                    .offset(x: layout.sleeve * (1 + SongsSleeveLayout.restingPeek) - disc)
                LinearGradient(colors: [Color(Theme.oklch(0.82, 0.07, sky.top)), Color(Theme.oklch(0.8, 0.11, sky.bottom))],
                               startPoint: .top, endPoint: .bottom)
                    .overlay(alignment: .bottom) {
                        Circle()
                            .fill(.white.opacity(0.35))
                            .frame(width: layout.sleeve * 0.36)
                            .offset(y: layout.sleeve * 0.06)
                    }
                    .frame(width: layout.sleeve, height: layout.sleeve)
                    .clipShape(shape)
            }
            .frame(width: layout.tile, height: layout.sleeve, alignment: .leading)
            Capsule().fill(Theme.fill).frame(width: layout.tile * 0.7, height: 9)
            Capsule().fill(Theme.fill).frame(width: layout.tile * 0.45, height: 8)
        }
        .frame(width: layout.tile, alignment: .leading)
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
