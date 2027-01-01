import AVKit
import SwiftUI
import UIKit

/// The top row, always reserved: Songs on the left, which turns the page over (or closes the notes), and AirPlay beside
/// it, or Output while a Mac's song plays, the title when the Song title setting puts it here, the timing of the lyrics
/// or the activity pill, and Open in and Share on the right. Over tall lyrics the title is always in the middle, and
/// Chords takes the place of Share, which moves into the dock (`LyricsDockRow`).
struct TopRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    let ui: PlayerUI
    /// Whether the notes show, passed in by the player face. Read here from `ui`, the row sometimes redrew while the
    /// notes were being set, read them as closed and stayed on Songs with the notes open, so they couldn't be closed.
    let notesOpen: Bool

    @Environment(\.tallLyrics) private var tallLyrics

    @State private var width: CGFloat = 0
    /// The pill gets the room of AirPlay (or Output) and Open in on an iPhone, where the middle of the row is too narrow for
    /// its words. One button goes on each side, so the pill stays in the middle of the screen.
    private var wide: Bool { model.player.activity != nil && width < 560 }

    private var full: Bool { ui.lyricsFull && model.discFace == .lyrics }
    private var singing: Bool { tallLyrics && model.discFace == .lyrics && !notesOpen }

    var body: some View {
        HStack(spacing: 10) {
            if notesOpen {
                GlassRoundButton(systemImage: "xmark", label: "Close notes") {
                    withAnimation(.snappy(duration: 0.3)) { ui.notes = nil }
                }
                .accessibilityIdentifier("closeNotes")
            } else if full {
                GlassRoundButton(systemImage: "xmark", label: "Close full screen") { ui.setLyricsFull(false) }
                    .accessibilityIdentifier("closeLyrics")
            } else {
                // The page turns down: its top edge comes over the bottom.
                GlassRoundButton(systemImage: "music.note.list", label: "Songs") { turnPage(.down) }
                    .accessibilityIdentifier("songsButton")
            }
            // AirPlay, or for a Mac's song or one that an Apple TV can play the output, whose menu also opens AirPlay.
            // The place stays taken, so the title doesn't move when a Mac's song starts.
            ZStack {
                if showsOutput { OutputButton() } else { AirPlayButton() }
            }
            .frame(width: 44, height: 44)
            // Out of sight rather than gone, so a menu or the pairing sheet that it opened stays when the pill comes.
            .opacity(wide ? 0 : 1)
            .allowsHitTesting(!wide)
            .accessibilityHidden(wide)
            .frame(width: wide ? 0 : 44)
            // What the app is doing before the song plays takes the middle of the row, over the title when the
            // title sits there, so it never covers the ring.
            ZStack {
                let busy = model.player.activity != nil
                // The full screen lyrics hide the record and what is under it, so the title moves up here.
                let shown = model.settings.songTitle == .top || full || singing
                TopRowMiddle(ui: ui, titled: shown, busy: busy, timing: !tallLyrics || full)
                ActivityPill()
            }
            .frame(maxWidth: .infinity)
            // The hidden button still has the row's gap beside it, which would push the pill off the middle.
            .padding(.leading, wide ? -10 : 0)
            // Its place stays taken without a song, as Share's does, so the title doesn't move when one loads.
            if !wide {
                OpenInButton(subjects: model.player.song.map { OpenIn.song($0) } ?? [], style: .glass, song: model.player.song,
                             places: { model.player.song.map(model.openInPlaces) ?? [] })
                    .frame(width: 44, height: 44)
            }
            ZStack {
                if singing {
                    LyricsChordsButton().transition(.opacity)
                } else {
                    ShareButton(ui: ui).transition(.opacity)
                }
            }
            .opacity(model.player.song == nil ? 0 : 1)
            .allowsHitTesting(model.player.song != nil)
            .animation(.smooth(duration: 0.25), value: singing)
        }
        .animation(.snappy(duration: 0.25), value: wide)
        .frame(minHeight: 48)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .padding(.top, 6)
        // The Mac's Apple TVs, for the Output menu, asked again at most once a minute as songs change.
        .task(id: model.player.song?.id) { model.tvOutput.refreshIfStale(model.macLink) }
    }

    private var showsOutput: Bool {
        guard let song = model.player.song else { return false }
        return song.macID != nil || model.player.streamOutput == .tv || model.canPlayOnTV(song)
    }
}

/// Where a Mac's song is heard: on the Mac, streamed to this iPhone, or on an Apple TV that the Mac is paired with. It
/// lives only as long as the app runs, since Muskey plays on the iPhone first: each launch starts on the iPhone.
struct OutputButton: View {
    @Environment(AppModel.self) private var model
    /// The Mac link isn't observable, so the button keeps its own copy of the output, read again at each song.
    @State private var output = MacOutput.iPhone

    private static let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    private static let deviceSymbol = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"

    /// Counts the AirPlay item's taps, each of which opens the system's list of speakers and TVs.
    @State private var airPlay = 0
    @State private var route = AudioRoute()
    /// A TV that the Mac sees but hasn't paired, picked in the menu: its pairing sheet shows, and the song plays there
    /// once it is paired.
    @State private var pairingTV: TVOutput.TV?

    /// A row of the menu: each Apple TV is a choice of its own.
    private enum Choice: Hashable {
        case mac, device
        case tv(String)
    }

    var body: some View {
        let song = model.player.song
        let macName = song?.macID.flatMap { model.mac?.mac(id: $0)?.name } ?? model.mac?.current?.name ?? "Mac"
        let tv = model.tvOutput.current
        // The TVs that the Mac sees but hasn't paired are listed too, and lead to pairing.
        let tvs = output == .tv || song.map(model.canPlayOnTV) == true ? model.tvOutput.all : []
        Menu {
            Picker("Output", selection: Binding(get: { choice }, set: pick)) {
                if song?.macID != nil || output == .mac {
                    Label(macName, systemImage: "laptopcomputer").tag(Choice.mac)
                }
                Label(Self.device, systemImage: Self.deviceSymbol).tag(Choice.device)
                ForEach(tvs) { tv in
                    if tv.paired {
                        Label(tv.name, systemImage: "appletv").tag(Choice.tv(tv.id))
                    } else {
                        Label {
                            Text(tv.name)
                            Text("Not paired")
                        } icon: {
                            Image(systemName: "appletv")
                        }
                        .tag(Choice.tv(tv.id))
                    }
                }
            }
            .pickerStyle(.inline)
            // AirPlay sends what this device plays, so it moves the song to this device first.
            Button("AirPlay", systemImage: "airplay.audio") {
                output = .iPhone
                model.mac?.output = .iPhone
                airPlay += 1
            }
        } label: {
            Image(systemName: output == .mac ? "laptopcomputer" : output == .tv ? "appletv" : route.airPlay ? "airplay.audio" : Self.deviceSymbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .faceGlass(.regular.interactive(), in: .circle)
        .accessibilityLabel("Output")
        .accessibilityValue(output == .mac ? macName : output == .tv ? tv?.name ?? "TV" : Self.device)
        .accessibilityIdentifier("output-button")
        .background { RoutePicker(trigger: airPlay, hidden: true).frame(width: 1, height: 1).opacity(0.01) }
        .onAppear {
            output = model.mac?.output ?? .iPhone
            model.tvOutput.refreshIfStale(model.macLink)
        }
        .onChange(of: model.player.song?.id) { output = model.mac?.output ?? .iPhone }
        .sheet(item: $pairingTV) { tv in
            TVPairSheet(tv: tv) {
                guard let paired = model.tvOutput.tvs.first(where: { $0.id == tv.id || $0.name == tv.name }) else { return }
                output = .tv
                model.pickTV(paired)
            }
            .environment(model).environment(\.covers, model)
        }
    }

    private var choice: Choice {
        switch output {
        case .mac: .mac
        case .iPhone: .device
        case .tv: .tv(model.tvOutput.current?.id ?? "")
        }
    }

    private func pick(_ picked: Choice) {
        Haptics.tick()
        switch picked {
        case .mac:
            output = .mac
            model.mac?.output = .mac
        case .device:
            output = .iPhone
            model.mac?.output = .iPhone
        case let .tv(id):
            guard let tv = model.tvOutput.all.first(where: { $0.id == id }) else { return }
            guard tv.paired else {
                pairingTV = tv
                return
            }
            output = .tv
            model.pickTV(tv)
        }
    }
}

/// A round glass button of the top row, as the web remote's `.glass-round`, in Liquid Glass.
struct GlassRoundButton<Badge: View>: View {
    let systemImage: String
    let label: String
    var tint: Color? = nil
    var glyph: Color = Theme.ink
    let action: () -> Void
    @ViewBuilder var badge: Badge

    init(systemImage: String, label: String, tint: Color? = nil, glyph: Color = Theme.ink, action: @escaping () -> Void,
         @ViewBuilder badge: () -> Badge = { EmptyView() }) {
        self.systemImage = systemImage
        self.label = label
        self.tint = tint
        self.glyph = glyph
        self.action = action
        self.badge = badge()
    }

    var body: some View {
        PressButton(style: BareStyle(), action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(glyph)
                .frame(width: 44, height: 44)
                .overlay { badge }
                .contentShape(.circle)
        }
        .faceGlass(tint.map { .regular.tint($0).interactive() } ?? .regular.interactive(), in: .circle, tint: tint)
        .accessibilityLabel(label)
    }
}

/// Share renders the song with its key, tempo and instruments to an M4A named after the song and its key, fills a
/// ring around the button while it works, then opens the share sheet. A failure turns the button red, and a tap on
/// it tries again.
struct ShareButton: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        ZStack(alignment: .topTrailing) {
            GlassRoundButton(systemImage: "square.and.arrow.up", label: "Share",
                             tint: ui.share == .failed ? Theme.redTint : nil,
                             glyph: ui.share == .failed ? Theme.redText : Theme.ink) {
                SongShare.start(ui: ui, player: model.player)
            } badge: {
                if case let .rendering(progress) = ui.share {
                    Circle()
                        .trim(from: 0, to: max(0.02, progress))
                        .stroke(Color(Theme.honey), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1.5)
                        .animation(.linear(duration: 0.1), value: progress)
                }
            }
            .accessibilityIdentifier("shareButton")
            .accessibilityValue(shareValue)

            if ui.share == .failed {
                Button {
                    ui.share = .idle
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 20, height: 20)
                        .background(Theme.card, in: .circle)
                        .shadow(color: Theme.shadow, radius: 2, y: 1)
                }
                .buttonStyle(.plain)
                .offset(x: 6, y: -6)
                .accessibilityLabel("Dismiss")
            }
        }
    }

    private var shareValue: String {
        if case let .rendering(progress) = ui.share { return "\(Int(progress * 100))%" }
        return ""
    }
}

/// Renders the song that plays for Share, from the top row or the dock.
@MainActor
enum SongShare {
    static func start(ui: PlayerUI, player: Player) {
        guard let song = player.song else { return }
        if case .rendering = ui.share { return }
        ui.share = .rendering(0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(Self.fileName(song, player: player, relative: ui.relative))
        Task {
            try? FileManager.default.removeItem(at: url)
            do {
                try await player.engine.render(to: url) { progress in
                    Task { @MainActor in
                        if case .rendering = ui.share { ui.share = .rendering(progress) }
                    }
                }
                guard !ui.frozenShare else { return }
                ui.share = .idle
                Haptics.tap()
                ShareSheet.present([url])
            } catch {
                ui.share = .failed
            }
        }
    }

    /// "Paper Lanterns in F♯.m4a": the song and the key that it plays in.
    static func fileName(_ song: Song, player: Player, relative: Bool) -> String {
        let title = song.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if let key = player.originalKey {
            let heard = KeySpelling.heard(key, shift: player.semitones, relative: relative)
            return "\(title) in \(KeySpelling.tonic(heard))\(heard.minor ? "m" : "").m4a"
        }
        return player.semitones == 0 ? "\(title).m4a" : "\(title) \(FifthsRing.label(ofShift: player.semitones)).m4a"
    }
}

/// The system share sheet, from the view controller at the top of the key window.
@MainActor
enum ShareSheet {
    static func present(_ items: [Any]) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
    }
}

/// What the app does before the song plays, like "Copying 40%", under the top row. A failure turns it red with Retry,
/// and ✕ puts it away.
struct ActivityPill: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            if let activity = player.activity {
                HStack(spacing: 8) {
                    if activity.failed {
                        Text(activity.title)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Retry") {
                            Task { await player.retry() }
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .font(Theme.font(13, .bold))
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Theme.card, in: .capsule)
                        .accessibilityIdentifier("activityRetry")
                        Button {
                            player.setActivity(nil)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .heavy))
                                .frame(width: 24, height: 24)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")
                    } else {
                        Text(activity.title + (activity.progress.map { " \(Int(($0 * 100).rounded()))%" } ?? ""))
                            .monospacedDigit()
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(Theme.font(13, .semibold))
                .foregroundStyle(activity.failed ? Theme.redText : Theme.ink)
                .padding(.leading, 12)
                .padding(.trailing, activity.failed ? 4 : 12)
                .padding(.vertical, 4)
                .frame(minHeight: 32)
                .background {
                    if activity.failed {
                        shape.fill(Theme.redTint)
                    } else {
                        shape.fill(Theme.card)
                            .overlay(alignment: .leading) {
                                GeometryReader { box in
                                    Theme.honeyTint.frame(width: box.size.width * (activity.progress ?? 0))
                                }
                                .clipShape(shape)
                            }
                            .overlay(shape.strokeBorder(Theme.cardLine, lineWidth: 0.5))
                            .shadow(color: Theme.shadow, radius: 8, y: 3)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("activity")
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: player.activity)
    }
}

/// AirPlay: the system's list of the speakers and TVs that can play what this device plays.
struct AirPlayButton: View {
    var body: some View {
        RoutePicker()
            .frame(width: 44, height: 44)
            .faceGlass(.regular.interactive(), in: .circle)
            .accessibilityLabel("AirPlay")
            .accessibilityIdentifier("airplay-button")
    }
}

/// The system's AirPlay button. A change of `trigger` opens its list, for a menu item that stands in for the button.
struct RoutePicker: UIViewRepresentable {
    var trigger = 0
    /// Left out of VoiceOver, where the menu item stands in for it.
    var hidden = false

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.tintColor = UIColor(Theme.ink)
        view.activeTintColor = UIColor(Theme.honeyText)
        view.backgroundColor = .clear
        view.accessibilityElementsHidden = hidden
        context.coordinator.trigger = trigger
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        guard trigger != context.coordinator.trigger else { return }
        context.coordinator.trigger = trigger
        // The list opens from the picker's own button, which has no public way to be pressed. A menu item asks for
        // it while its menu is still closing, and iOS shows nothing over a menu that is on its way out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak view] in
            guard let view, let button = Self.button(in: view) else { return }
            button.sendActions(for: .touchUpInside)
        }
    }

    private static func button(in view: UIView) -> UIButton? {
        for subview in view.subviews {
            if let button = subview as? UIButton { return button }
            if let button = button(in: subview) { return button }
        }
        return nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var trigger = 0
    }
}

/// Whether this device's audio goes to an AirPlay speaker or TV, kept up to date with the audio session's route.
@MainActor
@Observable
final class AudioRoute {
    private(set) var airPlay = false
    @ObservationIgnored nonisolated(unsafe) private var observer: NSObjectProtocol?

    init() {
        read()
        observer = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func read() {
        airPlay = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }
}
