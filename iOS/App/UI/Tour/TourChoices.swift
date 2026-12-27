import Network
import SwiftUI
import UniformTypeIdentifiers

/// Where the songs come from: a paired Mac, or this device alone.
enum TourChoice: String {
    case mac, phone
}

/// Your Music Library: Pair with a Mac or iPhone only, as two cards to pick from. The Mac's card pairs with the button under
/// it; the iPhone's card has Choose Folder and Open Files once picked.
struct TourSongsPage: View {
    let state: SongsState
    @Binding var choice: TourChoice?
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var copy = FolderCopy()
    @State private var choosing = false

    /// The current Mac, read with `version` since the Mac isn't observable.
    private var paired: String? {
        _ = state.version
        return model.mac?.current?.name
    }

    private static let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"

    var body: some View {
        // A list scrolls only when it has to, so a slide sideways over it turns the cards.
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
        .animation(.snappy(duration: 0.25), value: choice)
        .animation(.snappy(duration: 0.25), value: copy.status)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            guard case let .success(folder) = result else { return }
            copy.copy(folder, model: model)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            TourCardTitle(text: TourCardText.of(.songs))
                .padding(.bottom, 4)
            option(.mac, symbol: "laptopcomputer", name: "Pair with a Mac",
                   lines: ["Sync music library with a Mac", "Run compute heavy operations on the Mac"],
                   pills: ["Instrument separation", "Lyrics timing", "Transcribing"]) {
                if let paired {
                    Pill(text: "Paired with \(paired)", tint: Theme.sageTint, textColor: Theme.sageText)
                        .lineLimit(1)
                        .accessibilityIdentifier("tour-paired")
                }
            }
            option(.phone, symbol: Self.device == "iPad" ? "ipad" : "iphone", name: "\(Self.device) only",
                   lines: ["Play local music saved in Files", "Play songs from pasted links",
                           "Run audio operations on device"],
                   pills: ["Instrument separation", "Lyrics timing", "Transcribing"]) {
                if choice == .phone {
                    HStack(spacing: 10) {
                        SongsCapsuleButton(title: "Choose Folder", systemImage: "folder", tint: SongsPalette.honey,
                                           textColor: SongsPalette.honeyInk, height: 40) {
                            Haptics.tap()
                            choosing = true
                        }
                        .disabled(copy.copying)
                        .accessibilityIdentifier("tour-choose-folder")
                        SongsCapsuleButton(title: "Open Files", tint: Theme.fill, textColor: Theme.ink, height: 40) {
                            FolderCopy.openFiles(openURL)
                        }
                        .accessibilityIdentifier("tour-open-files")
                    }
                    if copy.status != nil { FolderCopyStatus(copy: copy) }
                }
            }
            Text("You can change it later in Settings")
                .font(Theme.font(14, .medium))
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
    }

    private func option(_ id: TourChoice, symbol: String, name: String, lines: [String], pills: [String] = [],
                        @ViewBuilder extra: () -> some View) -> some View {
        let selected = choice == id
        return VStack(alignment: .leading, spacing: 12) {
            Button {
                Haptics.tick()
                choice = id
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: symbol)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 40, height: 40)
                            .background(Theme.fill, in: .circle)
                        Text(name)
                            .font(Theme.font(20, .bold))
                            .foregroundStyle(Theme.ink)
                        Spacer(minLength: 0)
                        ZStack {
                            Circle().strokeBorder(selected ? SongsPalette.honey : Theme.ink.opacity(0.3), lineWidth: 2)
                            if selected { Circle().fill(SongsPalette.honey).padding(5) }
                        }
                        .frame(width: 24, height: 24)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(lines, id: \.self) { line in
                            HStack(spacing: 9) {
                                Circle().fill(SongsPalette.honey.opacity(0.8)).frame(width: 6, height: 6)
                                Text(line)
                                    .font(Theme.font(15, .semibold))
                                    .foregroundStyle(Theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if !pills.isEmpty {
                            TourPillRow(texts: pills)
                                .padding(.leading, 15)
                                .padding(.top, 2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("tour-choice.\(id.rawValue)")
            extra()
        }
        .padding(18)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(SongsPalette.honey, lineWidth: selected ? 2 : 0)
        }
        .shadow(color: SongsPalette.honey.opacity(selected ? 0.3 : 0), radius: 25)
    }
}

/// The models, as tiles in two columns: what each one is for, its size, and a switch for the ones to download now.
/// Instrument separation is on from the start.
struct TourModelsPage: View {
    let state: SongsState
    @Binding var picked: Set<ModelKind>
    let paired: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private var content: some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                TourCardTitle(text: TourCardText.of(.models))
                Text(paired ? "Run operations on-device when the Mac is not available" : "On-device instrument separation and transcribing")
                    .font(Theme.font(16, .medium))
                    .foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
            }
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    tile(.instruments)
                    tile(.winds)
                }
                GridRow {
                    tile(.lyricsTiming)
                    tile(.notes)
                }
            }
            // Each row as tall as its taller tile, rather than the tiles filling the screen.
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
    }

    private func use(_ kind: ModelKind) -> String {
        switch kind {
        case .instruments: "For Vocals and the instrument buttons"
        case .winds: "For the Winds button: woodwind and brass"
        case .lyricsTiming: "For syncing lyrics to the song"
        case .notes: "For transcribing sheet and tabs"
        case .sound: "For presets and smart shuffle"
        }
    }

    private func tile(_ kind: ModelKind) -> some View {
        let _ = state.version
        let downloaded = model.models?.url(of: kind) != nil
        let on = !downloaded && picked.contains(kind)
        return Button {
            guard !downloaded else { return }
            Haptics.tick()
            if on { picked.remove(kind) } else { picked.insert(kind) }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    TourModelIcon(kind: kind)
                    Text(kind.name)
                        .font(Theme.font(15, .bold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                // Downloaded and the size share a line, smaller where the tile is narrow.
                ViewThatFits(in: .horizontal) {
                    status(kind, downloaded: downloaded, on: on, font: 13, padding: 9)
                    status(kind, downloaded: downloaded, on: on, font: 12, padding: 7)
                    status(kind, downloaded: downloaded, on: on, font: 11, padding: 6)
                }
                Text(use(kind))
                    .font(Theme.font(13, .medium))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(SongsPalette.honey, lineWidth: on ? 2 : 0)
        }
        .shadow(color: SongsPalette.honey.opacity(on ? 0.25 : 0), radius: 20)
        .animation(.snappy(duration: 0.2), value: on)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(kind.name), \(kind.megabytes) MB")
        .accessibilityValue(downloaded ? "Downloaded" : on ? "On" : "Off")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("tour-model.\(kind.rawValue)")
    }

    /// The line under the name: Downloaded and the size, or the size and the switch.
    private func status(_ kind: ModelKind, downloaded: Bool, on: Bool, font: CGFloat, padding: CGFloat) -> some View {
        HStack(spacing: 6) {
            if downloaded {
                TourTilePill(text: "Downloaded", font: font, padding: padding, tint: Theme.sageTint, textColor: Theme.sageText)
            }
            TourTilePill(text: "\(kind.megabytes) MB", font: font, padding: padding)
            Spacer(minLength: 0)
            if !downloaded { TourSwitch(on: on) }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A pill of a model tile, in the size that lets its line fit the tile.
private struct TourTilePill: View {
    let text: String
    let font: CGFloat
    let padding: CGFloat
    var tint: Color = Theme.fill
    var textColor: Color = Theme.ink

    var body: some View {
        Text(text)
            .monospacedDigit()
            .font(Theme.font(font, .semibold))
            .foregroundStyle(textColor)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, padding)
            .padding(.vertical, 5)
            .background(tint, in: .capsule)
    }
}

/// Pills that stay on one row, in the largest size that fits it.
struct TourPillRow: View {
    let texts: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach([13.0, 12, 11, 10], id: \.self) { size in
                HStack(spacing: 5) {
                    ForEach(texts, id: \.self) { text in
                        TourTilePill(text: text, font: size, padding: size < 12 ? 6 : 8, textColor: Theme.muted)
                    }
                }
                .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A switch drawn small, for a tile that is itself the button.
private struct TourSwitch: View {
    let on: Bool

    var body: some View {
        Capsule()
            .fill(on ? AnyShapeStyle(SongsPalette.honey) : AnyShapeStyle(Theme.ink.opacity(0.2)))
            .frame(width: 42, height: 26)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).padding(3).shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            }
    }
}

/// The symbol of a model on a muted square: its corners follow the tile's, set in by the tile's padding, and a fine
/// light edge lifts it off the glass.
private struct TourModelIcon: View {
    let kind: ModelKind

    private var symbol: String {
        switch kind {
        case .instruments: "square.3.layers.3d"
        case .winds: Stem.winds.symbol
        case .lyricsTiming: "text.line.first.and.arrowtriangle.forward"
        case .notes: "music.note.list"
        case .sound: "waveform.badge.magnifyingglass"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Theme.muted)
            .frame(width: 38, height: 38)
            .background(Theme.fill, in: shape)
            .overlay(shape.strokeBorder(Theme.rim, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// Whether the device downloads over cellular now. Asked once, with a bound of a second; a test asks for the answer
/// with `--cellular`.
enum CellularCheck {
    @MainActor static func onCellular() async -> Bool {
        if SongsTestProbe.enabled { return ProcessInfo.processInfo.arguments.contains("--cellular") }
        let monitor = NWPathMonitor()
        let path: NWPath? = await withCheckedContinuation { continuation in
            let once = Once()
            monitor.pathUpdateHandler = { path in
                if once.take() { continuation.resume(returning: path) }
            }
            monitor.start(queue: DispatchQueue(label: "Muskey cellular check"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                if once.take() { continuation.resume(returning: nil) }
            }
        }
        monitor.cancel()
        guard let path, path.status == .satisfied else { return false }
        return path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
    }

    /// True the first time only, from any thread.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = false

        func take() -> Bool {
            lock.withLock {
                defer { taken = true }
                return !taken
            }
        }
    }
}
