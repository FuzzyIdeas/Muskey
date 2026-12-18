import AppKit
import SwiftUI

/// A pill at the top right of the screen for a song that Muskey opens: a link that downloads, with its progress and a
/// ✕ that stops it, or a failure, in red, with the action that recovers from it and a ✕ that dismisses it. A song that
/// plays opens the HUD, which takes the pill's place.
/// The name of a song, an album or a recording inside a pill's sentence, in quotes, so that `Adding “Top songs” failed`
/// reads as a name. The words that stand in before a name is known (`album`, `song`, `3 songs`) stay bare.
func quotedName(_ name: String) -> String {
    let words = name.split(separator: " ")
    let standIn = ["album", "song", "songs"].contains(name.lowercased())
        || words.count == 2 && Int(words[0]) != nil && ["song", "songs"].contains(words[1].lowercased())
    return standIn ? name : "“\(name)”"
}

final class ActivityPill {
    var onRetry: () -> Void = {}
    var onInstall: () -> Void = {}
    var onDismiss: () -> Void = {}
    var onReveal: () -> Void = {}
    var onSettings: () -> Void = {}
    /// The ✕ of a download that runs, with what the pill showed when it was pressed.
    var onStop: (OpenActivity) -> Void = { _ in }
    /// The ✕ of the `2 queued` chip.
    var onDropQueue: () -> Void = {}
    /// Keep, Delete and Continue on an album whose ✕ was pressed once songs had finished.
    var onKeep: () -> Void = {}
    var onDelete: () -> Void = {}

    private let model = ActivityPillModel()
    private static let size = CGSize(width: 460, height: 64)

    private lazy var panel: NSPanel = {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // The transparent part of the panel lets clicks through to what is under it.
        panel.contentView = FirstClickHostingView(rootView: ActivityPillView(model: model))
        return panel
    }()

    init() {
        model.retry = { [weak self] in self?.onRetry() }
        model.install = { [weak self] in self?.onInstall() }
        model.reveal = { [weak self] in self?.onReveal() }
        model.settings = { [weak self] in self?.onSettings() }
        model.stop = { [weak self] in
            guard let self, let activity = model.activity else { return }
            onStop(activity)
        }
        model.dropQueue = { [weak self] in self?.onDropQueue() }
        model.keep = { [weak self] in self?.onKeep() }
        model.delete = { [weak self] in self?.onDelete() }
        model.dismiss = { [weak self] in
            self?.show(nil)
            self?.onDismiss()
        }
    }

    func show(_ activity: OpenActivity?) {
        let shown = model.activity != nil
        model.activity = activity
        guard activity != nil else {
            guard shown else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.1; panel.animator().alphaValue = 0 }) { [weak self] in
                guard let self, model.activity == nil else { return }
                panel.orderOut(nil)
            }
            return
        }
        guard !shown || !panel.isVisible else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: visible.maxX - Self.size.width - 8, y: visible.maxY - Self.size.height - 4))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
    }
}

final class ActivityPillModel: ObservableObject {
    @Published var activity: OpenActivity?
    var retry: () -> Void = {}
    var install: () -> Void = {}
    var dismiss: () -> Void = {}
    var reveal: () -> Void = {}
    var settings: () -> Void = {}
    var stop: () -> Void = {}
    var dropQueue: () -> Void = {}
    var keep: () -> Void = {}
    var delete: () -> Void = {}
}

/// The Stop menu of an album that downloads. Keep ends the add with the songs that finished written into the album,
/// Delete ends it and deletes every song that it downloaded, and closing the menu leaves the add running.
struct AlbumStopMenu<Label: View>: View {
    let finished: Int
    let keep: () -> Void
    let delete: () -> Void
    let label: Label

    var body: some View {
        Menu {
            Button("Keep currently downloaded songs (\(finished))", action: keep)
                .disabled(finished == 0)
            Button("Delete downloaded songs", role: .destructive, action: delete)
        } label: {
            label
        }
        .fixedSize()
        .help("Stop adding the album")
    }
}

extension AlbumStopMenu where Label == Text {
    /// The system's pull-down look, with its own chevron.
    init(finished: Int, keep: @escaping () -> Void, delete: @escaping () -> Void) {
        self.init(finished: finished, keep: keep, delete: delete, label: Text("Stop"))
    }
}

struct ActivityPillView: View {
    @ObservedObject var model: ActivityPillModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.renderingPreview) private var renderingPreview

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            if let activity = model.activity {
                pill(activity)
                    .padding(12)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .animation(.easeOut(duration: 0.15), value: model.activity)
    }

    @ViewBuilder private func pill(_ activity: OpenActivity) -> some View {
        switch activity {
        case let .opening(step, name, _, progress):
            // A file on a network volume reads before it plays, and nothing of it is deleted.
            working(name, progress: progress, stop: step == .reading ? "Stop opening the song" : "Stop and delete the download")
        case let .installing(progress):
            working("yt-dlp", progress: progress, stop: "Stop installing yt-dlp")
        case let .failed(name):
            failure(name) { button("Retry", action: model.retry) }
        case let .needsDownloader(name):
            failure(name) { button("Install yt-dlp", action: model.install) }
        case .installFailed:
            failure("yt-dlp") { button("Retry", action: model.retry) }
        case let .unplayable(name):
            failure(name) { EmptyView() }
        case let .saving(name, progress):
            working("Saving \(quotedName(name))", progress: progress)
        case let .separating(name, progress, left):
            // Many minutes, so the time left shows beside the part done.
            let percent = "\(Int(((progress ?? 0) * 100).rounded(.down)))%"
            working("Accurate separation of \(quotedName(name))", progress: progress,
                    detail: left.map { "\(percent) · \(AccurateSeparation.describe($0)) left" } ?? percent, stop: "Stop the accurate separation")
        case let .separated(name, instruments):
            done("\(quotedName(name)) separated into \(instruments) instruments") { EmptyView() }
        case let .separationFailed(name):
            failure("Accurate separation of \(quotedName(name)) failed") { button("Retry", action: model.retry) }
        case let .separationPaused(name, progress):
            done("Accurate separation of \(quotedName(name)) paused at \(Int((progress * 100).rounded(.down)))%", symbol: "pause.circle.fill") {
                button("Resume", action: model.retry)
            }
        case let .recording(name, left, progress):
            working("Recording \(quotedName(name))", progress: progress, detail: left)
        case let .saved(name):
            done("\(quotedName(name)) saved") { button("Show in Finder", action: model.reveal) }
        case let .saveFailed(name):
            failure("Saving \(quotedName(name)) failed") { button("Retry", action: model.retry) }
        case let .recovered(name):
            done("\(quotedName(name)) recovered") { button("Play", action: model.reveal) }
        case let .recordingFailed(name):
            failure("Saving \(quotedName(name)) failed") { button("Retry", action: model.retry) }
        case let .addingAlbum(name, detail, progress, stoppable, finished):
            working("Adding \(quotedName(name))", progress: progress, detail: detail, album: stoppable ? finished : nil)
        case let .albumKept(name, songs, inDownloads):
            done("\(songs) \(songs == 1 ? "song" : "songs") of \(quotedName(name)) added") {
                button(inDownloads ? "Show in Finder" : "Show in Library", action: model.reveal)
            }
        case let .songsMoving(text):
            working(text, progress: nil)
        case let .songsMoved(text, show):
            done(text) { if show { button("Show in Library", action: model.reveal) } }
        case let .songsFailed(text):
            failure(text) { EmptyView() }
        case let .albumAdded(name, inDownloads, inLibrary):
            done(inDownloads ? "\(quotedName(name)) added to Downloads" : "\(quotedName(name)) added", detail: inLibrary > 0 ? "\(inLibrary) already in library" : nil) {
                button(inDownloads ? "Show in Finder" : "Show in Library", action: model.reveal)
            }
        case let .syncingPlaylist(name, songs, detail, progress, finished):
            if songs == 0 {
                working("Syncing \(quotedName(name))", progress: nil)
            } else {
                working("Downloading \(songs) \(songs == 1 ? "song" : "songs") to \(quotedName(name))", progress: progress, detail: detail, album: finished)
            }
        case let .playlistSynced(name, songs):
            done(songs == 0 ? "No new songs in \(quotedName(name))" : "Added \(songs) \(songs == 1 ? "song" : "songs") to \(quotedName(name))") {
                button("Show in Library", action: model.reveal)
            }
        case let .albumFailed(name):
            failure("Adding \(quotedName(name)) failed") { button("Retry", action: model.retry) }
        case let .addingSong(name, progress, queued):
            working("Adding \(quotedName(name))", progress: progress, queued: queued, stop: "Stop and delete the download")
        case let .songAdded(name):
            done("\(quotedName(name)) added") { button("Show in Library", action: model.reveal) }
        case let .songInLibrary(name):
            done("\(quotedName(name)) already in library") { button("Show in Library", action: model.reveal) }
        case let .songWaiting(name):
            done("\(quotedName(name)) downloaded") { button("Show in Downloads", action: model.reveal) }
        case let .albumWaiting(name):
            done("\(quotedName(name)) downloaded") { button("Show in Downloads", action: model.reveal) }
        case let .songFailed(name, retry):
            failure("Adding \(quotedName(name)) failed") { if retry { button("Retry", action: model.retry) } }
        case .noLink:
            failure("No link copied") { button("Retry", action: model.retry) }
        case .noLibrary:
            failure("No library folder") { button("Open Settings", action: model.settings) }
        }
    }

    /// A download that runs, or a save. `stop` is the tooltip of the ✕ that stops a download; a save has none, since
    /// the HUD cancels it.
    /// `album` is the number of songs that finished, for the Stop menu of an album that can still be stopped.
    private func working(_ name: String, progress: Double?, detail: String? = nil, queued: Int = 0, stop: String? = nil,
                         album: Int? = nil) -> some View {
        HStack(spacing: 8) {
            ProgressRing(progress: progress)
                .frame(width: 14, height: 14)
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
            // Rounded down, as on the HUD's save layout, so the two agree and neither reads 100% before the end.
            if let detail = detail ?? progress.map({ "\(Int(($0 * 100).rounded(.down)))%" }) {
                Text(detail)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            // More links copied while this one downloads, which download after it. Their ✕ drops them, and the song
            // that downloads goes on.
            if queued > 0 {
                HStack(spacing: 4) {
                    Text("\(queued) queued")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button(action: model.dropQueue) {
                        Image(systemName: "xmark")
                            .font(.system(size: 7, weight: .heavy))
                            .foregroundStyle(.secondary)
                            .frame(width: 12, height: 12)
                            .background(Circle().fill(.primary.opacity(0.08)))
                            .contentShape(Circle().inset(by: -3))
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help("Drop the queued links")
                    .accessibilityLabel("Drop the queued links")
                }
                .padding(.leading, 7)
                .padding(.trailing, 3)
                .frame(height: 18)
                .background(Capsule().fill(.primary.opacity(0.08)))
                .fixedSize()
            }
            if let album {
                AlbumStopMenu(finished: album, keep: model.keep, delete: model.delete)
                    .controlSize(.small)
                    .buttonBorderShape(.capsule)
            }
        }
        .font(.system(size: 12, weight: .semibold, design: .rounded))
        .padding(.leading, 12)
        .padding(.trailing, album == nil ? 12 : 6)
        .padding(.vertical, album == nil ? 8 : 5)
        .modifier(PillGlass(preview: renderingPreview, scheme: colorScheme))
        .overlay(alignment: .topLeading) {
            if let stop {
                CloseButton(size: 13, help: stop, action: model.stop)
                    .offset(x: -4, y: -4)
            }
        }
    }

    private func failure(_ name: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(StripColors.text(.red, colorScheme))
            action()
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(Capsule().fill(StripColors.tint(.red, strong: false, colorScheme)))
        .modifier(PillGlass(preview: renderingPreview, scheme: colorScheme))
        .overlay(alignment: .topLeading) {
            CloseButton(size: 13, action: model.dismiss)
                .offset(x: -4, y: -4)
        }
    }

    /// Work that finished, with the action that follows from it and a button that dismisses the pill. A paused separation
    /// shows the same way with a pause `symbol`, in grey, since nothing went wrong and nothing is done yet.
    private func done(_ text: String, detail: String? = nil, symbol: String = "checkmark.circle.fill", @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(symbol == "checkmark.circle.fill" ? StripColors.text(.sage, colorScheme) : Color.secondary)
            Text(text)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
            // Songs that the add left out, like the songs that the library has already.
            if let detail {
                Text(detail)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(Capsule().fill(.primary.opacity(0.08)))
                    .fixedSize()
            }
            action()
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .modifier(PillGlass(preview: renderingPreview, scheme: colorScheme))
        .overlay(alignment: .topLeading) {
            CloseButton(size: 13, action: model.dismiss)
                .offset(x: -4, y: -4)
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
    }
}

/// Glass around the pill. ImageRenderer draws neither glass nor what sits inside it, so `--render` gets a flat stand-in.
private struct PillGlass: ViewModifier {
    let preview: Bool
    let scheme: ColorScheme

    func body(content: Content) -> some View {
        if preview {
            content.background(Capsule().fill(scheme == .dark ? Color(white: 0.2) : Color(white: 0.97)).shadow(color: .black.opacity(0.15), radius: 6, y: 2))
        } else {
            content.glassEffect(in: Capsule())
        }
    }
}

/// How much of a download is done, or a turning arc while that isn't known.
private struct ProgressRing: View {
    let progress: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.3), lineWidth: 2)
            if let progress {
                Circle()
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.2), value: progress)
            } else {
                TimelineView(.animation(paused: reduceMotion)) { context in
                    Circle()
                        .trim(from: 0, to: 0.25)
                        .stroke(.primary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                }
            }
        }
    }
}
