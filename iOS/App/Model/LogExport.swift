import Foundation
import OSLog

/// The app's recent log lines, written to Caches/muskey-log.txt, where a Mac with the developer tools can copy them from
/// the iPhone without a cable. The system keeps the lines of the running app only while it runs.
enum LogExport {
    static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("muskey-log.txt")
    }

    private static let queue = DispatchQueue(label: "muskey.log-export", qos: .utility)
    nonisolated(unsafe) private static var pending = false

    /// Writes the last half hour of lines a moment from now, so lines that other queues log right after this call are in
    /// the file too. Calls that come before the write are folded into it.
    static func write(after delay: TimeInterval = 1.5) {
        queue.async {
            guard !pending else { return }
            pending = true
            queue.asyncAfter(deadline: .now() + delay) {
                pending = false
                export()
            }
        }
    }

    private static func export() {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return }
        let since = store.position(date: Date().addingTimeInterval(-30 * 60))
        let predicate = NSPredicate(format: "subsystem == %@", "com.lowtechguys.Muskey")
        guard let entries = try? store.getEntries(at: since, matching: predicate) else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        var text = ""
        for case let entry as OSLogEntryLog in entries {
            text += "\(formatter.string(from: entry.date)) [\(entry.category)] \(entry.composedMessage)\n"
        }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
