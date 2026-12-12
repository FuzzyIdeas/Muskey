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
        // A toolbar of the compact kind gives the title row the height of the tabs, which keeps the traffic lights level
        // with them.
        let toolbar = NSToolbar(identifier: "Library")
        toolbar.showsBaselineSeparator = false
        self.toolbar = toolbar
        toolbarStyle = .unifiedCompact
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        contentView = FirstClickHostingView(rootView: content)
        center()
        setFrameAutosaveName("MuskeyLibrary")
        // The saved frame can be from a window with or without the HUD: the top edge stays, and the height starts
        // without it.
        var frame = frame
        frame.origin.y = frame.maxY - Self.shelfHeight
        frame.size = CGSize(width: Self.width, height: Self.shelfHeight)
        setFrame(frame, display: false)
    }

    override func performMiniaturize(_: Any?) { onMinimize() }
    override func miniaturize(_: Any?) { onMinimize() }

    /// Reaches down to the bottom of the HUD's glass, `height` tall, or up to the vinyl cabinet without the HUD, under
    /// a top edge that stays where it is. The glass grows down from its top, and the window with it.
    func fitHUD(_ height: CGFloat?, animated: Bool) {
        let height = height.map { $0.rounded() }
        guard height != hudHeight else { return }
        hudHeight = height
        let total = Self.shelfHeight + (height.map { $0 + Self.inset } ?? 0)
        var target = frame
        target.origin.y = frame.maxY - total
        target.size.height = total
        setFrame(target, display: true, animate: animated && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}

/// What the library window shows: the vinyl cabinet with the ways to open a song in its title row. The HUD floats over
/// the room along the bottom, in a window of its own.
struct LibraryWindowView: View {
    @ObservedObject var model: HUDModel
    @Environment(\.colorScheme) private var colorScheme

    private var actions: [CabinetAction] {
        [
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
                        showsHeader: false)
        }
        .padding(.horizontal, LibraryWindow.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .modifier(HUDBackground(tint: .current, scheme: colorScheme))
        .ignoresSafeArea()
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
