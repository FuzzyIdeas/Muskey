import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "PhonePipe")

/// A named pipe that Muskey Player writes the sound of its songs into, for a phone that listens in place of the Mac. It is
/// open for writing here too, so it stays open while Muskey Player starts and quits.
final class PhonePipe {
    let path: String
    private let source: DispatchSourceRead
    private let count = OSAllocatedUnfairLock(initialState: 0)
    /// Bytes that came through so far.
    var received: Int { count.withLock { $0 } }

    /// `onData` gets the samples as they come, on a queue of the pipe. Nil when the pipe can't be made.
    init?(onData: @escaping (Data) -> Void) {
        let path = FileManager.default.temporaryDirectory.appending(path: "muskey-phone-\(getpid())-\(UUID().uuidString.prefix(8))").path
        guard mkfifo(path, 0o600) == 0 else {
            log.error("no pipe for the phone's sound (\(errno))")
            return nil
        }
        let file = Darwin.open(path, O_RDWR | O_NONBLOCK)
        guard file >= 0 else {
            log.error("the pipe for the phone's sound can't be opened (\(errno))")
            unlink(path)
            return nil
        }
        self.path = path
        let source = DispatchSource.makeReadSource(fileDescriptor: file, queue: DispatchQueue(label: "muskey.phone.pipe", qos: .userInteractive))
        source.setEventHandler { [count] in
            var bytes = [UInt8](repeating: 0, count: 65536)
            let n = read(file, &bytes, bytes.count)
            guard n > 0 else { return }
            count.withLock { $0 += n }
            onData(Data(bytes[..<n]))
        }
        source.setCancelHandler {
            close(file)
            unlink(path)
        }
        source.resume()
        self.source = source
    }

    deinit { source.cancel() }
}
