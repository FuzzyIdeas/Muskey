import SwiftUI

/// The pages of the tour, in order.
enum TourPage: String, CaseIterable {
    case welcome, key, tempo, instruments, lyrics, gestures, albums, recordings, songs, models
}

/// The tour on the first launch, and from Settings > Help > Tour: one feature a card over the blurred cover of the demo
/// song, with the player's own pieces working on it, then the choice between a paired Mac and this device alone, then
/// the models. Swipe sideways or Next for the next card; Skip ends it on any card, and it doesn't show again by itself.
struct TourScreen: View {
    #if DEBUG
        private static let pageFlagAllowed = true
    #else
        private static var pageFlagAllowed: Bool { SongsTestProbe.enabled }
    #endif

    let state: SongsState
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var demo: TourDemo?
    @State private var page: TourPage = .welcome
    /// How far a finger slid the cards sideways.
    @State private var slide: CGFloat = 0
    /// The frame of the card's working piece, where a slide belongs to the piece rather than to the cards.
    @State private var pieceFrame: CGRect = .zero
    @State private var choice: TourChoice?
    @State private var picked: Set<ModelKind> = [.instruments]
    @State private var pairing = false
    @State private var cellular: CellularQuestion?
    @State private var pageWidth: CGFloat = 0
    /// The height of each card's title, line and hint, which the working piece leaves free under it.
    @State private var titleHeights: [TourPage: CGFloat] = [:]

    private static let pages = TourPage.allCases

    private var index: Int { Self.pages.firstIndex(of: page) ?? 0 }

    /// The current Mac, read with `version` since the Mac isn't observable.
    private var pairedMac: String? {
        _ = state.version
        return model.mac?.current?.name
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack {
                ForEach(Self.pages.indices.filter { abs($0 - index) <= 1 }, id: \.self) { i in
                    pageView(Self.pages[i], size: geo.size)
                        .frame(width: width, height: geo.size.height)
                        .offset(x: CGFloat(i - index) * width + slide)
                        .accessibilityHidden(i != index)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("tour-page-\(Self.pages[i].rawValue)")
                        .environment(\.tourPageShown, i == index)
                        // A card that isn't shown stops its records, glows and level meters, as the player does under
                        // another page. While a finger drags the cards, the ones beside it show and keep moving.
                        .environment(\.pageCovered, i != index && slide == 0)
                        .allowsHitTesting(i == index)
                }
            }
            .frame(width: width, height: geo.size.height)
            .clipped()
            .contentShape(.rect)
            .onChange(of: width, initial: true) { pageWidth = width }
            // A slide sideways anywhere but on the card's working piece turns the cards, as a swipe from the edge does
            // on the player. The piece keeps its touches, since the pan never sees them.
            .gesture(TourPan(blocked: page == .welcome ? .zero : pieceFrame, changed: slid, ended: { released($0, speed: $1) }))
            .overlay(alignment: .top) { topBar }
            .overlay(alignment: .topLeading) { probe }
            .overlay(alignment: .bottom) { bottomBar }
        }
        .background { TourBackdrop(image: demo?.cover ?? SongsEmpty.cover) }
        .tint(Theme.honeyText)
        .onAppear {
            if UIDevice.current.userInterfaceIdiom == .phone { OrientationLock.hold("tour") }
            // The song that plays in the app pauses, so the demo is heard alone.
            if model.player.isPlaying { model.player.pause() }
            if demo == nil { demo = TourDemo() }
            if pairedMac != nil { choice = .mac }
            // A test or a screenshot opens a card with `--setup-page=key|tempo|…|models` (mock launches, and any
            // launch of a Debug build, which plays the real demo song).
            if Self.pageFlagAllowed,
               let name = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--setup-page=") })?.dropFirst(13),
               let start = TourPage(rawValue: String(name)) {
                page = start
            }
            pageChanged()
        }
        .onDisappear {
            OrientationLock.release("tour")
            demo?.stop()
        }
        .onChange(of: page) { pageChanged() }
        .onChange(of: demo?.player.isPlaying) { demo?.spin() }
        .onChange(of: demo?.player.speed) { demo?.spin() }
        .onChange(of: demo?.model.discFace) { _, face in
            // Only the Gestures card's record turns over to the album's list.
            if face == .tracks, page != .gestures { demo?.model.discFace = .record }
        }
        .onChange(of: scenePhase) { _, phase in
            guard let demo else { return }
            if phase != .active { demo.pause() } else if demo.plays(on: page) { Task { await demo.start(for: page) } }
        }
        .sheet(isPresented: $pairing) {
            PairingSheet(state: state).environment(model).environment(\.covers, model).testAnimationsOff()
        }
        // Inside the cover, so the answer never closes it.
        .alert(cellular?.title ?? "", isPresented: Binding(get: { cellular != nil }, set: { if !$0 { cellular = nil } }),
               presenting: cellular) { question in
            Button("Download") {
                cellular = nil
                download(question.kinds)
            }
            Button("Cancel", role: .cancel) { cellular = nil }
        } message: { question in
            Text(question.message)
        }
    }

    // MARK: Pages

    @ViewBuilder private func pageView(_ page: TourPage, size: CGSize) -> some View {
        let bottom = page == .models ? Self.bottomRoomWithLater : Self.bottomRoom
        Group {
            switch page {
            case .songs:
                TourSongsPage(state: state, choice: $choice)
            case .models:
                TourModelsPage(state: state, picked: $picked, paired: pairedMac != nil)
            default:
                featureCard(page, size: CGSize(width: size.width, height: size.height - Self.topRoom - bottom))
            }
        }
        .padding(.top, Self.topRoom)
        .padding(.bottom, bottom)
    }

    /// A feature: its working piece, then its title, line and hint under it.
    private func featureCard(_ page: TourPage, size: CGSize) -> some View {
        let text = TourCardText.of(page)
        // The line and the hint wrap on a narrow screen, and the piece gets the height that they leave.
        let title = titleHeights[page] ?? (text.hint == nil ? 92 : 150)
        let room = CGSize(width: size.width, height: max(160, size.height - title - 24))
        return VStack(spacing: 0) {
            piece(page, room: room)
                .frame(width: room.width, height: room.height)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if page == self.page { pieceFrame = frame }
                }
            Spacer(minLength: 0)
            TourCardTitle(text: text, large: page == .welcome)
                .padding(.horizontal, 28)
                .frame(maxWidth: 520)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeights[page] = $0 }
            Spacer(minLength: 12)
        }
    }

    @ViewBuilder private func piece(_ page: TourPage, room: CGSize) -> some View {
        if let demo {
            Group {
                switch page {
                case .welcome: TourWelcomePiece(demo: demo, room: room) { go(by: 1) }
                case .key: TourKeyPiece(demo: demo, room: room)
                case .tempo: TourTempoPiece(demo: demo, room: room)
                case .instruments: TourInstrumentsPiece(demo: demo, room: room)
                case .lyrics: TourLyricsPiece(demo: demo, room: room)
                case .gestures: TourGesturesPiece(demo: demo, room: room)
                case .albums: TourAlbumsPiece(shelf: demo.shelf, room: room)
                case .recordings: TourRecordingPiece(room: room) { demo.recordPressed() }
                case .songs, .models: EmptyView()
                }
            }
            .environment(demo.model).environment(\.covers, demo.model)
        }
    }

    private func pageChanged() {
        // Only a card with a working piece sets it again.
        pieceFrame = .zero
        guard let demo else { return }
        // Every card change turns the disc back to the record, also when the Lyrics card is left: the card then opens
        // on the record without a change that its rows would count as hiding the lyrics.
        if demo.model.discFace != .record { demo.model.discFace = .record }
        // Full screen lyrics left open close with the card, as they do on the player when the record comes back.
        if page != .lyrics, demo.ui.lyricsFull { demo.ui.lyricsFull = false }
        if demo.plays(on: page) {
            Task { await demo.start(for: page) }
        } else {
            demo.pause()
            Task { await demo.prepare() }
        }
    }

    // MARK: Paging

    private func slid(_ dx: CGFloat) {
        // Past the first and the last card the cards only give a little.
        let atEnd = (index == 0 && dx > 0) || (index == Self.pages.count - 1 && dx < 0)
        slide = atEnd ? dx * 0.3 : dx
    }

    private func released(_ dx: CGFloat, speed: CGFloat) {
        let width = max(1, pageWidth)
        if dx < -width * 0.25 || (dx < -20 && speed < -500) {
            go(by: 1, from: slide)
        } else if dx > width * 0.25 || (dx > 20 && speed > 500) {
            go(by: -1, from: slide)
        } else {
            settle()
        }
    }

    private func settle() {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0)) { slide = 0 }
    }

    private func go(by step: Int, from dx: CGFloat = 0) {
        let target = index + step
        guard Self.pages.indices.contains(target) else { return settle() }
        // A choice that isn't made yet keeps the cards after it.
        if step > 0, page == .songs, choice == nil { return settle() }
        Haptics.tick()
        var instant = Transaction()
        instant.disablesAnimations = true
        // The slide carries on from where the finger left the cards.
        withTransaction(instant) {
            page = Self.pages[target]
            slide = dx + CGFloat(step) * pageWidth
        }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.42, bounce: 0)) { slide = 0 }
    }

    // MARK: Bars

    private static let topRoom: CGFloat = 52
    private static let bottomRoom: CGFloat = 104
    private static let bottomRoomWithLater: CGFloat = 164

    /// What the tour's song does, for the UI tests, which can't hear it.
    @ViewBuilder private var probe: some View {
        if SongsTestProbe.enabled, let demo {
            let text = "playing=\(demo.player.isPlaying)|song=\(demo.player.song?.title ?? "")"
            Text(verbatim: text)
                .font(.system(size: 1))
                .frame(width: 2, height: 2)
                .clipped()
                .opacity(0.02)
                .allowsHitTesting(false)
                .accessibilityLabel(Text(verbatim: text))
                .accessibilityIdentifier("tour-probe")
        }
    }

    private var topBar: some View {
        HStack {
            if index > 0 {
                Button {
                    go(by: -1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
                .accessibilityIdentifier("tour-back")
            }
            Spacer()
            if page != .models {
                Button("Skip") { finish() }
                    .font(Theme.font(16, .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("tour-skip")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: Self.topRoom)
    }

    private var bottomBar: some View {
        VStack(spacing: 16) {
            TourDots(count: Self.pages.count, index: index)
            VStack(spacing: 10) {
                primaryButton
                if page == .models {
                    TourButton(title: "Later", style: .secondary) { finish() }
                        .accessibilityIdentifier("tour-later")
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
        .frame(maxWidth: 520)
    }

    @ViewBuilder private var primaryButton: some View {
        switch page {
        case .songs:
            let pair = choice == .mac && pairedMac == nil
            TourButton(title: pair ? "Pair with a Mac" : "Continue", enabled: choice != nil) {
                if pair { pairing = true } else { go(by: 1) }
            }
            .accessibilityIdentifier(pair ? "tour-pair" : "tour-next")
        case .models:
            let wanted = wantedModels
            TourButton(title: wanted.isEmpty ? "Continue" : "Download") {
                if wanted.isEmpty { finish() } else { Task { await askThenDownload(wanted) } }
            }
            .accessibilityIdentifier("tour-next")
        default:
            TourButton(title: "Next") { go(by: 1) }
                .accessibilityIdentifier("tour-next")
        }
    }

    // MARK: End

    private func finish() {
        model.settings.setupShown = true
        demo?.stop()
        dismiss()
    }

    /// The picked models that aren't on this device yet.
    private var wantedModels: [ModelKind] {
        _ = state.version
        return ModelKind.allCases.filter { picked.contains($0) && model.models?.url(of: $0) == nil }
    }

    /// Over cellular, the download waits for a yes to a question that gives its size.
    private func askThenDownload(_ kinds: [ModelKind]) async {
        if await CellularCheck.onCellular() {
            cellular = CellularQuestion(kinds: kinds)
        } else {
            download(kinds)
        }
    }

    /// Starts the downloads, which go on after the tour; Settings > Models shows their progress.
    private func download(_ kinds: [ModelKind]) {
        if let store = model.models {
            for kind in kinds where store.downloading[kind] == nil {
                state.failedModels.remove(kind)
                Task {
                    do {
                        try await store.download(kind)
                    } catch {
                        state.failedModels.insert(kind)
                    }
                    state.version += 1
                }
            }
        }
        finish()
    }
}

/// The question before models download over cellular: their names and their size.
struct CellularQuestion: Identifiable {
    let kinds: [ModelKind]

    var id: String { kinds.map(\.rawValue).joined(separator: ",") }

    var megabytes: Int { kinds.reduce(0) { $0 + $1.megabytes } }

    var title: String {
        if kinds.count == 1, let kind = kinds.first { return "Download the \(kind.longName) (\(kind.megabytes) MB) over cellular?" }
        return "Download \(kinds.count) models (\(megabytes) MB) over cellular?"
    }

    var message: String {
        let names = kinds.map(\.name)
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}

// MARK: Chrome

/// The title of a card, its line and its hint, centred.
struct TourCardText {
    let title: String
    let line: String
    var hint: TourHintText?
    /// The line and the hint stay on one line each, smaller where the screen is narrow, instead of wrapping.
    var oneLine = false

    static func of(_ page: TourPage) -> TourCardText {
        switch page {
        case .welcome:
            TourCardText(title: "Muskey", line: "Play any song in your key",
                         hint: TourHintText(text: "Sound will play on the next screen", symbol: "speaker.wave.2.fill",
                                            tint: Theme.redText))
        case .key:
            TourCardText(title: "Key", line: "Tap a key on the ring to pitch the song",
                         hint: TourHintText(text: "Flick the ring up for relative keys", symbol: "arrow.up.circle"))
        case .tempo:
            TourCardText(title: "Tempo", line: "Slow down songs without altering pitch",
                         hint: TourHintText(text: "Slide up and down on the BPM field to smoothly adjust tempo", symbol: "arrow.up.and.down"))
        case .instruments:
            TourCardText(title: "Instruments", line: "Tap an instrument to mute it, long press to solo",
                         hint: TourHintText(text: "Slide up and down to adjust instrument volume", symbol: "arrow.up.and.down"),
                         oneLine: true)
        case .lyrics:
            TourCardText(title: "Lyrics", line: "",
                         hint: TourHintText(text: "Double tap the capo, key or timing to reset it", symbol: "arrow.counterclockwise"),
                         oneLine: true)
        case .gestures: TourCardText(title: "Gestures", line: "")
        case .albums:
            TourCardText(title: "Albums", line: "Thumb through your albums and tap one to play it",
                         hint: TourHintText(text: "Flip the album sideways to see its tracks", symbol: "rotate.3d"),
                         oneLine: true)
        case .recordings:
            TourCardText(title: "Recordings", line: "Tap the red dot to record your own music",
                         hint: TourHintText(text: "Detect key and sample instruments on the go", symbol: "waveform"),
                         oneLine: true)
        case .songs: TourCardText(title: "Your Music Library", line: "")
        case .models: TourCardText(title: "Models", line: "")
        }
    }
}

/// A hint under a card's line: a symbol for what it says and its words, on a faint tint of their colour.
struct TourHintText {
    let text: String
    let symbol: String
    var tint: Color = Theme.honeyText
}

struct TourHint: View {
    let hint: TourHintText
    var oneLine = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: hint.symbol)
                .font(.system(size: 13, weight: .semibold))
            Text(hint.text)
                .font(Theme.font(14, .semibold))
                .multilineTextAlignment(.leading)
                .lineLimit(oneLine ? 1 : nil)
                .minimumScaleFactor(oneLine ? 0.6 : 1)
                .fixedSize(horizontal: false, vertical: !oneLine)
        }
        .foregroundStyle(hint.tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(hint.tint.opacity(0.12), in: .rect(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

extension EnvironmentValues {
    /// False on the cards beside the one shown, which stay drawn for the slide. The UI tests still list the elements of
    /// a card that `accessibilityHidden` hides, so only the shown card's title takes the `tour-title` identifier.
    @Entry var tourPageShown = true
}

struct TourCardTitle: View {
    let text: TourCardText
    var large = false
    @Environment(\.tourPageShown) private var shown

    var body: some View {
        VStack(spacing: 8) {
            Text(text.title)
                .font(Theme.font(large ? 44 : 26, .bold))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(shown ? "tour-title" : "tour-title-beside")
            if !text.line.isEmpty {
                Text(text.line)
                    .font(Theme.font(17, .medium))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(text.oneLine ? 1 : nil)
                    .minimumScaleFactor(text.oneLine ? 0.6 : 1)
            }
            if let hint = text.hint {
                TourHint(hint: hint, oneLine: text.oneLine)
                    .padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(!shown)
    }
}

/// The page dots: the current one a honey capsule.
struct TourDots: View {
    let count: Int
    let index: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0 ..< count, id: \.self) { i in
                Capsule()
                    .fill(i == index ? AnyShapeStyle(SongsPalette.honey) : AnyShapeStyle(Theme.ink.opacity(0.25)))
                    .frame(width: i == index ? 20 : 7, height: 7)
            }
        }
        .animation(.snappy(duration: 0.25), value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(index + 1) of \(count)")
        .accessibilityIdentifier("tour-dots")
    }
}

/// A wide capsule button: honey, or glass for the second choice.
struct TourButton: View {
    enum Style { case primary, secondary }
    let title: String
    var style: Style = .primary
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .font(Theme.font(17, .bold))
                .foregroundStyle(style == .primary ? SongsPalette.honeyInk : Theme.ink)
                .frame(maxWidth: .infinity)
                .frame(height: style == .primary ? 54 : 50)
                .background {
                    if style == .primary {
                        Capsule().fill(SongsPalette.honey)
                            .shadow(color: SongsPalette.honey.opacity(0.35), radius: 15, y: 8)
                    } else {
                        Capsule().fill(Theme.fill)
                            .overlay(Capsule().strokeBorder(Theme.rim, lineWidth: 1))
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(SongsPressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}

/// The demo song's cover, blurred over the whole screen, darker or lighter at the edges.
struct TourBackdrop: View {
    let image: UIImage?
    @Environment(\.colorScheme) private var scheme
    @State private var small: UIImage?

    var body: some View {
        let dark = scheme == .dark
        GeometryReader { geo in
            let side = max(geo.size.width, geo.size.height) * 1.5
            ZStack {
                Theme.background
                if let small {
                    // A cover drawn small and scaled up is already soft, so the blur that is left is light.
                    Image(uiImage: small)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: side, height: side)
                        .blur(radius: 30)
                        .saturation(dark ? 1.8 : 1.4)
                        .brightness(dark ? -0.22 : 0.1)
                        .opacity(dark ? 0.95 : 0.5)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                RadialGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: Theme.background.opacity(dark ? 0.55 : 0.5), location: 0.7),
                    .init(color: Theme.background.opacity(0.85), location: 1),
                ], center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: max(geo.size.width, geo.size.height) * 0.75)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: image.map(ObjectIdentifier.init)) {
            guard let image else { return small = nil }
            small = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { _ in
                image.draw(in: CGRect(x: 0, y: 0, width: 40, height: 40))
            }
        }
    }
}

extension View {
    /// The glass card of a working piece, with the honey glow of the tour around it.
    func tourGlass(corner: CGFloat = 28) -> some View {
        glassEffect(.regular, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .shadow(color: SongsPalette.honey.opacity(0.22), radius: 30)
    }
}

/// The pan that turns the cards: UIKit's, since it can leave the touches on the card's working piece alone, and lets a
/// list scroll under it. It starts only for a finger that moves sideways.
private struct TourPan: UIGestureRecognizerRepresentable {
    /// Where the pan never starts, in the window's points.
    var blocked: CGRect
    let changed: (CGFloat) -> Void
    let ended: (_ distance: CGFloat, _ speed: CGFloat) -> Void

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_: UIPanGestureRecognizer, context: Context) {
        context.coordinator.blocked = blocked
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context _: Context) {
        let distance = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .changed: changed(distance)
        case .ended: ended(distance, recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var blocked: CGRect = .zero

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let window = recognizer.view?.window else { return true }
            return !blocked.insetBy(dx: -4, dy: -4).contains(touch.location(in: window))
        }
    }
}
