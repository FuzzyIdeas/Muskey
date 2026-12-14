import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Models")

/// Core ML runs the stems, notes and lyrics timing models on the GPU, which iOS refuses to an app in the background
/// unless a continued processing task was granted it: a prediction there throws ("Unable to compute the prediction using
/// a neural network model"). The loops that run these models then run the window again on the CPU and stay there, and
/// go back to the GPU once `gpuReturns` moves, which the iOS app counts each time it comes back to the front. The Mac
/// never moves the count, so a Mac loop that had to move to the CPU stays there.
enum ModelCompute {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var returns = 0
    private nonisolated(unsafe) static var moves = 0
    private nonisolated(unsafe) static var refuses: @Sendable () -> Bool = { false }

    /// Grows each time the GPU can be used again after the app was in the background without it.
    static var gpuReturns: Int { lock.withLock { returns } }
    static func gpuReturned() { lock.withLock { returns += 1 } }

    /// The windows that moved to the CPU after the GPU refused them, since launch.
    static var cpuMoves: Int { lock.withLock { moves } }

    /// Makes predictions on the GPU throw while `refuses` says so, the way iOS refuses them, for tests in the
    /// Simulator, whose Core ML never uses the GPU.
    static func simulateRefusal(_ refuses: @escaping @Sendable () -> Bool) { lock.withLock { self.refuses = refuses } }

    struct Refused: LocalizedError {
        var errorDescription: String? { "The GPU isn't allowed in the background" }
    }

    /// Called before each prediction of a model that was loaded for the GPU.
    static func checkGPU() throws {
        if lock.withLock({ refuses })() { throw Refused() }
    }

    private nonisolated(unsafe) static var holding = false

    /// The notes and lyrics timing windows wait: the iOS app is in the background without a task that keeps its work
    /// going, where iOS suspends it soon, or ends it for the processor time while a song keeps it running. The Mac never
    /// holds them.
    static var held: Bool { lock.withLock { holding } }
    static func hold(_ value: Bool) { lock.withLock { holding = value } }

    /// Blocks the thread while the windows are held, a quarter of a second at a time.
    static func waitWhileHeld(stop: () -> Bool = { false }) {
        while held, !stop(), !Task.isCancelled {
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    /// Logs a window that moves to the CPU, with the error that the GPU gave.
    static func movedToCPU(_ what: String, after error: Error) {
        lock.withLock { moves += 1 }
        log.notice("\(what, privacy: .public): on the CPU after \(String(describing: error), privacy: .public)")
    }
}
