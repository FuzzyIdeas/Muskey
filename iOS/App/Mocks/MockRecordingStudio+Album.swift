import AVFoundation
import Foundation

/// The mock's album: the rows and sleeves of its lanes, and an export that takes a moment for each track without
/// writing any file.
extension MockRecordingStudio: SessionAlbumStudio {
    var sessionAlbum: SessionAlbum? { mockAlbum }

    var recordedAt: Date? { Date(timeIntervalSince1970: 1_797_271_200) }

    private func cells() -> (kinds: [SoundKind], levels: [Float]) {
        guard let lane = selectedLane ?? lanes.first?.id, let analysis = analysis(of: lane) else { return ([], []) }
        // Levels are in decibels: -60 dB and quieter is 0, a full-scale cell is 1.
        return (analysis.kinds(), analysis.levels.map { max(0, min(1, ($0 + 60) / 60)) })
    }

    func exportRows() -> [SessionExportRow] {
        let cells = cells()
        return SessionExport.rows(tracks, kind: { SessionExport.majority(cells.kinds, cell: RecordingAnalysis.cell, in: $0) },
                                  partName: { partName($0) ?? StudioSound.markerName($0, markers: markers) }, album: mockAlbum)
    }

    func sleeveSource() -> SessionSleeveSource {
        let cells = cells()
        let lane = selectedLane ?? lanes.first?.id
        let parts = lane.flatMap { analysis(of: $0) }?.parts(merging: 45).map { SessionSleeveSource.Part(range: $0.range, kind: $0.kind) } ?? []
        return SessionSleeveSource.make(kinds: cells.kinds, levels: cells.levels, duration: duration, parts: parts, tracks: tracks.count,
                                        date: recordedAt ?? Date())
    }

    /// A second of silence for each file, so the share sheet has real files to offer.
    func shareFiles(_ rows: [SessionExportRow], joined: Bool, name: String, progress: @escaping @MainActor (Int, Int) -> Void) async throws -> [URL] {
        let rows = rows.filter(\.on)
        guard !rows.isEmpty else { throw StudioMixdown.Failure.nothingRecorded }
        let pieces = SessionExport.sharePieces(rows, joined: joined, name: name)
        let folder = try SessionExport.shareFolder()
        var urls: [URL] = []
        for (i, piece) in pieces.enumerated() {
            progress(i, pieces.count)
            try? await Task.sleep(for: .milliseconds(300))
            let url = folder.appendingPathComponent(piece.file)
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2,
                                           AVEncoderBitRateKey: SessionExport.shareBitRate]
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            if let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44100) {
                buffer.frameLength = 44100
                try file.write(from: buffer)
            }
            urls.append(url)
        }
        progress(pieces.count, pieces.count)
        return urls
    }

    func exportAlbum(_ request: SessionExportRequest, progress: @escaping @MainActor (Int, Int) -> Void) async throws -> SessionAlbum {
        let rows = request.rows.filter(\.on)
        guard !rows.isEmpty else { throw StudioMixdown.Failure.nothingRecorded }
        let names = SessionExport.fileNames(rows.map(\.name))
        for i in rows.indices {
            progress(i, rows.count)
            try? await Task.sleep(for: .milliseconds(400))
        }
        progress(rows.count, rows.count)
        let name = SessionExport.safeName(request.name, fallback: SessionExport.defaultName(recordedAt ?? Date()))
        let album = SessionAlbum(name: name, folder: "Sessions/\(name)", sleeve: request.sleeve,
                                 tracks: zip(rows, names).map { SessionAlbumTrack(file: $1, name: $0.name, parts: $0.parts, key: $0.kind == .music ? "Am" : nil, bpm: $0.kind == .music ? 92 : nil, kinds: String(repeating: SessionExport.letter($0.kind), count: Int($0.length))) },
                                 exported: Date(), place: request.place, photos: request.photos.isEmpty ? nil : request.photos)
        mockAlbum = album
        return album
    }
}
