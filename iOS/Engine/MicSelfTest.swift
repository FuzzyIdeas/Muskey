import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "MicSelfTest")

/// Tries the microphone in several engine setups, one after another, and writes what each one received to
/// Library/Caches/mic-selftest.txt, for a recording screen that gets no sound on a device. It starts with
/// `--mic-selftest` at launch or with a muskey://mic-selftest link, and ends with a `DONE` line.
@MainActor
enum MicSelfTest {
    private static var running = false

    static var reportURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("mic-selftest.txt")
    }

    static func startIfAsked() {
        guard ProcessInfo.processInfo.arguments.contains("--mic-selftest") else { return }
        Task { @MainActor in
            // The window and the model come up first, as for a person who opens the app.
            try? await Task.sleep(for: .seconds(2))
            await run()
        }
    }

    static func run() async {
        guard !running else { return }
        running = true
        defer { running = false }
        try? FileManager.default.removeItem(at: reportURL)
        write("START mic self-test, iOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        AppModel.shared?.player.pause()
        switch AVAudioApplication.shared.recordPermission {
        case .granted: write("permission granted")
        case .denied: write("permission denied")
        default:
            write("permission undetermined, asking")
            let granted = await AVAudioApplication.requestRecordPermission()
            write("permission \(granted ? "granted" : "denied") after asking")
        }
        do {
            try StudioAudioGraph.activateSession()
        } catch {
            write("FAIL session: \(describe(error))")
        }
        session("after activation")

        for variant in Variant.allCases {
            await run(variant)
            try? await Task.sleep(for: .milliseconds(500))
        }
        await recorder()
        StudioAudioGraph.configureInput(stereo: false, orientation: .portrait)
        StudioAudioGraph.restoreSession()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        write("DONE")
        LogExport.write(after: 0.5)
    }

    private enum Variant: String, CaseIterable {
        /// The input alone, with the tap that every iOS version has.
        case inputOnlyClassic = "input only, installTap"
        /// The input alone, with iOS 27's tap.
        case inputOnlyNew = "input only, installAudioTap"
        /// The input into the main mixer at volume 0.
        case mixerClassic = "input to mixer, installTap"
        case mixerNew = "input to mixer, installAudioTap"
        /// The recording screen's graph: a source node that plays, and the input through a monitor mixer.
        case studioNew = "recording graph, installAudioTap"
        case studioClassic = "recording graph, installTap"
        /// The recording screen's graph after the built-in microphones are set up for stereo.
        case studioStereo = "recording graph in stereo, installAudioTap"
        /// The recording screen's graph with a buffer duration that iOS picks.
        case studioDefaultBuffer = "recording graph, default buffer duration"
    }

    private static func run(_ variant: Variant) async {
        write("---- \(variant.rawValue)")
        let session = AVAudioSession.sharedInstance()
        if variant == .studioStereo {
            StudioAudioGraph.configureInput(stereo: true, orientation: .portrait)
            try? await Task.sleep(for: .milliseconds(400))
        }
        if variant == .studioDefaultBuffer {
            StudioAudioGraph.configureInput(stereo: false, orientation: .portrait)
            try? session.setPreferredIOBufferDuration(0.02)
            try? await Task.sleep(for: .milliseconds(400))
        }
        defer { if variant == .studioDefaultBuffer { try? session.setPreferredIOBufferDuration(0.005) } }

        let engine = AVAudioEngine()
        let counts = SelfTestCounts()
        let changes = SelfTestCounts()
        let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            changes.addRender()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        do {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let hardware = input.inputFormat(forBus: 0)
            write("input format \(describe(format)), hardware \(describe(hardware))")
            guard format.sampleRate > 0, format.channelCount > 0 else {
                write("FAIL the input has no channels")
                return
            }
            let classic = [.inputOnlyClassic, .mixerClassic, .studioClassic].contains(variant)
            switch variant {
            case .inputOnlyClassic, .inputOnlyNew:
                break
            case .mixerClassic, .mixerNew:
                try engine.connectNode(input, to: engine.mainMixerNode, format: format)
                engine.mainMixerNode.outputVolume = 0
            case .studioNew, .studioClassic, .studioStereo, .studioDefaultBuffer:
                let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: session.sampleRate > 0 ? session.sampleRate : 48000,
                                           channels: 2, interleaved: false)!
                let source = makeSource(stereo, counts: counts)
                engine.attach(source)
                try engine.connectNode(source, to: engine.mainMixerNode, format: stereo)
                let monitor = AVAudioMixerNode()
                engine.attach(monitor)
                try engine.connectNode(input, to: monitor, format: format)
                try engine.connectNode(monitor, to: engine.mainMixerNode, format: nil)
                monitor.outputVolume = 0
            }
            if classic {
                installClassicTap(on: input, format: format, counts: counts)
            } else {
                try installNewTap(on: input, format: format, counts: counts)
            }
            engine.prepare()
            try engine.start()
            write("started, running \(engine.isRunning)")
        } catch {
            write("FAIL \(describe(error))")
            engine.stop()
            return
        }
        try? await Task.sleep(for: .milliseconds(2500))
        let result = counts.snapshot()
        write("buffers \(result.buffers), frames \(result.frames), peak \(String(format: "%.4f", result.peak)), output renders \(result.renders), first buffer \(result.firstFrames) frames of \(result.firstChannels) channels, running \(engine.isRunning), configuration changes \(changes.snapshot().renders)")
        self.session("after the run")
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// AVAudioRecorder on the same session: whether the microphone gives sound outside AVAudioEngine.
    private static func recorder() async {
        write("---- AVAudioRecorder")
        StudioAudioGraph.configureInput(stereo: false, orientation: .portrait)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mic-selftest.caf")
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        do {
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            let started = recorder.record()
            write("recording \(started)")
            var peak: Float = -160
            for _ in 0 ..< 25 {
                try? await Task.sleep(for: .milliseconds(100))
                recorder.updateMeters()
                peak = max(peak, recorder.peakPower(forChannel: 0))
            }
            let seconds = recorder.currentTime
            recorder.stop()
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1
            write("peak \(String(format: "%.1f", peak)) dB, \(String(format: "%.2f", seconds)) s, file \(size) bytes")
        } catch {
            write("FAIL \(describe(error))")
        }
        try? FileManager.default.removeItem(at: url)
    }

    private nonisolated static func makeSource(_ format: AVAudioFormat, counts: SelfTestCounts) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, data -> OSStatus in
            counts.addRender()
            for buffer in UnsafeMutableAudioBufferListPointer(data) {
                memset(buffer.mData, 0, Int(buffer.mDataByteSize))
            }
            _ = frameCount
            return noErr
        }
    }

    private nonisolated static func installClassicTap(on node: AVAudioNode, format: AVAudioFormat, counts: SelfTestCounts) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            counts.add(buffer.floatChannelData, channels: Int(buffer.format.channelCount), frames: Int(buffer.frameLength))
        }
    }

    private nonisolated static func installNewTap(on node: AVAudioNode, format: AVAudioFormat, counts: SelfTestCounts) throws {
        try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            let frames = Int(buffer.frameLength)
            let interleaved = buffer.format.isInterleaved
            buffer.withUnsafeAudioBufferList { list in
                counts.add(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)), frames: frames, interleaved: interleaved,
                           channels: Int(buffer.format.channelCount))
            }
        }
    }

    private static func session(_ moment: String) {
        let session = AVAudioSession.sharedInstance()
        let inputs = session.currentRoute.inputs.map { port in
            let source = port.selectedDataSource
            return "\(port.portType.rawValue) \(port.portName) source \(source?.dataSourceName ?? "none") pattern \(source?.selectedPolarPattern?.rawValue ?? "none") channels \(port.channels?.count ?? 0)"
        }
        let outputs = session.currentRoute.outputs.map { "\($0.portType.rawValue) \($0.portName)" }
        write("session \(moment): category \(session.category.rawValue), mode \(session.mode.rawValue), options \(session.categoryOptions.rawValue), rate \(Int(session.sampleRate)), buffer \(String(format: "%.4f", session.ioBufferDuration)), input channels \(session.inputNumberOfChannels) of \(session.maximumInputNumberOfChannels), input available \(session.isInputAvailable), other audio \(session.isOtherAudioPlaying), gain \(String(format: "%.2f", session.inputGain)), inputs [\(inputs.joined(separator: "; "))], outputs [\(outputs.joined(separator: "; "))]")
    }

    private static func describe(_ format: AVAudioFormat) -> String {
        "\(format.channelCount) channels at \(Int(format.sampleRate)) Hz, common format \(format.commonFormat.rawValue), interleaved \(format.isInterleaved)"
    }

    private static func describe(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code) \(error.localizedDescription)"
    }

    static func write(_ line: String) {
        let text = String(format: "%.3f ", Date().timeIntervalSince1970) + line + "\n"
        print(text, terminator: "")
        log.notice("\(line, privacy: .public)")
        if let handle = try? FileHandle(forWritingTo: reportURL) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: reportURL)
        }
    }
}

/// What a tap and a source node counted, from the audio threads.
final class SelfTestCounts: @unchecked Sendable {
    struct Snapshot {
        var buffers = 0
        var frames = 0
        var peak: Float = 0
        var renders = 0
        var firstFrames = 0
        var firstChannels = 0
    }

    private let lock = NSLock()
    private var value = Snapshot()

    func add(_ data: UnsafePointer<UnsafeMutablePointer<Float>>?, channels: Int, frames: Int) {
        var peak: Float = 0
        if let data {
            for c in 0 ..< channels {
                for i in 0 ..< frames { peak = max(peak, abs(data[c][i])) }
            }
        }
        lock.withLock {
            if value.buffers == 0 {
                value.firstFrames = frames
                value.firstChannels = channels
            }
            value.buffers += 1
            value.frames += frames
            value.peak = max(value.peak, peak)
        }
    }

    func add(_ list: UnsafeMutableAudioBufferListPointer, frames: Int, interleaved: Bool, channels: Int) {
        var peak: Float = 0
        for buffer in list {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let count = interleaved ? frames * channels : frames
            for i in 0 ..< count { peak = max(peak, abs(data[i])) }
        }
        lock.withLock {
            if value.buffers == 0 {
                value.firstFrames = frames
                value.firstChannels = channels
            }
            value.buffers += 1
            value.frames += frames
            value.peak = max(value.peak, peak)
        }
    }

    func addRender() { lock.withLock { value.renders += 1 } }

    func snapshot() -> Snapshot { lock.withLock { value } }
}
