import SwiftUI

/// A track of a session album in the place of the lyrics: its waveform in lines, each bar in the colour of the kind
/// heard there, played time brighter than the rest, and the playhead on its line. A tap on a line plays from there.
struct SessionTrackLines: View {
    @Environment(AppModel.self) private var model
    let width: CGFloat
    let height: CGFloat
    @State private var levels: [Float] = []
    @State private var kinds: [SoundKind] = []

    var body: some View {
        let player = model.player
        let duration = max(1, player.duration)
        let layout = SessionTrackLayout(duration: duration, width: width, height: height)
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !player.isPlaying)) { timeline in
            Canvas { context, _ in
                // The timeline's date is read so that the canvas draws again on every frame of the timeline.
                _ = timeline.date
                let now = player.streaming ? player.time : player.engine.currentTime
                draw(&context, layout: layout, now: now)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { tap in
            guard let time = layout.time(at: tap.location) else {
                playPause(player)
                return
            }
            Haptics.tick()
            player.seek(to: time)
        })
        // Loaded again once the song's file is open in the engine, which sets its length.
        .task(id: "\(player.song?.id ?? "")|\(player.duration > 0)") { await load() }
        .accessibilityElement()
        .accessibilityLabel("Track")
        .accessibilityValue(timeText(player.time) + " of " + timeText(duration))
        .accessibilityIdentifier("session-track-lines")
    }

    private func draw(_ context: inout GraphicsContext, layout: SessionTrackLayout, now: Double) {
        let bar: CGFloat = 2
        let pitch: CGFloat = 3.5
        for line in 0 ..< layout.lines {
            let rect = layout.rect(of: line)
            let from = Double(line) * layout.secondsPerLine
            let to = min(layout.duration, from + layout.secondsPerLine)
            guard to > from else { break }
            let width = rect.width * CGFloat((to - from) / layout.secondsPerLine)
            let columns = max(1, Int(width / pitch))
            for c in 0 ..< columns {
                let t = from + (Double(c) + 0.5) / Double(columns) * (to - from)
                let level = levels.isEmpty ? 0.15 : CGFloat(levels[min(levels.count - 1, Int(t / layout.duration * Double(levels.count)))])
                let height = max(1.5, level * rect.height)
                let kind = kinds.isEmpty ? SoundKind.music : kinds[min(kinds.count - 1, max(0, Int(t)))]
                let x = rect.minX + CGFloat(c) * pitch
                let path = Path(roundedRect: CGRect(x: x, y: rect.midY - height / 2, width: bar, height: height), cornerRadius: bar / 2)
                context.fill(path, with: .color(kind.color.opacity(t <= now ? 1 : 0.35)))
            }
            if now >= from, now < to || (line == layout.lines - 1 && now <= to) {
                let x = rect.minX + rect.width * CGFloat((now - from) / layout.secondsPerLine)
                context.fill(Path(roundedRect: CGRect(x: x - 1, y: rect.minY - 3, width: 2, height: rect.height + 6), cornerRadius: 1),
                             with: .color(Theme.ink))
            }
        }
    }

    private func load() async {
        levels = []
        kinds = []
        guard let song = model.player.song else { return }
        let waveform = await model.player.engine.waveform(bins: 1200)
        let peak = waveform.max() ?? 0
        levels = peak > 0 ? waveform.map { max(0, $0) / peak } : waveform
        if song.session != nil, ProcessInfo.processInfo.arguments.contains("--mock") {
            // The mock's session albums have no project: a jam with talk and a pause in it.
            let pattern = String(repeating: "m", count: 70) + String(repeating: "s", count: 25) + String(repeating: "m", count: 90)
                + String(repeating: "q", count: 15)
            kinds = String(repeating: pattern, count: 4).compactMap(SessionExport.kind)
            return
        }
        guard let session = song.session, let id = UUID(uuidString: session), let path = song.source.path else { return }
        let folder = StudioFolders.live.project(id)
        let file = (path as NSString).lastPathComponent
        let letters = await Task.detached(priority: .utility) {
            RecordingProjectFile.load(folder)?.album?.tracks.first { $0.file == file }?.kinds
        }.value
        kinds = letters.map { $0.compactMap(SessionExport.kind) } ?? []
    }
}

/// The lines of a session track: as many seconds on each line as keep the track to at most eight lines, in steps of 15
/// seconds, in the middle of the lyrics' place.
struct SessionTrackLayout {
    let duration: Double
    let width: CGFloat
    let height: CGFloat
    let secondsPerLine: Double
    let lines: Int

    init(duration: Double, width: CGFloat, height: CGFloat) {
        self.duration = duration
        self.width = width
        self.height = height
        secondsPerLine = max(15, (duration / 8 / 15).rounded(.up) * 15)
        lines = max(1, Int((duration / secondsPerLine).rounded(.up)))
    }

    private var box: CGRect {
        let side = min(width, height)
        let inset = side * 0.14
        let boxWidth = min(width - inset * 2, 560)
        let boxHeight = min(height - inset * 2, CGFloat(lines) * side * 0.1)
        return CGRect(x: (width - boxWidth) / 2, y: (height - boxHeight) / 2, width: boxWidth, height: boxHeight)
    }

    func rect(of line: Int) -> CGRect {
        let row = box.height / CGFloat(lines)
        return CGRect(x: box.minX, y: box.minY + CGFloat(line) * row + row * 0.15, width: box.width, height: row * 0.7)
    }

    /// The time under a point, nil away from the lines.
    func time(at point: CGPoint) -> Double? {
        guard box.insetBy(dx: -8, dy: -8).contains(point) else { return nil }
        let row = box.height / CGFloat(lines)
        let line = min(lines - 1, max(0, Int((point.y - box.minY) / row)))
        let fraction = Double(max(0, min(1, (point.x - box.minX) / box.width)))
        return min(duration, (Double(line) + fraction) * secondsPerLine)
    }
}
