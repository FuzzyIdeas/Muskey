import SwiftUI

/// The songs face while the library has no songs and nothing plays: the cover flow with one sleeve in front, and the
/// ways to add songs as a glass list over its lower half. The `--empty-look=grid` flag puts the same list in front of a
/// blurred grid of blank sleeves and records instead, for comparing the two in screenshots.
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
/// blank sleeve above it and one below, and the ways to add songs over the lower half of the cover. In a row, as in
/// landscape, the blank sleeves stand left and right.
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
                SongsEmptyChoices(state: state)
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
                // One layer, so the records stay behind their sleeves when the grid fades, on a plane far behind the
                // list: smaller, out of focus and faded.
                .compositingGroup()
                .scaleEffect(0.92)
                .blur(radius: 9)
                .opacity(colorScheme == .dark ? 0.55 : 0.75)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                SongsEmptyChoices(state: state)
                    .frame(maxWidth: min(width, 400))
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

/// The ways to add songs, as rows on one sheet of glass: copy a folder from Files, open the Muskey folder in Files,
/// paste a link in the search bar, or pair a Mac (while no Mac is paired). The state of a folder copy shows under the
/// sheet.
private struct SongsEmptyChoices: View {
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
        VStack(spacing: 0) {
            SongsChoiceRow(title: "Choose Folder", subtitle: "Import a folder of songs into Muskey\u{2019}s library",
                           systemImage: "folder", primary: true) {
                Haptics.tap()
                choosing = true
            }
            .disabled(copy.copying)
            .accessibilityIdentifier("empty-choose-folder")
            divider
            SongsChoiceRow(title: "Open Files", subtitle: "Drop songs into Muskey\u{2019}s folder through the Files app",
                           systemImage: "folder.badge.gearshape") {
                FolderCopy.openFiles(openURL)
            }
            .accessibilityIdentifier("empty-open-files")
            divider
            SongsChoiceRow(title: "Add a Link", subtitle: "Play or download songs to your library from a YouTube or Spotify link",
                           systemImage: "link") {
                state.openSearch()
            }
            .accessibilityIdentifier("empty-add-link")
            if !paired {
                divider
                SongsChoiceRow(title: "Pair a Mac", subtitle: "Sync and stream songs from the Muskey library of a Mac device",
                               systemImage: "qrcode.viewfinder") {
                    Haptics.tap()
                    state.showPairing = true
                }
                .accessibilityIdentifier("empty-pair")
            }
        }
        .padding(.vertical, 4)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(alignment: .bottom) {
            if copy.status != nil {
                FolderCopyStatus(copy: copy)
                    .alignmentGuide(.bottom) { $0[.top] - 24 }
            }
        }
        .animation(.snappy(duration: 0.25), value: copy.status)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case let .success(folder) = result else { return }
            copy.copy(folder, model: model)
        }
    }

    /// A hairline between rows, starting where the text starts.
    private var divider: some View {
        Theme.separator.frame(height: 0.5).padding(.leading, 64)
    }
}

/// A row of the list: a round symbol, the name with what it does under it, and a chevron. Choose Folder has the honey
/// symbol.
private struct SongsChoiceRow: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let systemImage: String
    var primary = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(primary ? SongsPalette.honeyInk : Theme.ink)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(primary ? AnyShapeStyle(SongsPalette.honey) : AnyShapeStyle(Theme.fill)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .themeFont(16, .bold)
                        .foregroundStyle(Theme.ink)
                    Text(subtitle)
                        .themeFont(13)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.6))
            }
            .opacity(isEnabled ? 1 : 0.45)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(SongsChoicePress())
    }
}

/// A faint wash over the row while it is held.
private struct SongsChoicePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Theme.ink.opacity(configuration.isPressed ? 0.08 : 0))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
