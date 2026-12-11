import AppKit
import Carbon.HIToolbox
import ImageIO
import SwiftUI

// MARK: Panel

/// Albums: the albums of the music folders in Settings > Remote as a row of vinyl sleeves, the riffle of the iPhone's
/// vinyl cabinet, in a glass panel of its own near the top of the screen. A drag or a two-finger scroll riffles through
/// the sleeves, ← and → step one album, and a click on the front sleeve or Return plays its album. A click on another
/// sleeve brings it to the front, and a right-click on a sleeve opens what else can be done with its album.
///
/// The panel is apart from the HUD, whose scrolls change the tempo and the stems or skip songs, and whose drags move it.
/// It brings Muskey to the front while it shows, as Open URL does, and closes when an album starts playing, when
/// another window is clicked, or with Escape.
@MainActor final class AlbumCabinetPanel: NSObject, NSWindowDelegate {
    var onPlay: ([URL]) -> Void = { _ in }
    /// Play Next, or Add to Queue with `next` false.
    var onQueue: ([URL], _ next: Bool) -> Void = { _, _ in }
    /// Muskey Player has a queue that albums can be added to.
    var queueable: () -> Bool = { false }
    var onSettings: () -> Void = {}
    var onClose: () -> Void = {}
    var onLog: (String) -> Void = { _ in }

    /// The glass, and the room around it for its shadow.
    static let glass = CGSize(width: 960, height: 492)
    static let margin: CGFloat = 24
    static var size: CGSize { CGSize(width: glass.width + 2 * margin, height: glass.height + 2 * margin) }

    let model = AlbumCabinetModel()

    private lazy var panel: CabinetPanel = {
        let panel = CabinetPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.onKey = { [weak self] in self?.key($0) ?? false }
        panel.contentView = FirstClickHostingView(rootView: AlbumCabinetView(model: model).padding(Self.margin))
        return panel
    }()

    override init() {
        super.init()
        model.play = { [weak self] album in self?.play(album) }
        model.queue = { [weak self] album, next in self?.queue(album, next: next) }
        model.queueable = { [weak self] in self?.queueable() ?? false }
        model.close = { [weak self] in self?.close() }
        model.openSettings = { [weak self] in
            self?.close()
            self?.onSettings()
        }
        model.log = { [weak self] in self?.onLog($0) }
    }

    var isShown: Bool { panel.isVisible }

    /// Shows the panel near the top of the screen with the pointer. It shows at once, since it comes from a key, a
    /// button or a menu item, and the albums fill it as they are read.
    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let size = Self.size
            let top = visible.maxY - max(0, min(visible.height * 0.14, visible.height - size.height))
            panel.setFrameOrigin(NSPoint(x: (visible.midX - size.width / 2).rounded(), y: (top - size.height).rounded()))
        }
        panel.alphaValue = 1
        model.open()
        // macOS gives the keyboard to a panel of an app in the background only right after a click in that app, so
        // Muskey comes in front while the panel is open.
        NSApp.takeFocus()
        panel.makeKeyAndOrderFront(nil)
        onLog("albums: shown")
    }

    func close() {
        guard panel.isVisible, !closing else { return }
        closing = true
        model.closed()
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.1; panel.animator().alphaValue = 0 }) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panel.orderOut(nil)
                self.closing = false
                self.onLog("albums: closed")
                self.onClose()
            }
        }
    }

    func toggle() { isShown ? close() : show() }

    private var closing = false

    private func play(_ album: MacAlbum) {
        onLog("albums: playing an album of \(album.songs.count) songs")
        close()
        onPlay(album.urls)
    }

    private func queue(_ album: MacAlbum, next: Bool) {
        onLog("albums: \(next ? "playing next" : "adding to the queue") an album of \(album.songs.count) songs")
        onQueue(album.urls, next)
    }

    /// ← and → step through the albums, Return plays the front one, and Escape, ⌘W or ⌘B closes the panel.
    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)
        if flags == .command, code == kVK_ANSI_W || code == kVK_ANSI_B {
            close()
            return true
        }
        guard flags.isEmpty || flags == .shift else { return false }
        switch code {
        case kVK_LeftArrow: model.step(flags == .shift ? -10 : -1)
        case kVK_RightArrow: model.step(flags == .shift ? 10 : 1)
        case kVK_Home: model.step(-model.albums.count)
        case kVK_End: model.step(model.albums.count)
        case kVK_Return, kVK_ANSI_KeypadEnter: model.playFront()
        case kVK_Escape: close()
        default: return false
        }
        return true
    }

    func windowDidResignKey(_: Notification) {
        onLog("albums: lost the keyboard to \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "another app")")
        // `--albums-stay` keeps the panel open for tests, which bring another app to the front between steps.
        guard !TestFlags.has("--albums-stay") else { return }
        close()
    }
}

/// Takes the keyboard as a borderless panel, and hands the keys of the albums to the panel's owner before any view.
private final class CabinetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onKey: (NSEvent) -> Bool = { _ in false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKey(event) { return }
        super.sendEvent(event)
    }
}

// MARK: Model

/// The albums of the panel, read from the music folders each time it opens, and read again while the tags of new files
/// are read, with the flow that riffles through them and their covers.
@MainActor final class AlbumCabinetModel: ObservableObject {
    enum Status: Equatable {
        case loading, noFolders, noSongs, ready
    }

    @Published private(set) var albums: [MacAlbum] = []
    @Published private(set) var status: Status = .loading
    /// Songs whose tags aren't read yet.
    @Published private(set) var pending = 0
    let flow = CabinetFlow()
    let covers = CabinetCovers()

    var play: (MacAlbum) -> Void = { _ in }
    var queue: (MacAlbum, Bool) -> Void = { _, _ in }
    var queueable: () -> Bool = { false }
    var close: () -> Void = {}
    var openSettings: () -> Void = {}
    var log: (String) -> Void = { _ in }

    /// Bumped on each open and close, so a read that started before stops.
    private var generation = 0
    private var reading: Task<Void, Never>?

    init() {
        flow.onFront = { [weak self] front in self?.frontChanged(front) }
    }

    /// Reads the albums, and reads them again every few seconds while tags of new files are read, for at most four
    /// minutes, or until the panel closes.
    func open() {
        generation += 1
        let generation = generation
        reading?.cancel()
        reading = Task { @MainActor [weak self] in
            var reads = 0
            while let self, generation == self.generation, !Task.isCancelled {
                guard !Preferences.shared.remoteFolders.isEmpty else {
                    apply([], pending: 0, noFolders: true)
                    return
                }
                let index = await WebRemote.shared.folderIndex()
                let read = await WebLibrary.shared.albumTags(index)
                let grouped = await Task.detached(priority: .userInitiated) { MacAlbums.group(index, tags: read.tags) }.value
                guard generation == self.generation else { return }
                apply(grouped, pending: read.pending, noFolders: false)
                reads += 1
                guard read.pending > 0, reads < 120 else { return }
                try? await Task.sleep(for: .seconds(reads < 6 ? 0.5 : 2))
            }
        }
    }

    func closed() {
        generation += 1
        reading?.cancel()
        reading = nil
        flow.stop()
    }

    /// New albums keep the album in front where the flow stands still, and the new ones fill in around it.
    private func apply(_ grouped: [MacAlbum], pending: Int, noFolders: Bool) {
        let frontID = albums.indices.contains(flow.front) ? albums[flow.front].id : nil
        let changed = grouped.map(\.id) != albums.map(\.id)
        if pending < self.pending { covers.retryMissing() }
        self.pending = pending
        status = noFolders ? .noFolders : grouped.isEmpty ? (pending > 0 ? .loading : .noSongs) : .ready
        guard changed || grouped != albums else { return }
        albums = grouped
        flow.setCount(grouped.count)
        if changed, flow.idle, let frontID, let index = grouped.firstIndex(where: { $0.id == frontID }), index != flow.front { flow.jump(to: index) }
        if changed { log("albums: \(grouped.count) albums, \(pending) songs to read") }
        covers.request(albums, around: flow.front)
    }

    private func frontChanged(_ front: Int) {
        covers.request(albums, around: front)
    }

    var frontAlbum: MacAlbum? { albums.indices.contains(flow.front) ? albums[flow.front] : nil }

    func step(_ by: Int) {
        flow.step(by, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func playFront() {
        guard let album = frontAlbum else { return }
        play(album)
    }

    /// What else can be done with an album, on a right-click on its sleeve.
    func menu(for index: Int, event: NSEvent, in view: NSView) {
        guard albums.indices.contains(index) else { return }
        let album = albums[index]
        let menu = NSMenu()
        menu.autoenablesItems = false
        let target = CabinetMenuTarget(album: album, model: self)
        func item(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = target
            menu.addItem(item)
        }
        item("Play", #selector(CabinetMenuTarget.play))
        if queueable() {
            item("Play Next", #selector(CabinetMenuTarget.playNext))
            item("Add to Queue", #selector(CabinetMenuTarget.addToQueue))
        }
        menu.addItem(.separator())
        item("Show in Finder", #selector(CabinetMenuTarget.showInFinder))
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
}

/// The target of the items of a sleeve's menu, kept alive by the items that point at it.
private final class CabinetMenuTarget: NSObject {
    let album: MacAlbum
    weak var model: AlbumCabinetModel?

    init(album: MacAlbum, model: AlbumCabinetModel) {
        self.album = album
        self.model = model
    }

    @objc func play() { MainActor.assumeIsolated { model?.play(album) } }
    @objc func playNext() { MainActor.assumeIsolated { model?.queue(album, true) } }
    @objc func addToQueue() { MainActor.assumeIsolated { model?.queue(album, false) } }
    @objc func showInFinder() { NSWorkspace.shared.activateFileViewerSelecting(Array(album.urls.prefix(1))) }
}

// MARK: Flow

/// The flow's position, moved by the pointer and by a display link while it coasts or springs, with a tick of the
/// trackpad for each sleeve that passes the front.
@MainActor final class CabinetFlow: ObservableObject {
    @Published private(set) var pos: Double = 0
    @Published private(set) var front = 0
    private(set) var motion = SleeveFlowMotion(count: 0)
    /// The last press or touch caught the flow while it moved, so letting go only lets it settle.
    private(set) var caught = false
    /// The view whose screen paces the frames.
    weak var host: NSView?
    var onFront: (Int) -> Void = { _ in }
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var lastTick: CFTimeInterval = 0

    /// Ticks at most this often, so a fast riffle doesn't buzz.
    static let tickInterval: CFTimeInterval = 0.04

    var count: Int { motion.count }
    var idle: Bool { motion.mode == .idle }

    func setCount(_ n: Int) {
        guard n != motion.count else { return }
        motion.setCount(n)
        sync(tick: false)
    }

    func touchDown(at time: TimeInterval, screenLength: Double, pointsPerAlbum: Double) {
        motion.screenLength = screenLength
        motion.pointsPerAlbum = pointsPerAlbum
        caught = motion.touchDown(at: time)
        sync()
        run()
    }

    func start(after travel: Double, at time: TimeInterval) {
        motion.start(after: travel, at: time)
    }

    func drag(_ travel: Double, at time: TimeInterval) {
        motion.drag(travel, at: time)
        sync()
    }

    func release(at time: TimeInterval) {
        motion.release(at: time)
        sync()
        run()
    }

    /// After a press or a touch that didn't riffle: the flow settles on the nearest sleeve.
    func settle() {
        guard motion.mode == .drag else { return }
        motion.release(velocity: 0)
        run()
    }

    func goTo(_ index: Int, omega: Double = 10) {
        motion.goTo(index, omega: omega)
        run()
    }

    /// Steps from the album that the flow is on its way to, so quick presses add up, with a spring stiffer than a
    /// click's, since keys repeat.
    func step(_ by: Int, reduceMotion: Bool) {
        guard motion.count > 0 else { return }
        let from = motion.mode == .idle ? front : Int(min(max(motion.target, 0), Double(motion.count - 1)).rounded())
        let to = min(max(from + by, 0), motion.count - 1)
        if reduceMotion { return jump(to: to) }
        goTo(to, omega: 16)
    }

    func jump(to index: Int) {
        stop()
        motion.jump(to: index)
        sync(tick: false)
    }

    /// Stands still between two albums, for renders of a riffle in the middle.
    func stand(at position: Double) {
        stop()
        motion.stand(at: position)
        sync(tick: false)
    }

    private func sync(tick: Bool = true) {
        if pos != motion.pos { pos = motion.pos }
        let now = motion.front
        guard now != front else { return }
        front = now
        onFront(now)
        guard tick, motion.mode != .idle else { return }
        let time = CACurrentMediaTime()
        guard time - lastTick >= Self.tickInterval else { return }
        lastTick = time
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func run() {
        guard link == nil else { return }
        guard let host, host.window != nil else {
            // Without a view on screen there are no frames, so the flow goes straight to where it would settle.
            if motion.moving { motion.jump(to: Int(min(max(motion.target, 0), Double(max(motion.count - 1, 0))).rounded())) }
            return sync(tick: false)
        }
        let link = host.displayLink(target: CabinetTicker { [weak self] link in self?.frame(link) }, selector: #selector(CabinetTicker.fire))
        link.add(to: .main, forMode: .common)
        self.link = link
        lastFrame = CACurrentMediaTime()
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    private func frame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = min(0.05, max(0, now - lastFrame))
        lastFrame = now
        let moving = motion.step(dt)
        sync()
        if !moving, motion.mode != .drag { stop() }
    }
}

/// The display link's target, which holds the flow weakly, since a display link holds its target.
private final class CabinetTicker: NSObject {
    let tick: @MainActor (CADisplayLink) -> Void

    init(_ tick: @escaping @MainActor (CADisplayLink) -> Void) {
        self.tick = tick
    }

    @objc func fire(_ link: CADisplayLink) {
        MainActor.assumeIsolated { tick(link) }
    }
}

// MARK: Covers

/// The covers of the albums near the front, made small off the main thread from the covers that the iPhone gets too.
@MainActor final class CabinetCovers: ObservableObject {
    @Published private(set) var images: [String: NSImage] = [:]
    private var asked: Set<String> = []
    /// Albums without a cover, or whose tags weren't read when it was asked for.
    private var missing: Set<String> = []

    /// The longest side of a cover, in pixels: twice the front sleeve, for Retina screens.
    static let pixels = 2 * Int(CabinetLayout.side)
    static let reach = 14

    func request(_ albums: [MacAlbum], around front: Int) {
        guard !albums.isEmpty else { return }
        let lo = max(0, front - Self.reach), hi = min(albums.count - 1, front + Self.reach)
        guard lo <= hi else { return }
        // The front album first, then outwards.
        let order = (lo ... hi).sorted { abs($0 - front) < abs($1 - front) }
        for i in order {
            let album = albums[i]
            guard images[album.id] == nil, !asked.contains(album.id), !missing.contains(album.id) else { continue }
            asked.insert(album.id)
            Task { @MainActor [weak self] in
                let data = await WebLibrary.shared.cover(of: album)
                let image = await Task.detached(priority: .userInitiated) { data.flatMap { Self.small($0, pixels: Self.pixels) } }.value
                guard let self else { return }
                asked.remove(album.id)
                if let image {
                    if images.count > 240 { images.removeAll() }
                    images[album.id] = image
                } else {
                    missing.insert(album.id)
                }
            }
        }
    }

    /// Covers that were missing are asked for again once more tags were read.
    func retryMissing() { missing.removeAll() }

    nonisolated static func small(_ data: Data, pixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary)
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// Covers for renders, which have no files to read.
    func set(_ image: NSImage, for id: String) { images[id] = image }
}

// MARK: Layout

/// Where the flow stands in the panel: the front sleeve a little left of the middle, with its record peeking out on its
/// right and its title under it, and stacks that reach both edges of the panel.
struct CabinetLayout: Equatable {
    let size: CGSize
    let centre: CGPoint
    let step: Double
    let range: Double

    static let side: CGFloat = 288
    /// The share of the sleeve that its record peeks out by.
    static let peek: CGFloat = 0.08
    /// The room above the front sleeve, and under it for its title and artist.
    static let top: CGFloat = 22
    static let caption: CGFloat = 58
    static var height: CGFloat { top + side + caption }

    var side: CGFloat { Self.side }

    init(width: CGFloat) {
        size = CGSize(width: width, height: Self.height)
        let side = Self.side
        centre = CGPoint(x: (width / 2 - side * Self.peek / 2).rounded(), y: Self.top + side / 2)
        let reach = max(centre.x - side / 2, width - centre.x - side / 2)
        (step, range) = Self.stack(side: side, reach: reach)
    }

    var geometry: SleeveFlowGeometry { SleeveFlowGeometry(side: side, vertical: false, range: range, step: step) }
    var front: CGRect { CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side) }
    var radius: CGFloat { (side * 0.02).rounded() }
    var pointsPerAlbum: Double { SleeveFlowMotion.pointsPerAlbum(side: Double(side)) }
    var screenLength: Double { Double(size.width) }

    /// The spacing and the number of stacked sleeves that make a stack end at `reach` points past the front sleeve,
    /// as the iPhone's row does: the sleeve before the last, half faded, ends at the edge.
    static func stack(side: CGFloat, reach: CGFloat) -> (step: Double, range: Double) {
        var range = SleeveFlowGeometry.screenRange
        while true {
            let d = range - 1
            let none = end(side: side, step: 0, d: d)
            let tenth = end(side: side, step: 0.1, d: d)
            let step = tenth > none ? 0.1 * Double(reach - none) / Double(tenth - none) : 0.05
            if step <= 0.07 || range >= SleeveFlowGeometry.maxScreenRange { return (min(max(step, 0.03), 0.12), range) }
            range += 1
        }
    }

    private static func end(side: CGFloat, step: Double, d: Double) -> CGFloat {
        let m = SleeveFlowGeometry(side: side, vertical: false, step: step).place(d).transform
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
        let far = corners.map { SleeveFlowGeometry.project($0, m).x }.max() ?? side
        return far - side
    }

    /// The sleeve under a point of the stage, the nearest to the eye where several overlap. The front sleeve's record
    /// counts as part of it.
    func sleeve(at point: CGPoint, pos: Double, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let local = CGPoint(x: point.x - front.minX, y: point.y - front.minY)
        let geometry = geometry
        let lo = max(0, Int((pos - geometry.range).rounded(.up)))
        let hi = min(count - 1, Int((pos + geometry.range).rounded(.down)))
        guard lo <= hi else { return nil }
        let front = min(max(Int(pos.rounded()), 0), count - 1)
        var best: (index: Int, z: Double)?
        for i in lo ... hi {
            let placement = geometry.place(Double(i) - pos)
            let width = i == front ? side * (1 + Self.peek) : side
            guard SleeveFlowGeometry.contains(local, placement.transform, width: width, height: side) else { continue }
            if best == nil || placement.zIndex > best!.z { best = (i, placement.zIndex) }
        }
        return best?.index
    }
}

// MARK: Views

struct AlbumCabinetView: View {
    @ObservedObject var model: AlbumCabinetModel
    @Environment(\.colorScheme) private var colorScheme

    private var palette: Palette { Palette.of(colorScheme) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                switch model.status {
                case .noFolders: empty("Add your music folders in Settings > Remote")
                case .noSongs: empty("No songs in the music folders")
                case .loading, .ready: CabinetStage(model: model, flow: model.flow, covers: model.covers, palette: palette)
                }
            }
            .frame(height: CabinetLayout.height)
            Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 1)
            hints
        }
        .frame(width: AlbumCabinetPanel.glass.width, height: AlbumCabinetPanel.glass.height, alignment: .top)
        .modifier(HUDBackground(tint: .current, scheme: colorScheme))
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Albums")
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .foregroundStyle(palette.ink)
                .fixedSize()
            if let count {
                Text(count)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(Capsule().fill(palette.ink.opacity(0.07)))
                    .fixedSize()
            }
            Spacer(minLength: 0)
            RoundButton(symbol: "xmark", help: "Close the albums (esc)", label: "Close albums", key: "esc", palette: palette, action: model.close)
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .frame(height: 46)
    }

    /// The albums, or the songs whose tags are read while there are none yet.
    private var count: String? {
        if model.pending > 0 { return "Reading \(FeedbackKit.spaced(model.pending)) \(model.pending == 1 ? "song" : "songs")" }
        guard model.status == .ready else { return nil }
        return "\(FeedbackKit.spaced(model.albums.count)) \(model.albums.count == 1 ? "album" : "albums")"
    }

    private func empty(_ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(palette.muted.opacity(0.6))
            Text(text)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
            Button("Open Settings", action: model.openSettings)
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var hints: some View {
        HStack(spacing: 13) {
            hint(["←", "→"], "album")
            hint(["↩"], "play")
            HStack(spacing: 5) {
                HStack(spacing: 3) {
                    GestureCap(symbol: "hand.draw", text: "drag", palette: palette)
                    GestureCap(symbol: "arrow.left.and.right", text: "scroll", palette: palette)
                }
                Text("riffle")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .fixedSize()
            }
            hint(["esc"], "close")
            Spacer(minLength: 0)
        }
        .opacity(0.62)
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity)
    }

    private func hint(_ keys: [String], _ name: String) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) { ForEach(keys, id: \.self) { Keycap(text: $0, palette: palette) } }
            Text(name)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
                .fixedSize()
        }
    }
}

/// A gesture in the hints, drawn like a keycap with a symbol and its word.
private struct GestureCap: View {
    let symbol: String
    let text: String
    let palette: Palette

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold))
            Text(text).font(.system(size: 10, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(palette.ink.opacity(0.8))
        .padding(.horizontal, 4)
        .frame(minHeight: 16)
        .background(RoundedRectangle(cornerRadius: 4).fill(palette.ink.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(palette.ink.opacity(0.18), lineWidth: 0.5))
        .fixedSize()
    }
}

/// The sleeves near the front, drawn on every frame of a riffle with transforms, opacity and order only, the title of
/// the front album under it, and the view that takes the pointer over them.
private struct CabinetStage: View {
    @ObservedObject var model: AlbumCabinetModel
    @ObservedObject var flow: CabinetFlow
    @ObservedObject var covers: CabinetCovers
    let palette: Palette
    @Environment(\.renderingPreview) private var renderingPreview

    var body: some View {
        let layout = CabinetLayout(width: AlbumCabinetPanel.glass.width)
        ZStack(alignment: .topLeading) {
            sleeves(layout)
                // The stacks fade out at both ends of the glass.
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                           .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
                }
            caption(layout)
            if !renderingPreview {
                CabinetInput(model: model, layout: layout)
                    .accessibilityElement()
                    .accessibilityLabel("Albums")
                    .accessibilityValue(accessibilityValue)
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: model.step(1)
                        case .decrement: model.step(-1)
                        @unknown default: break
                        }
                    }
                    .accessibilityAction(named: "Play") { model.playFront() }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    private var accessibilityValue: String {
        guard let album = model.frontAlbum else { return "" }
        return "\(album.title), \(subtitle(album)), \(FeedbackKit.spaced(flow.front + 1)) of \(FeedbackKit.spaced(model.albums.count))"
    }

    private func subtitle(_ album: MacAlbum) -> String {
        guard album.untagged else { return album.artist }
        return album.songs.count == 1 ? "1 song" : "\(FeedbackKit.spaced(album.songs.count)) songs"
    }

    private func sleeves(_ layout: CabinetLayout) -> some View {
        let albums = model.albums
        let pos = flow.pos
        let count = albums.count
        let side = layout.side
        let geometry = layout.geometry
        let lo = max(0, Int((pos - geometry.range).rounded(.up)))
        let hi = min(count - 1, Int((pos + geometry.range).rounded(.down)))
        return ZStack {
            if lo <= hi {
                ForEach(Array(albums[lo ... hi].enumerated()), id: \.element.id) { offset, album in
                    let placement = geometry.place(Double(lo + offset) - pos)
                    CabinetSleeve(album: album, cover: covers.images[album.id], side: side, radius: layout.radius, palette: palette)
                        .equatable()
                        .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade)) }
                        .projectionEffect(ProjectionTransform(placement.transform))
                        .opacity(placement.opacity)
                        .zIndex(placement.zIndex)
                }
                let front = min(max(Int(pos.rounded()), 0), count - 1)
                let placement = geometry.place(Double(front) - pos)
                let record = side * 0.92
                // One record for whichever sleeve is in front, behind it, so the records don't pile up in the stacks.
                CabinetRecord(cover: covers.images[albums[front].id], size: record)
                    .offset(x: side * (1 + CabinetLayout.peek) - record)
                    .frame(width: side, height: side, alignment: .leading)
                    .projectionEffect(ProjectionTransform(placement.transform))
                    .zIndex(placement.zIndex - 0.5)
            }
        }
        .frame(width: side, height: side)
        .offset(x: layout.front.minX, y: layout.front.minY)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The title and artist of the front album, under its sleeve.
    private func caption(_ layout: CabinetLayout) -> some View {
        let sleeve = layout.front
        let width = layout.side * 1.6
        return VStack(spacing: 2) {
            if let album = model.frontAlbum {
                Text(album.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Text(subtitle(album))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(width: width)
        .offset(x: sleeve.midX - width / 2, y: sleeve.maxY + 12)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One sleeve: its album's cover, or a plain sleeve with its title for an album without one.
private struct CabinetSleeve: View, Equatable {
    let album: MacAlbum
    let cover: NSImage?
    let side: CGFloat
    let radius: CGFloat
    let palette: Palette

    static func == (a: Self, b: Self) -> Bool { a.album.id == b.album.id && a.cover === b.cover && a.side == b.side && a.radius == b.radius }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let cover {
                Image(nsImage: cover).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                plain
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
    }

    /// A sleeve of plain card in a muted tone of its own, with the title and the artist in its corner.
    private var plain: some View {
        // A hash that stays the same from launch to launch, unlike `hashValue`.
        let hue = Double(album.id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360
        return ZStack(alignment: .bottomLeading) {
            Color(hue: hue, saturation: 0.14, brightness: 0.34)
            LinearGradient(colors: [.white.opacity(0.08), .clear, .black.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 3) {
                Text(album.title)
                    .font(.system(size: side * 0.065, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(3)
                Text(album.artist)
                    .font(.system(size: side * 0.048, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            .padding(side * 0.07)
        }
    }
}

/// The record behind the front sleeve: black vinyl with a few grooves catching the light, and the cover on its label.
private struct CabinetRecord: View {
    let cover: NSImage?
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Color(white: 0.06))
            ForEach(0 ..< 5) { ring in
                Circle()
                    .strokeBorder(.white.opacity(ring % 2 == 0 ? 0.05 : 0.025), lineWidth: 0.6)
                    .padding(size * (0.06 + 0.055 * Double(ring)))
            }
            Circle()
                .fill(AngularGradient(colors: [.white.opacity(0), .white.opacity(0.09), .white.opacity(0), .white.opacity(0.07), .white.opacity(0)],
                                      center: .center))
            Group {
                if let cover {
                    Image(nsImage: cover).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color(white: 0.3)
                }
            }
            .frame(width: size * 0.36, height: size * 0.36)
            .clipShape(Circle())
            Circle().fill(Color(white: 0.02)).frame(width: size * 0.025, height: size * 0.025)
        }
        .frame(width: size, height: size)
    }
}

// MARK: Input

/// Takes the pointer over the sleeves: a drag riffles through them and a click picks one, a two-finger scroll riffles
/// with the flow's own coast, a notch of a mouse wheel steps one album, and a right-click opens a sleeve's menu. Its
/// screen paces the flow's frames.
private struct CabinetInput: NSViewRepresentable {
    let model: AlbumCabinetModel
    let layout: CabinetLayout

    func makeNSView(context _: Context) -> CabinetInputView {
        let view = CabinetInputView()
        view.model = model
        view.layout = layout
        model.flow.host = view
        return view
    }

    func updateNSView(_ view: CabinetInputView, context _: Context) {
        view.model = model
        view.layout = layout
        if model.flow.host !== view { model.flow.host = view }
    }
}

final class CabinetInputView: NSView {
    fileprivate var model: AlbumCabinetModel?
    fileprivate var layout = CabinetLayout(width: AlbumCabinetPanel.glass.width)

    /// A press that moves less than this many points is a click.
    static let clickSlop: CGFloat = 10

    private var pressed: CGPoint?
    private var dragging = false
    private var lastX: CGFloat = 0
    /// The axis that a scroll from the trackpad riffles along, picked by its first movement.
    private var scrollAxis: Bool?
    private var scrolling = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    private var flow: CabinetFlow? { model?.flow }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private func log(_ text: String) { model?.log(text) }

    override func mouseDown(with event: NSEvent) {
        guard let flow, flow.count > 0 else { return }
        let p = point(event)
        pressed = p
        dragging = false
        lastX = p.x
        flow.touchDown(at: event.timestamp, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let flow, let pressed else { return }
        let p = point(event)
        if !dragging {
            guard hypot(p.x - pressed.x, p.y - pressed.y) >= Self.clickSlop else { return }
            dragging = true
            // The first points aren't applied, so the flow doesn't jump, but they count for the speed.
            flow.start(after: Double(p.x - pressed.x), at: event.timestamp)
            lastX = p.x
            log("albums: drag riffles")
            return
        }
        // The sleeves follow the pointer: moving it left brings the next albums to the front.
        flow.drag(-Double(p.x - lastX), at: event.timestamp)
        lastX = p.x
    }

    override func mouseUp(with event: NSEvent) {
        guard let flow, let pressed else { return }
        self.pressed = nil
        if dragging {
            dragging = false
            flow.release(at: event.timestamp)
            log("albums: drag let go at album \(flow.front + 1)")
            return
        }
        click(at: pressed, flow: flow)
    }

    /// A click on the front sleeve plays its album, and a click on another sleeve brings it to the front. A click that
    /// caught the flow while it coasted only stops it.
    private func click(at point: CGPoint, flow: CabinetFlow) {
        guard let model, !flow.caught, let index = layout.sleeve(at: point, pos: flow.pos, count: flow.count) else { return flow.settle() }
        if index != flow.front {
            log("albums: click brings album \(index + 1) to the front")
            return flow.goTo(index)
        }
        flow.settle()
        if abs(flow.pos - Double(index)) < 0.12 { model.playFront() }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let model, let flow, flow.count > 0 else { return }
        flow.settle()
        guard let index = layout.sleeve(at: point(event), pos: flow.pos, count: flow.count) else { return }
        if index != flow.front { flow.goTo(index) }
        model.menu(for: index, event: event, in: self)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let flow, flow.count > 0 else { return }
        // The system's momentum after the fingers lift is left out: the flow coasts with its own, which ends on a sleeve.
        guard event.momentumPhase.isEmpty else { return }
        guard event.hasPreciseScrollingDeltas else { return wheel(event, flow: flow) }
        let phase = event.phase
        if Self.logScroll { log("albums: scroll \(Self.name(phase)) \(String(format: "%.1f %.1f", event.scrollingDeltaX, event.scrollingDeltaY))") }
        // Mice smoothed by apps like Mos or Logi Options+ send precise deltas without phases: their notches are added up.
        guard !phase.isEmpty else { return smooth(event) }
        if phase.contains(.mayBegin) {
            // Fingers resting on the trackpad catch the flow, as a finger on the iPhone's sleeves does.
            flow.touchDown(at: event.timestamp, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
            scrolling = false
            scrollAxis = nil
            return
        }
        if phase.contains(.began) {
            if flow.motion.mode != .drag {
                flow.touchDown(at: event.timestamp, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
            }
            scrolling = true
            scrollAxis = nil
        }
        if phase.contains(.changed) || phase.contains(.began) {
            if !scrolling {
                scrolling = true
                if flow.motion.mode != .drag {
                    flow.touchDown(at: event.timestamp, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
                }
            }
            // The sleeves follow the fingers whichever way the system scrolls: fingers moving left or up bring the
            // next albums to the front, as with natural scrolling.
            let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
            let x = event.scrollingDeltaX * sign, y = event.scrollingDeltaY * sign
            if scrollAxis == nil, abs(x) + abs(y) > 0 { scrollAxis = abs(x) >= abs(y) }
            guard let horizontal = scrollAxis else { return }
            flow.drag(-Double(horizontal ? x : y), at: event.timestamp)
            return
        }
        if phase.contains(.ended) {
            scrolling = false
            scrollAxis = nil
            flow.release(at: event.timestamp)
            log("albums: scroll let go at album \(flow.front + 1)")
            return
        }
        if phase.contains(.cancelled) {
            scrolling = false
            scrollAxis = nil
            flow.settle()
        }
    }

    /// The points that a smoothed wheel scrolls for one notch, more or less, and the time after which a new roll starts.
    private var smoothed: Double = 0
    private var smoothedAt: TimeInterval = 0

    /// A smoothed wheel steps one album for each notch's worth of points, in the direction of a plain wheel.
    private func smooth(_ event: NSEvent) {
        let delta = Double(event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX)
        if event.timestamp - smoothedAt > 0.35 || (smoothed != 0 && (smoothed < 0) != (delta < 0)) { smoothed = 0 }
        smoothedAt = event.timestamp
        smoothed += delta
        let notch = 30.0
        guard abs(smoothed) >= notch else { return }
        let notches = min(Int(abs(smoothed) / notch), 4)
        smoothed -= Double(notches) * notch * (smoothed < 0 ? -1 : 1)
        model?.step(delta < 0 ? notches : -notches)
    }

    /// A mouse wheel steps one album for each notch, the way the system scrolls: rolled down, the next albums come.
    private func wheel(_ event: NSEvent, flow _: CabinetFlow) {
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard delta != 0 else { return }
        let notches = max(1, min(Int(abs(delta).rounded()), 4))
        model?.step(delta < 0 ? notches : -notches)
    }

    /// `--log-scroll` logs each scroll over the albums with its phase.
    private static let logScroll = TestFlags.has("--log-scroll")

    private static func name(_ phase: NSEvent.Phase) -> String {
        [(NSEvent.Phase.mayBegin, "mayBegin"), (.began, "began"), (.changed, "changed"), (.stationary, "stationary"), (.ended, "ended"),
         (.cancelled, "cancelled")].filter { phase.contains($0.0) }.map(\.1).joined(separator: ",")
    }
}

// MARK: Renders

/// `--render DIR --render-only albums`: the panel with made-up albums, at rest, in the middle of a riffle, at the last
/// album, without covers, and empty, in light and dark.
@MainActor func renderAlbumPreviews(to dir: String) {
    let names = [("Low Tide Radio", "Mira Vale"), ("Northern Lines", "The Field Notes"), ("Salt and Copper", "Ana Ruiz"),
                 ("Paper Lanterns", "Mira Vale"), ("Quiet Machines", "Odd Harbour"), ("Golden Hour", "Lune"), ("Static Bloom", "Kite Theory"),
                 ("Harbour Lights", "June Avery"), ("Glass Weather", "Polar Arcade"), ("Velvet Static", "Sundial"), ("Slow Rivers", "Elm & Ash"),
                 ("Midnight Ferry", "The Lanterns"), ("Second Spring", "Cora Bell"), ("Open Water", "Tall Pines"), ("Dust and Gold", "Rue Marlow"),
                 ("Afterglow", "Night Swim"), ("Blue Hours", "Mira Vale"), ("Wild Orchard", "Fennel"), ("City of Bells", "Atlas Choir"),
                 ("Little Comets", "Pip Harlow"), ("Far Shore", "The Coastals"), ("Echo Park", "Vera Lind"), ("Long Way Home", "Ivy Lane"),
                 ("Field Recordings", "Folder of loose songs")]
    let albums = names.enumerated().map { i, pair in
        let songs = (1 ... 10).map { MacAlbum.Song(url: URL(fileURLWithPath: "/music/\(pair.1)/\(pair.0)/\($0).m4a"), title: "Song \($0)", track: $0, disc: 1, duration: 200) }
        return MacAlbum(id: MacAlbum.id(artist: pair.1, album: pair.0), title: pair.0, artist: pair.1, songs: songs, untagged: i == names.count - 1,
                        added: Date())
    }
    // Invented covers: two tones in a soft gradient with a shape, in muted colours that differ from album to album.
    func cover(_ i: Int) -> NSImage? {
        let hues = [0.58, 0.07, 0.95, 0.33, 0.12, 0.66, 0.5, 0.02, 0.75, 0.16, 0.45, 0.88]
        let hue = hues[i % hues.count]
        let view = ZStack {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.62), Color(hue: (hue + 0.05).truncatingRemainder(dividingBy: 1), saturation: 0.55, brightness: 0.28)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(hue: (hue + 0.5).truncatingRemainder(dividingBy: 1), saturation: 0.35, brightness: 0.9).opacity(0.75)).frame(width: 90 + CGFloat(i % 4) * 20)
                .offset(x: CGFloat(i % 3 - 1) * 60, y: CGFloat(i % 2 == 0 ? -40 : 50))
            VStack(alignment: .leading, spacing: 2) {
                Text(names[i].1.uppercased()).font(.system(size: 13, weight: .bold)).kerning(3)
                Text(names[i].0).font(.system(size: 22, weight: .semibold).italic())
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(18)
        }
        .frame(width: 300, height: 300)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.nsImage
    }
    let states: [(String, Double?, Bool, AlbumCabinetModel.Status)] = [
        ("rest", 6, true, .ready), ("riffle", 9.45, true, .ready), ("start", 0, true, .ready), ("end", Double(names.count - 1), true, .ready),
        ("nocovers", 4, false, .ready), ("nofolders", nil, false, .noFolders), ("nosongs", nil, false, .noSongs),
    ]
    let only = TestFlags.value("--render-only")
    for (name, position, covered, status) in states {
        for scheme in [ColorScheme.light, .dark] {
            let file = "albums-\(name)-\(scheme == .dark ? "dark" : "light")"
            if let only, !file.contains(only) { continue }
            let model = AlbumCabinetModel()
            model.preview(albums: status == .ready ? albums : [], status: status)
            if covered { for (i, album) in albums.enumerated() where i != 13 { if let image = cover(i) { model.covers.set(image, for: album.id) } } }
            if let position { model.flow.stand(at: position) }
            let view = AlbumCabinetView(model: model)
                .padding(24)
                .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.9))
                .environment(\.colorScheme, scheme)
                .environment(\.renderingPreview, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(file).png"))
            }
        }
    }
}

extension AlbumCabinetModel {
    /// Albums for renders, without reading the folders.
    func preview(albums: [MacAlbum], status: Status) {
        apply(albums, pending: 0, noFolders: status == .noFolders)
    }
}
