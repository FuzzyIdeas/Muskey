import Foundation

// The instruments of the mock's long session: a made-up band whose instruments come and go across its songs, heard in a
// window every 10 seconds of its music. `--instruments=listening`, `failed` or `missing` shows the session while the
// instruments are listened for, after listening failed, or without the Instruments model.
extension MockRecordingStudio {
    /// What the band plays in the long session, in the recording's time. The music of the session's script runs from
    /// 60 to 200, 212 to 420, 515 to 980, 1100 to 1500, 1530 to 1800, 1975 to 2500 and 2560 to 2900 seconds.
    static let band: [(span: ClosedRange<Double>, stems: Set<Stem>)] = [
        (60 ... 200, [.drums, .bass, .guitar]),
        (110 ... 200, [.vocals]),
        (212 ... 420, [.guitar]),
        (262 ... 420, [.drums, .bass]),
        (300 ... 420, [.vocals]),
        (515 ... 980, [.drums, .bass, .guitar]),
        (700 ... 820, [.winds]),
        (760 ... 980, [.piano]),
        (900 ... 980, [.winds]),
        (1100 ... 1500, [.drums, .bass, .piano, .vocals]),
        (1250 ... 1500, [.guitar]),
        (1530 ... 1800, [.drums, .bass, .guitar, .vocals]),
        (1975 ... 2500, [.drums, .bass, .guitar]),
        (2100 ... 2500, [.vocals]),
        (2300 ... 2400, [.winds]),
        (2560 ... 2900, [.drums, .bass, .guitar, .vocals, .piano]),
    ]

    static let instrumentsScenario: InstrumentListening = switch ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--instruments=") }) {
    case "--instruments=listening": .listening(0.42)
    case "--instruments=failed": .failed
    case "--instruments=missing": .modelMissing
    default: .done
    }

    /// The band's windows, every 10 seconds where the session's script has music.
    static let sessionWindows: [InstrumentWindow] = stride(from: 0.0, to: sessionRow.duration, by: 10).compactMap { start in
        let middle = start + 2.25
        guard kind(middle, seed: 7) == .music else { return nil }
        let playing = band.filter { $0.span.contains(middle) }.reduce(into: Set<Stem>()) { $0.formUnion($1.stems) }
        let levels = Stem.allCases.map { stem -> Float in
            let wobble = Float(sin(start * 0.37 + Double(stem.rawValue)))
            return playing.contains(stem) ? -18 - 4 * wobble : -100 + 5 * wobble
        }
        return InstrumentWindow(start: start, length: 4.5, levels: levels)
    }

    func instrumentWindows(of lane: UUID) -> [InstrumentWindow] {
        guard recordingID == Self.sessionRow.id, lanes.first?.id == lane else { return [] }
        switch instrumentListening {
        case .done: return Self.sessionWindows
        // The windows heard so far, from the start.
        case let .listening(fraction): return Array(Self.sessionWindows.prefix(Int(Double(Self.sessionWindows.count) * fraction)))
        case .failed: return Array(Self.sessionWindows.prefix(Self.sessionWindows.count / 3))
        case .idle, .modelMissing: return []
        }
    }

    func listenForInstruments() {
        guard recordingID == Self.sessionRow.id, instrumentListening == .idle else { return }
        instrumentListening = .done
    }

    func retryInstruments() {
        guard recordingID == Self.sessionRow.id else { return }
        instrumentListening = .done
    }

    func dismissInstruments() {
        if instrumentListening == .failed { instrumentListening = .idle }
    }
}
