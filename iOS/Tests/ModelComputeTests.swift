@testable import Muskey
import XCTest

/// The notes and lyrics timing models after iOS refuses them the GPU, as it does in the background: the window runs
/// again on the CPU and the rest follow it there, until the app is in front again. The Simulator's Core ML never uses the
/// GPU, so the refusal is acted out by `ModelCompute.simulateRefusal`, and the real models run. They need a folder with
/// the downloaded models (`Dettato/`, `Aligner/`), named by `TEST_RUNNER_MUSKEY_TEST_MODELS`.
final class ModelComputeTests: XCTestCase {
    private var savedFolder: URL?

    override func setUpWithError() throws {
        guard let models = ProcessInfo.processInfo.environment["MUSKEY_TEST_MODELS"] else {
            throw XCTSkip("needs the models: TEST_RUNNER_MUSKEY_TEST_MODELS=<folder with Dettato and Aligner>")
        }
        savedFolder = LiveModelStore.folder
        LiveModelStore.folder = URL(fileURLWithPath: models)
        Dettato.unload()
    }

    override func tearDown() {
        ModelCompute.simulateRefusal { false }
        Dettato.unload()
        if let savedFolder { LiveModelStore.folder = savedFolder }
    }

    /// Twelve seconds of a melody at 16 kHz: a note every half second, each a sine with a few harmonics.
    private func melody() -> [Float] {
        let rate = Dettato.rate
        let pitches = [57, 60, 64, 67, 69, 72, 69, 67, 64, 60, 62, 65, 69, 72, 74, 72, 69, 65, 62, 60, 57, 60, 64, 57]
        var samples = [Float](repeating: 0, count: Int(rate * 12))
        for (index, pitch) in pitches.enumerated() {
            let frequency = 440 * pow(2, Double(pitch - 69) / 12)
            let start = Int(Double(index) * 0.5 * rate), length = Int(0.45 * rate)
            for i in 0 ..< length where start + i < samples.count {
                let t = Double(i) / rate
                let envelope = exp(-t * 3) * min(1, t * 200)
                let wave = sin(2 * .pi * frequency * t) + 0.4 * sin(4 * .pi * frequency * t) + 0.2 * sin(6 * .pi * frequency * t)
                samples[start + i] += Float(0.3 * envelope * wave)
            }
        }
        return samples
    }

    func testNotesMoveToTheCPUWhenTheGPUIsRefused() throws {
        try XCTSkipUnless(Dettato.installed, "no Dettato model in the folder")
        let samples = melody()
        let expected = try Dettato.transcribe(samples, program: 0)
        XCTAssertFalse(expected.isEmpty, "the melody gives notes on the GPU path")

        let moves = ModelCompute.cpuMoves
        ModelCompute.simulateRefusal { true }
        let found = try Dettato.transcribe(samples, program: 0)
        XCTAssertEqual(ModelCompute.cpuMoves, moves + 1, "one window moved, and the rest stayed on the CPU")
        XCTAssertEqual(found.map(\.pitch), expected.map(\.pitch), "the CPU finds the same notes")
    }

    /// The app comes back to the front after the first window: the windows after it run on the GPU again.
    func testNotesGoBackToTheGPUInFront() throws {
        try XCTSkipUnless(Dettato.installed, "no Dettato model in the folder")
        let refused = Refusal()
        ModelCompute.simulateRefusal { refused.asked() }
        let moves = ModelCompute.cpuMoves
        let found = try Dettato.transcribe(melody(), program: 0, progress: { _ in
            guard refused.turnOff() else { return }
            ModelCompute.gpuReturned()
        })
        XCTAssertEqual(ModelCompute.cpuMoves, moves + 1)
        XCTAssertFalse(found.isEmpty)
        XCTAssertTrue(refused.checkedAfter, "a window asked for the GPU after it came back")
    }

    func testLyricsTimingMovesToTheCPUWhenTheGPUIsRefused() throws {
        try XCTSkipUnless(AlignerModel.installed, "no lyrics timing model in the folder")
        let samples = melody()
        let reader = try AlignerModel.Reader(folder: AlignerModel.folder)
        let columns = Array(Set("la".compactMap { reader.label($0) }))
        let expected = try XCTUnwrap(reader.emissions(samples, columns: columns))

        let moves = ModelCompute.cpuMoves
        ModelCompute.simulateRefusal { true }
        let refused = try AlignerModel.Reader(folder: AlignerModel.folder)
        let found = try XCTUnwrap(refused.emissions(samples, columns: columns))
        XCTAssertEqual(ModelCompute.cpuMoves, moves + 1)
        XCTAssertEqual(found.frames, expected.frames)
        XCTAssertEqual(found.width, expected.width)
        // The GPU computes in half precision, so the log-probabilities differ a little; the likeliest label of each
        // frame stays the same.
        func likeliest(_ emissions: ForcedAligner.Emissions) -> [Int] {
            (0 ..< emissions.frames).map { frame in
                let row = emissions.values[frame * emissions.width ..< (frame + 1) * emissions.width]
                return row.indices.max { row[$0] < row[$1] }! - frame * emissions.width
            }
        }
        let same = zip(likeliest(found), likeliest(expected)).count { $0 == $1 }
        XCTAssertGreaterThanOrEqual(Double(same) / Double(max(1, found.frames)), 0.95, "the CPU reads the same letters")
    }

    func testRefusedGPUThrowsOnlyWhileRefused() {
        ModelCompute.simulateRefusal { false }
        XCTAssertNoThrow(try ModelCompute.checkGPU())
        ModelCompute.simulateRefusal { true }
        XCTAssertThrowsError(try ModelCompute.checkGPU())
    }
}

/// A refusal that the test turns off from Dettato's progress, and that notes whether the GPU was asked for after.
private final class Refusal: @unchecked Sendable {
    private let lock = NSLock()
    private var refusing = true
    private var askedAfter = false

    /// A window asks for the GPU: refused until `turnOff()`.
    func asked() -> Bool {
        lock.withLock {
            if !refusing { askedAfter = true }
            return refusing
        }
    }

    /// Ends the refusal, true the first time.
    func turnOff() -> Bool {
        lock.withLock {
            defer { refusing = false }
            return refusing
        }
    }

    var checkedAfter: Bool { lock.withLock { askedAfter } }
}
