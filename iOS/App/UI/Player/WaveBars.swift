import SwiftUI

/// How the waveform draws its columns, in the Metal shader `waveBars`. Only the default (phosphor: thin lines one pixel
/// apart) shows in a release build; mock launches and debug builds can pick another
/// with `--wave-style=phosphor|matrix|segments`.
enum WaveStyle: Float {
    case phosphor = 0, matrix = 1, segments = 2

    static let current: WaveStyle = {
        let arguments = ProcessInfo.processInfo.arguments
        guard testable, let name = arguments.first(where: { $0.hasPrefix("--wave-style=") })?.dropFirst(13)
        else { return .phosphor }
        return switch name {
        case "segments": .segments
        case "matrix": .matrix
        default: .phosphor
        }
    }()

    /// Test flags work in mock launches, and in debug builds so the styles can be compared on real songs.
    nonisolated static var testable: Bool {
        #if DEBUG
            true
        #else
            ProcessInfo.processInfo.arguments.contains("--mock")
        #endif
    }

    /// The distance between two columns, a whole number of pixels: hairlines for the phosphor, dots for the matrix.
    func pitch(scale: CGFloat) -> CGFloat {
        let points: CGFloat = switch self {
        case .phosphor: 1.34
        case .matrix: 2.34
        case .segments: 1.67
        }
        return max(2, (points * scale).rounded()) / scale
    }
}

/// The columns of a waveform, drawn by the shader `waveBars` in Waveform.metal: the iPhone's and iPad's waveform
/// (WaveformView) and the seek bar of Now Playing on the TV. The played part, the playhead's light and the loop come
/// from `marks`, and the light moves with the sound that is heard through `motion`.
struct WaveBars: View {
    @Environment(\.displayScale) private var scale
    @Environment(\.self) private var environment
    let size: CGSize
    /// The level of each column, row after row (`columnLevels`).
    let levels: [Float]
    let columns: Int
    /// The first column's distance from the left edge, in points.
    let offset: CGFloat
    let rows: Int
    /// The distance between two columns, in points (`WaveStyle.pitch`).
    let pitch: CGFloat
    /// The playhead, the loop's start and end, in points from the left edge, and the loop's kind: 0 for no loop, 1 for a
    /// loop, 2 for a loop that has a start and no end yet.
    let marks: SIMD4<Float>
    /// The loudness and the beat of the sound that is heard (`OutputMeter`), 1 while they move the light, and 1 on a
    /// dark screen.
    let motion: SIMD4<Float>
    var style = WaveStyle.current

    var body: some View {
        let shader = ShaderLibrary.waveBars(
            .float2(size.width, size.height),
            .floatArray(levels),
            .float4(Float(columns), Float(rows), Float(pitch), Float(offset)),
            .float4(marks.x, marks.y, marks.z, marks.w),
            .float4(motion.x, motion.y, motion.z, motion.w),
            .float(style.rawValue),
            .float(scale),
            .color(Color(Theme.ink.resolve(in: environment))),
            .color(Color(Theme.muted.resolve(in: environment))),
            .color(Color(Theme.honey))
        )
        Rectangle()
            .fill(.white)
            .colorEffect(shader)
    }

    /// The level of each column, row after row, for columns `pitch` points apart that each stand for the same moment
    /// of the song while a close-up slides: the first column starts at a multiple of a column's length of time, at
    /// `offset` points from the left edge. Columns past the end of the song are −1.
    typealias Columns = (levels: [Float], columns: Int, offset: CGFloat)

    static func columnLevels(_ rows: [[Float]], width: CGFloat, range: (from: TimeInterval, span: TimeInterval),
                             duration: TimeInterval, pitch: CGFloat) -> Columns {
        guard width > 0, duration > 0, range.span > 0 else { return ([-1], 1, 0) }
        let columns = Int(width / pitch) + 2
        let slot = range.span * Double(pitch / width)
        let first = (range.from / slot).rounded(.down)
        let offset = CGFloat((first * slot - range.from) / range.span) * width
        var levels: [Float] = []
        levels.reserveCapacity(columns * rows.count)
        for row in rows {
            for k in 0 ..< columns {
                let start = (first + Double(k)) * slot
                levels.append(start >= duration || start < 0 ? -1 : level(row, from: start / duration, to: (start + slot) / duration))
            }
        }
        return (levels, columns, offset)
    }

    /// The loudest bin between two shares of the song.
    static func level(_ levels: [Float], from a: Double, to b: Double) -> Float {
        guard !levels.isEmpty else { return 0 }
        let n = levels.count
        let from = min(n - 1, max(0, Int(a * Double(n))))
        let to = min(n, max(from + 1, Int(b * Double(n))))
        var loudest: Float = 0
        for i in from ..< to { loudest = max(loudest, levels[i]) }
        return loudest
    }
}
