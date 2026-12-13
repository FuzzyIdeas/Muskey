import Darwin
import Foundation

extension Process {
    /// The status of a program that ended without Foundation reporting how it ended.
    static let unknownExit: Int32 = -2

    /// Waits for the program to end, and gives its exit status, or `unknownExit`.
    ///
    /// `waitUntilExit()` can wait forever for a program that already ended: Foundation sometimes misses the exit of
    /// one of several programs that end at about the same time, and `isRunning` then stays true. An album add waited
    /// on two yt-dlp runs that had finished their downloads, with the threads parked in `waitUntilExit()` and no
    /// process left. This checks `isRunning` every 50 ms, and once `grace` seconds have passed it also asks the
    /// system about the process: a process that nobody collected yet is collected here for its real status, and one
    /// that is gone gives `unknownExit`. After `seconds` the program is ended and the wait gives up.
    func waitForExit(grace: Double = 2, seconds: Double = 30) -> Int32 {
        let started = Date()
        let pid = processIdentifier
        while true {
            if !isRunning { return terminationStatus }
            let waited = Date().timeIntervalSince(started)
            if waited >= grace, pid > 0 {
                var status: Int32 = 0
                let collected = waitpid(pid, &status, WNOHANG)
                if collected == pid {
                    // The low 7 bits are the signal that ended it, and 0 means that it exited with the code above them.
                    let signal = status & 0x7F
                    return signal == 0 ? (status >> 8) & 0xFF : signal
                }
                if collected == -1, errno == ECHILD { return Self.unknownExit }
            }
            if waited >= seconds {
                if isRunning { terminate() }
                return Self.unknownExit
            }
            usleep(50000)
        }
    }
}
