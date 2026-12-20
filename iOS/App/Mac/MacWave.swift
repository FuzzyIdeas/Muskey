import Foundation

/// `GET /api/waveform`: the Mac's levels of a song, 50 a second and one byte each, which the iPhone and the TV draw as
/// the song's waveform.
struct MacWave: Codable, Sendable {
    var duration: Double
    var rate: Double
    var levels: String

    /// The heights of the bars, 0…1, and -1 for a moment that the Mac hasn't heard yet, worked out as the iPhone's
    /// own waveform is (WaveLevels).
    func bars() -> [Float]? {
        guard rate > 0, let data = Data(base64Encoded: levels), !data.isEmpty else { return nil }
        // A byte is 0 for a moment not heard, and otherwise 1 plus the square root of the RMS over 0.7 in 254 steps.
        let squares = data.map { byte -> Float in
            guard byte > 0 else { return -1 }
            let rms = 0.7 * pow(Float(byte - 1) / 254, 2)
            return rms * rms
        }
        return WaveLevels.song(squares, rate: rate).levels
    }
}
