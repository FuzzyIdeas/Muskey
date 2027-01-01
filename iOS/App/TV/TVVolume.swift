import AVFoundation
import OSLog
import SwiftUI

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Volume")

/// The volume of the speaker that an Apple TV plays on, while the song plays there and Muskey is in front. The ring around
/// Play, the slides beside the record and the volume buttons then change it instead of this device's volume. The Mac that is
/// paired with the TV reads and sets it (`POST /api/tv/volume`).
@MainActor
final class TVVolume {
    static let shared = TVVolume()

    /// One request at a time, always with the last level that the finger reached.
    private var wanted: Double?
    private var sending = false
    /// Counts the changes made here, so an answer to an older question doesn't put the ring back.
    private var changes = 0

    private struct Answer: Decodable {
        let ok: Bool
        let level: Double?
        let error: String?
    }

    /// How often the level is asked for, since the TV's remote and the speaker's buttons change it too.
    private static let pause: Duration = .seconds(3)

    /// Keeps the ring on the TV's volume until the task ends.
    func follow(_ tv: TVOutput.TV, model: AppModel) async {
        let volume = SystemVolume.shared
        defer { volume.leaveTV() }
        var silent = 0
        while !Task.isCancelled {
            let before = changes
            do {
                let level = try await ask(tv, model: model)
                silent = 0
                if Task.isCancelled { return }
                if before == changes, !sending, !volume.sliding {
                    if let level { volume.showTV(level) { [weak self] in self?.set($0, tv: tv, model: model) } } else { volume.leaveTV() }
                }
            } catch {
                silent += 1
                log.info("no volume of \(tv.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                // A Mac from before the TV's volume answers 404, and a busy one may miss a question.
                if silent >= 3 { volume.leaveTV() }
            }
            try? await Task.sleep(for: silent >= 3 ? .seconds(20) : Self.pause)
        }
    }

    private func set(_ level: Double, tv: TVOutput.TV, model: AppModel) {
        changes += 1
        wanted = level
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            while let level = wanted {
                wanted = nil
                do { _ = try await ask(tv, setting: level, model: model) } catch {
                    log.error("the volume of \(tv.name, privacy: .public) wasn't set: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private func ask(_ tv: TVOutput.TV, setting level: Double? = nil, model: AppModel) async throws -> Double? {
        if model.tvOutput.mocked { return level ?? SystemVolume.shared.tvLevel ?? 0.45 }
        guard let macLink = model.macLink, let mac = macLink.current else { throw URLError(.cannotFindHost) }
        var body = ["tv": tv.id]
        if let level { body["level"] = String(format: "%.3f", level) }
        // Opening the connection between the Mac and the TV takes a few seconds the first time.
        let (data, _) = try await macLink.call("/api/tv/volume", method: "POST", json: body, mac: mac, timeout: 12, asks: true)
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        guard answer.ok else { throw TVOutput.Failure.unreachable(tv.name) }
        return answer.level
    }
}

/// Behind both faces: follows the TV's volume while a song plays there, and holds the system's volume control, without which
/// iOS shows its own volume display for each press of a button.
struct TVVolumeKeys: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    var body: some View {
        // Not in the background, where iOS gives the volume buttons to no app.
        let tv = model.player.streamOutput == .tv && model.player.song != nil && phase == .active ? model.tvOutput.current : nil
        ZStack {
            if SystemVolume.shared.tvLevel != nil { VolumeLink() }
        }
        .frame(width: 1, height: 1)
        .task(id: tv?.id) {
            guard let tv else { return }
            // iOS reports the volume buttons only to an app with an active audio session, which would end what another app
            // plays here.
            let session = AVAudioSession.sharedInstance()
            if !session.isOtherAudioPlaying { try? session.setActive(true) }
            await TVVolume.shared.follow(tv, model: model)
        }
    }
}
