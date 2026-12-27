import AppKit
import SwiftUI

/// The library: the vinyl cabinet in a normal window with the glass of the HUD, listed in ⌘Tab and Mission Control.
/// Opening Muskey from the Dock, Spotlight or Finder opens it. The HUD sits along its bottom while it shows there, and
/// a drag takes the HUD out to float over other apps, as the hotkey shows it over the app in front.
final class LibraryWindow: NSWindow {
    /// The space between the edges of the window and the vinyl cabinet or the HUD.
    static let inset: CGFloat = 12
    static var width: CGFloat { AlbumsGlass.width + inset * 2 }
    /// The vinyl cabinet, without the HUD.
    static var shelfHeight: CGFloat { AlbumsGlass.height }

    /// The name that the window's place on the screen is saved under.
    static let frameName = "MuskeyLibrary"
    /// The radius that macOS gives the corners of a titled window, which the glass of the library takes.
    private(set) static var corner: CGFloat = 16

    /// ⌘M, the yellow button and Window > Minimize fold the library into the mini player instead of the Dock.
    var onMinimize: () -> Void = {}
    /// The height of the HUD's glass under the vinyl cabinet, which the window reaches down to, or nil without the HUD.
    private(set) var hudHeight: CGFloat?
    /// The top edge of the HUD's glass in the library, in screen points: right under the vinyl cabinet.
    var hudTop: CGFloat { frame.maxY - Self.shelfHeight }

    init(content: some View) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.shelfHeight),
                   styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "Library"
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        if let radius = systemCornerRadius() { Self.corner = radius }
        let hosting = FirstClickHostingView(rootView: content)
        // The window's height comes from `fitHUD` alone. The hosting view's minimum counts the title bar on top of the
        // vinyl cabinet, so AppKit made the window 32 points taller right after an animation to the cabinet's height,
        // which showed as a bounce at the end of the shrink when the HUD left the library.
        hosting.sizingOptions = []
        contentView = hosting
        center()
        setFrameAutosaveName(Self.frameName)
        // The saved frame can be from a window with or without the HUD: the top edge stays, and the height starts
        // without it.
        var frame = frame
        frame.origin.y = frame.maxY - Self.shelfHeight
        frame.size = CGSize(width: Self.width, height: Self.shelfHeight)
        setFrame(frame, display: false)
        // AppKit lays the traffic lights out again when the window resizes or changes its key state.
        for name in [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                     NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification]
        {
            NotificationCenter.default.addObserver(self, selector: #selector(placeTrafficLights), name: name, object: self)
        }
        placeTrafficLights()
    }

    /// The middle of the tabs, from the top of the window, where the traffic lights line up with them.
    static let titleRowMiddle: CGFloat = 19.5
    /// The space between the window's left edge and its traffic lights, which the buttons of the title row keep from
    /// the right edge.
    private(set) static var trafficLightsLeading: CGFloat = 9
    /// Where the last of the traffic lights ends, which the tabs start after.
    private(set) static var trafficLightsEnd: CGFloat = 69

    /// The traffic lights move down to the middle of the tabs. A toolbar would make the title row that tall, but it
    /// takes the clicks on the tabs under it once the window is key.
    @objc private func placeTrafficLights() {
        if let close = standardWindowButton(.closeButton), close.frame.minX > 0 { Self.trafficLightsLeading = close.frame.minX }
        if let zoom = standardWindowButton(.zoomButton), zoom.frame.minX > 0 { Self.trafficLightsEnd = zoom.frame.maxX }
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = standardWindowButton(kind), let row = button.superview else { continue }
            let middle = row.isFlipped ? Self.titleRowMiddle : row.bounds.height - Self.titleRowMiddle
            let y = (middle - button.frame.height / 2).rounded()
            if button.frame.origin.y != y { button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: y)) }
        }
    }

    /// AppKit has no public way to read a window's corner radius. Its own answer is read when it has one, and the
    /// radius of a titled window without a toolbar in macOS 26 and 27 stays otherwise.
    private func systemCornerRadius() -> CGFloat? {
        let selector = Selector(("_cornerRadius"))
        guard responds(to: selector), let method = method(for: selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> CGFloat
        let radius = unsafeBitCast(method, to: Getter.self)(self, selector)
        return radius > 0 && radius < 40 ? radius : nil
    }

    override func performMiniaturize(_: Any?) { onMinimize() }
    override func miniaturize(_: Any?) { onMinimize() }

    /// Reaches down to the bottom of the HUD's glass, `height` tall, or up to the vinyl cabinet without the HUD, under
    /// a top edge that stays where it is. The glass grows down from its top, and the window with it.
    /// `smooth` animates without holding up the events, for a drag of the HUD that runs.
    func fitHUD(_ height: CGFloat?, animated: Bool, smooth: Bool = false) {
        let height = height.map { $0.rounded() }
        guard height != hudHeight else { return }
        hudHeight = height
        let total = Self.shelfHeight + (height.map { $0 + Self.inset } ?? 0)
        var target = frame
        target.origin.y = frame.maxY - total
        target.size.height = total
        // A glass that grows, as with the lyrics or the stems, lifts the window as far as the top of the screen to keep
        // its bottom on the screen.
        if let visible = screen?.visibleFrame, target.minY < visible.minY {
            target.origin.y = min(visible.minY, visible.maxY - total)
        }
        let animate = animated && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard smooth, animate else { return setFrame(target, display: true, animate: animate) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().setFrame(target, display: true)
        }
    }
}

/// What the library window shows: the vinyl cabinet with the ways to open a song in its title row. The HUD floats over
/// the room along the bottom, in a window of its own.
struct LibraryWindowView: View {
    @ObservedObject var model: HUDModel
    @Environment(\.colorScheme) private var colorScheme

    private var actions: [CabinetAction] {
        [
            CabinetAction(symbol: "magnifyingglass", label: "Jump to", key: "J", action: model.onJump),
            CabinetAction(symbol: "waveform", label: "Live system sound", key: model.hotkeySymbols.isEmpty ? nil : model.hotkeySymbols, action: model.onListen),
            CabinetAction(symbol: "doc", label: "Open File", key: "⌘O", action: model.onOpenFile),
            CabinetAction(symbol: "link", label: "Open URL", key: "⌘U", action: model.onOpenLocation),
            CabinetAction(symbol: "mic", label: "Microphone", key: model.micHotkey.isEmpty ? nil : model.micHotkey, action: model.onMic),
        ]
    }

    var body: some View {
        let palette = Palette.of(colorScheme)
        AlbumCabinetView(model: model.library, recentsCount: model.recents.count, clearRecents: model.onRecentsClear, window: actions) {
            RecentsView(songs: model.recents, selection: model.recentsSelection, palette: palette, play: model.onLibraryRecentPlay,
                        add: model.onRecentAdd, remove: model.onRecentRemove, clear: model.onRecentsClear, close: model.onLibraryClose,
                        showsHeader: false, editTags: model.onRecentEditTags)
        }
        .environment(\.libraryCorner, max(0, LibraryWindow.corner - LibraryWindow.inset))
        .padding(.horizontal, LibraryWindow.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) {
            if model.dockZone {
                DockZone(palette: palette)
                    .padding(.top, LibraryWindow.shelfHeight)
                    .padding([.horizontal, .bottom], LibraryWindow.inset)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .modifier(HUDBackground(tint: .current, scheme: colorScheme, shadow: false, corner: LibraryWindow.corner))
        .ignoresSafeArea()
    }
}

/// The place of the HUD in the library, lit while a drag of the HUD would put it there: a dashed outline with the
/// glass's corners and a faint fill.
struct DockZone: View {
    let palette: Palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        shape
            .fill(palette.ink.opacity(0.06))
            .overlay(shape.strokeBorder(palette.ink.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])))
            .allowsHitTesting(false)
    }
}

/// Muskey shows in the Dock while a window of its own is open, like the library, Settings or the notes window, and
/// while Muskey Player has a song, playing or paused. It is a menu bar app otherwise.
@MainActor enum DockIcon {
    static var playerHasSong: () -> Bool = { false }

    /// Called when a window opens or closes and when Muskey Player gets or loses its song. `closing` is a window that
    /// is still visible while it closes.
    static func refresh(closing: NSWindow? = nil) {
        let windows = NSApp.windows.contains { $0 !== closing && $0.isVisible && $0.styleMask.contains(.titled) }
        let policy: NSApplication.ActivationPolicy = windows || playerHasSong() ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
}
