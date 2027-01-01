import AppKit
import os
import Sparkle

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Updates", category: "Updates")

/// Installs an update that Install silently has already downloaded, while the screens sleep.
///
/// Sparkle installs a silent update when the app quits, and a menu bar app rarely quits. Restarting or
/// shutting down the Mac doesn't install it either, because macOS quits Sparkle's installer too. So the app
/// quits while nobody is looking, Sparkle replaces it, and a detached shell command opens the new version.
///
/// The app doesn't take the install over with `immediateInstallationBlock`: Sparkle keeps its update session
/// open for as long as an app holds that block, and Check for Updates does nothing meanwhile.
@MainActor
final class StagedUpdate: NSObject {
    static let shared = StagedUpdate()

    /// What the app is doing that a restart would interrupt, or nil.
    var busy: () -> String? = { nil }
    /// Runs right before the app quits for an update.
    var willQuit: () -> Void = {}

    /// Whether this launch follows a silent update, so an app that opens a window when it's launched can skip it.
    /// The record is removed on the first read, which has to happen during the launch.
    static let reopened: Bool = {
        defer { UserDefaults.standard.removeObject(forKey: quitDateKey) }
        guard let quit = UserDefaults.standard.object(forKey: quitDateKey) as? Date else { return false }
        return (0 ..< 120).contains(Date().timeIntervalSince(quit))
    }()

    /// Called from `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)`, which then returns false.
    func staged(_ item: SUAppcastItem, updater: SPUUpdater) {
        #if DEBUG
            // A Debug build is newer than the release that it would turn into.
            guard ProcessInfo.processInfo.environment["INSTALL_STAGED_UPDATES"] == "1" else { return }
        #endif
        version = item.versionString
        self.updater = updater
        log.info("\(item.versionString, privacy: .public) is downloaded, it installs when the screens sleep or the app quits")

        let center = NSWorkspace.shared.notificationCenter
        center.removeObserver(self)
        center.addObserver(self, selector: #selector(screensSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        if screensAsleep {
            screensSlept()
        }
    }

    /// The last version the app quit for. An update that didn't install isn't tried at every sleep of the screens.
    private static let triedKey = "stagedUpdateTried"
    private static let quitDateKey = "stagedUpdateQuitDate"
    private static let settleDelay: TimeInterval = 10

    private var version: String?
    private weak var updater: SPUUpdater?
    private var pending: DispatchWorkItem?

    private var screensAsleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }

    private var hold: String? {
        guard let version, let updater else { return "no update is downloaded" }
        if !updater.automaticallyChecksForUpdates || !updater.automaticallyDownloadsUpdates { return "updates aren't set to install silently" }
        if UserDefaults.standard.string(forKey: Self.triedKey) == version { return "the last try didn't install it" }
        if !screensAsleep { return "the screens are awake" }
        if NSApp.modalWindow != nil || NSApp.windows.contains(where: Self.isInUse) { return "a window is open" }
        return busy()
    }

    private static func isInUse(_ window: NSWindow) -> Bool {
        (window.isVisible || window.isMiniaturized) && window.styleMask.contains(.titled) && !window.styleMask.contains(.nonactivatingPanel)
    }

    /// Opens the app again once this process is gone and the bundle holds another version. Both waits end after
    /// 30 s: a quit that didn't happen needs no launch, and a failed install must not keep the app closed.
    private static func scheduleRelaunch() -> Bool {
        let script = """
        n=0
        while /bin/kill -0 "$1" 2>/dev/null; do n=$((n+1)); [ $n -ge 300 ] && exit 0; /bin/sleep 0.1; done
        n=0
        until v=$(/usr/bin/plutil -extract CFBundleVersion raw "$2/Contents/Info.plist" 2>/dev/null) && [ "$v" != "$3" ]; do
            n=$((n+1)); [ $n -ge 300 ] && break; /bin/sleep 0.1
        done
        /bin/sleep 0.5
        n=0
        until /usr/bin/open -g "$2"; do n=$((n+1)); [ $n -ge 5 ] && break; /bin/sleep 2; done
        """
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            "-c", script, "relaunch",
            "\(ProcessInfo.processInfo.processIdentifier)",
            Bundle.main.bundlePath,
            Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
        ]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            return true
        } catch {
            log.error("Can't start the relaunch command: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// The delay counts uptime. On a Mac that sleeps with its screens it ends after the wake, where the screens
    /// read awake and nothing happens.
    @objc private func screensSlept() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.installIfQuiet() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    private func installIfQuiet() {
        pending = nil
        if let hold {
            log.info("\(self.version ?? "No update", privacy: .public) waits for the next sleep of the screens: \(hold, privacy: .public)")
            return
        }
        guard Self.scheduleRelaunch() else { return }
        log.info("Quitting while the screens sleep to install \(self.version ?? "", privacy: .public)")
        UserDefaults.standard.set(version, forKey: Self.triedKey)
        UserDefaults.standard.set(Date(), forKey: Self.quitDateKey)
        willQuit()
        NSApp.terminate(nil)
    }
}
