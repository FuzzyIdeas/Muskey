import Darwin
import os
import QuartzCore
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "FlowMeter")

/// With `--flow-meter`, the vinyl cabinet measures its motion: the frames of its display link, the frames that came late
/// because the main thread was busy, and the main thread's CPU time for each frame. Each measured part is a line in the
/// log and in `Library/Caches/flow-meter.txt`, which is emptied at launch.
///
/// A file named `flow-meter-on` in `Library/Caches` turns the meter on as well, so a device that a person opens the app
/// on by hand can be measured: the file is copied into the app's container and the results copied back, both with
/// `devicectl`, and the app is never launched by a tool.
///
/// With mocks, `--flow-sweep` drags through the flow without a finger, about two seconds after it shows: slowly down,
/// faster back up, then a flick, each one measured on its own, so a build can be compared with another one.
@MainActor enum SleeveFlowMeter {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--flow-meter") || {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return false }
        return FileManager.default.fileExists(atPath: caches.appendingPathComponent("flow-meter-on").path)
    }()
    static let sweeps = SongsTestProbe.enabled && ProcessInfo.processInfo.arguments.contains("--flow-sweep")
    /// With mocks, `--flow-near=N` sets how far from the front SwiftUI draws the sleeves, for comparing the two renderers.
    static let near: Double? = SongsTestProbe.enabled
        ? ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--flow-near=") }.flatMap { Double($0.dropFirst(12)) } : nil
    /// With mocks, `--flow-bare` leaves the stacks out, for the frame rate of everything else.
    static let bare = SongsTestProbe.enabled && ProcessInfo.processInfo.arguments.contains("--flow-bare")
    /// The sleeves that the stage drew in its last frame, counting each copy under a blur.
    static var drawn = 0
    static func add(_ sleeves: Int) { if enabled { drawn += sleeves } }
    /// The sleeves that Core Animation drew in its last frame.
    static var layered = 0

    private struct Part {
        let label: String
        let start: CFTimeInterval
        let cpu: Double
        var frames = 0
        var late = 0
        var worst: CFTimeInterval = 0
        var last: CFTimeInterval = 0
        var mostDrawn = 0
    }

    private static var part: Part?
    private static let file: URL? = {
        guard enabled, let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let url = caches.appendingPathComponent("flow-meter.txt")
        try? Data().write(to: url)
        return url
    }()

    /// A part of the motion starts: the frames from now on count toward `label`.
    static func begin(_ label: String) {
        guard enabled else { return }
        finish()
        part = Part(label: label, start: CACurrentMediaTime(), cpu: mainCPU())
    }

    /// A frame of the flow's display link.
    static func frame(_ link: CADisplayLink) {
        guard enabled else { return }
        if part == nil { begin("motion") }
        guard var p = part else { return }
        let now = link.timestamp
        let expected = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
        if p.last > 0 {
            let gap = now - p.last
            p.worst = max(p.worst, gap)
            if gap > expected * 1.5 { p.late += 1 }
        }
        p.last = now
        p.frames += 1
        p.mostDrawn = max(p.mostDrawn, drawn + layered)
        part = p
    }

    /// The display link stopped, or the sweep moves on to its next part.
    static func finish() {
        guard enabled, let p = part else { return }
        part = nil
        guard p.frames > 1 else { return }
        let seconds = max(p.last - p.start, 0.001)
        let cpu = (mainCPU() - p.cpu) * 1000
        let line = String(format: "part=%@ frames=%d seconds=%.2f rate=%.0f late=%d worst=%.1fms cpu=%.0fms cpuPerFrame=%.2fms busy=%.0f%% drawn=%d",
                          p.label, p.frames, seconds, Double(p.frames) / seconds, p.late, p.worst * 1000, cpu,
                          cpu / Double(p.frames), cpu / (seconds * 10), p.mostDrawn)
        log.notice("\(line, privacy: .public)")
        FileHandle.standardError.write(Data((line + "\n").utf8))
        guard let file, let handle = try? FileHandle(forWritingTo: file) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    /// The main thread's CPU time so far, in seconds.
    private static func mainCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1e6
            + Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1e6
    }

    // MARK: Sweep

    /// What the sweep's finger does, in the flow's coordinates along it: touches down at a point, moves to another, lifts.
    struct Hands {
        let down: (CGFloat) -> Void
        let move: (CGFloat) -> Void
        let up: () -> Void
    }

    /// The parts of a sweep: from a share of the flow's length to another, over some seconds, then a rest.
    private static let strokes: [(label: String, from: CGFloat, to: CGFloat, seconds: Double, rest: Double)] = [
        ("slow-down", 0.3, 0.7, 2.5, 0.6),
        ("medium-up", 0.75, 0.25, 0.8, 1.2),
        ("flick-down", 0.2, 0.85, 0.25, 2.5),
        ("slow-up", 0.7, 0.35, 2.0, 0.8),
    ]

    private static var timer: Timer?

    /// Runs the strokes one after the other on a flow `length` points long, then logs that it is done.
    static func sweep(length: CGFloat, hands: Hands) {
        guard sweeps, timer == nil else { return }
        var stroke = 0
        var started: CFTimeInterval = 0
        var phase = 0 // 0 waiting to start, 1 moving, 2 resting
        var wait = CACurrentMediaTime() + 2
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                guard stroke < strokes.count else {
                    finish()
                    log.notice("flow sweep done")
                    FileHandle.standardError.write(Data("flow sweep done\n".utf8))
                    if let file, let handle = try? FileHandle(forWritingTo: file) {
                        handle.seekToEndOfFile()
                        handle.write(Data("done\n".utf8))
                        try? handle.close()
                    }
                    timer?.invalidate()
                    timer = nil
                    return
                }
                let s = strokes[stroke]
                switch phase {
                case 0:
                    guard now >= wait else { return }
                    begin(s.label)
                    started = now
                    hands.down(s.from * length)
                    phase = 1
                case 1:
                    let t = min((now - started) / s.seconds, 1)
                    hands.move((s.from + (s.to - s.from) * CGFloat(t)) * length)
                    if t >= 1 {
                        hands.up()
                        phase = 2
                        wait = now + s.rest
                    }
                default:
                    guard now >= wait else { return }
                    stroke += 1
                    phase = 0
                    wait = now + 0.3
                }
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }
}
