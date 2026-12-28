import AVFoundation
import Observation
import SwiftUI
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Preview")

/// Thirty seconds of a song, to hear it before it joins a preset. What plays pauses meanwhile and goes on after it. One
/// preview at a time: another song takes its place, and the same one stops it.
@MainActor @Observable
final class SongPreview {
    nonisolated static let length: TimeInterval = 30
    nonisolated static let fade: TimeInterval = 0.25

    /// The song that is heard, or whose file is still opened or copied.
    private(set) var id: String?
    /// When the song was first heard. Nil while its file is opened.
    private(set) var startedAt: Date?
    /// How long the song is heard, which is less for a short one.
    private(set) var seconds = SongPreview.length
    /// The song that couldn't be heard, and why, for a few seconds.
    private(set) var failure: (id: String, text: String)?

    /// Pauses what plays. True when something played, which `release` plays again.
    @ObservationIgnored var hold: () async -> Bool = { false }
    @ObservationIgnored var release: () -> Void = {}
    /// The last preview ended and faded out.
    @ObservationIgnored var silent: () -> Void = {}
    @ObservationIgnored var describe: (Error) -> String = { _ in "Could not be played" }
    /// For mocks, whose songs have no files: the preview keeps its time without making a sound.
    @ObservationIgnored var mute = false

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var holds = false

    var isActive: Bool { id != nil }

    #if os(iOS)
        init() {
            // Headphones unplugged: neither the preview nor the song goes on out of the speaker.
            NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
                MainActor.assumeIsolated { if reason == .oldDeviceUnavailable { self?.stop(resumes: false) } }
            }
        }
    #endif

    /// The part of a song that is heard: from a third of it, past a quiet intro, or all of a short one.
    nonisolated static func part(of duration: TimeInterval) -> (start: TimeInterval, seconds: TimeInterval) {
        guard duration > length * 1.5 else { return (0, min(max(duration, 0), length)) }
        return (min(duration / 3, duration - length), length)
    }

    /// Plays a part of the song, or stops it when it is heard already. `level` is what loudness normalization does to it.
    func toggle(_ id: String, level: Float = 1, file: @escaping () async throws -> URL) {
        if self.id == id { return stop() }
        task?.cancel()
        quiet()
        failure = nil
        startedAt = nil
        self.id = id
        task = Task { [weak self] in
            do {
                let url = try await file()
                try Task.checkCancellation()
                try await self?.play(url, level: level)
            } catch {
                guard let self, !Task.isCancelled else { return }
                log.notice("no preview: \(error.localizedDescription, privacy: .public)")
                stop()
                fail(id, describe(error))
            }
        }
    }

    private func play(_ url: URL, level: Float) async throws {
        var opened: AVAudioPlayer?
        if !mute {
            // A slow disk, or an output that takes a moment to start, would hold the main thread.
            opened = try await Task.detached(priority: .userInitiated) {
                let player = try AVAudioPlayer(contentsOf: url)
                player.currentTime = Self.part(of: player.duration).start
                player.prepareToPlay()
                return player
            }.value
        }
        try Task.checkCancellation()
        let held = await hold()
        holds = holds || held
        guard !Task.isCancelled else {
            // Stopped while the song paused, which then goes on.
            if id == nil { letGo(resumes: true) }
            return
        }
        if let opened {
            opened.volume = 0
            guard opened.play() else { throw CocoaError(.fileReadUnknown) }
            opened.setVolume(max(0, min(level, 1)), fadeDuration: Self.fade)
        }
        player = opened
        seconds = opened.map { Self.part(of: $0.duration).seconds } ?? Self.length
        startedAt = Date()
        let end = Date().addingTimeInterval(max(seconds - Self.fade, 0))
        while Date() < end {
            try await Task.sleep(for: .seconds(min(0.25, max(end.timeIntervalSinceNow, 0.01))))
            // A call or another app took the output, so the song that was paused stays paused as well.
            if let opened, !opened.isPlaying, end.timeIntervalSinceNow > 0.5 { return stop(resumes: false) }
        }
        stop()
    }

    /// Ends the preview, and plays on what it paused unless `resumes` is false.
    func stop(resumes: Bool = true) {
        guard id != nil else { return }
        task?.cancel()
        task = nil
        id = nil
        startedAt = nil
        quiet()
        letGo(resumes: resumes)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.fade + 0.2))
            if let self, id == nil { silent() }
        }
    }

    private func letGo(resumes: Bool) {
        guard holds else { return }
        holds = false
        if resumes { release() }
    }

    private func quiet() {
        guard let player else { return }
        self.player = nil
        player.setVolume(0, fadeDuration: Self.fade)
        Task {
            try? await Task.sleep(for: .seconds(Self.fade + 0.05))
            player.stop()
        }
    }

    private func fail(_ id: String, _ text: String) {
        failure = (id, text)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if let self, failure?.id == id { failure = nil }
        }
    }

    /// Made-up states, for renders.
    func show(_ id: String?, after: TimeInterval? = nil, failure: (id: String, text: String)? = nil) {
        self.id = id
        startedAt = after.map { Date().addingTimeInterval(-$0) }
        self.failure = failure
    }
}

/// The control that the cover of a song gets where it can be previewed: a play glyph, then a spinner while the file is copied,
/// then a stop glyph inside a ring that fills up as the part is heard.
struct SongPreviewMark: View {
    let preview: SongPreview
    let id: String
    let side: CGFloat
    /// Without the play glyph, only a preview that goes on shows.
    var idle = true

    var body: some View {
        let active = preview.id == id, disc = (side * 0.56).rounded()
        ZStack {
            if active {
                Color.black.opacity(0.5)
                if let started = preview.startedAt {
                    PreviewRing(started: started, seconds: preview.seconds)
                        .frame(width: side * 0.66, height: side * 0.66)
                    Image(systemName: "stop.fill").font(.system(size: side * 0.24, weight: .bold))
                } else {
                    ProgressView().controlSize(.small).tint(.white).scaleEffect(side < 36 ? 0.7 : 0.85)
                }
            } else if idle {
                // Blurred, so the note of a song without a cover doesn't show through.
                Circle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                    .overlay { Circle().fill(.black.opacity(0.3)) }
                    .frame(width: disc, height: disc)
                Image(systemName: "play.fill").font(.system(size: side * 0.24, weight: .bold)).offset(x: side * 0.015)
            }
        }
        .foregroundStyle(.white)
        .frame(width: side, height: side)
        .animation(.easeOut(duration: 0.15), value: active)
        .accessibilityHidden(true)
    }
}

/// Fills up over the seconds of the preview.
private struct PreviewRing: View {
    let started: Date
    let seconds: TimeInterval

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.3), lineWidth: 2)
            TimelineView(.animation(minimumInterval: 1 / 20)) { time in
                Circle().trim(from: 0, to: min(max(time.date.timeIntervalSince(started) / max(seconds, 0.1), 0), 1))
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}
