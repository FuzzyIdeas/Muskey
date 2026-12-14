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
    static let progress = MicSelfTestProgress()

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
        progress.reset(total: variants.count + 1)
        MicSelfTestCard.show(progress)
        write("START mic self-test, iOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        AppModel.shared?.player.pause()
        // An open recording screen restarts its own engine at every change of the session, and both engines would
        // share the microphone. Close keeps what was recorded.
        if let model = AppModel.shared, model.recordingScreen {
            model.studio?.close()
            model.recordingScreen = false
            write("closed the recording screen")
            try? await Task.sleep(for: .seconds(1))
        }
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

        for variant in variants {
            progress.begin(variant.name)
            progress.end(sound: await run(variant))
            try? await Task.sleep(for: .milliseconds(500))
        }
        progress.begin("AVAudioRecorder")
        progress.end(sound: await recorder())
        StudioAudioGraph.configureInput(stereo: false, orientation: .portrait)
        try? AVAudioSession.sharedInstance().setPreferredIOBufferDuration(0.005)
        StudioAudioGraph.restoreSession()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        write("DONE, sound in \(progress.sound) of \(progress.total)")
        progress.finish()
        LogExport.write(after: 0.5)
    }

    /// One engine setup: what the input is connected to, at which volumes, and which node has the tap.
    private struct Variant {
        enum Path { case none, main, monitor }
        enum Tap { case input, monitor, main }
        var name: String
        var path: Path
        /// A source node that plays silence into the main mixer, as the recording screen's lanes do.
        var source = false
        var classic = false
        var monitorVolume: Float = 0
        /// The volume of the monitor mixer's bus in the main mixer.
        var monitorBusVolume: Float?
        /// The volume of the input's bus in the main mixer, for an input connected to it straight.
        var inputBusVolume: Float?
        var mainVolume: Float = 0
        var tap = Tap.input
        var stereo = false
        var bufferDuration = 0.005
    }

    private static let variants: [Variant] = [
        Variant(name: "input only, installTap", path: .none, classic: true),
        Variant(name: "input only, installAudioTap", path: .none),
        Variant(name: "input to mixer, installAudioTap", path: .main),
        Variant(name: "input to monitor at 0, no source", path: .monitor),
        Variant(name: "input to monitor at 1, no source", path: .monitor, monitorVolume: 1),
        Variant(name: "recording graph, installAudioTap", path: .monitor, source: true),
        Variant(name: "recording graph, installTap", path: .monitor, source: true, classic: true),
        Variant(name: "recording graph, monitor at 1", path: .monitor, source: true, monitorVolume: 1),
        Variant(name: "recording graph, monitor at 0.0001", path: .monitor, source: true, monitorVolume: 0.0001),
        Variant(name: "recording graph, monitor at 1, its bus at 0", path: .monitor, source: true, monitorVolume: 1, monitorBusVolume: 0),
        Variant(name: "recording graph, tap on the monitor", path: .monitor, source: true, tap: .monitor),
        Variant(name: "source and input to mixer, input bus at 0", path: .main, source: true, inputBusVolume: 0),
        Variant(name: "source and input to mixer, input bus at 1", path: .main, source: true, inputBusVolume: 1),
        // What reaches the speaker: the main mixer at full volume, as on the recording screen. At input bus 0 its peak has
        // to stay 0, and the quiet 0.01 shows that the tap on the main mixer hears the microphone at all.
        Variant(name: "speaker, input bus at 0", path: .main, inputBusVolume: 0, mainVolume: 1, tap: .main),
        Variant(name: "speaker, input bus at 0.01", path: .main, inputBusVolume: 0.01, mainVolume: 1, tap: .main),
        Variant(name: "recording graph in stereo", path: .monitor, source: true, stereo: true),
        Variant(name: "recording graph, buffer duration 0.02", path: .monitor, source: true, bufferDuration: 0.02),
    ]

    /// Gives whether the tap heard the microphone.
    private static func run(_ variant: Variant) async -> Bool {
        write("---- \(variant.name)")
        let session = AVAudioSession.sharedInstance()
        StudioAudioGraph.configureInput(stereo: variant.stereo, orientation: .portrait)
        if abs(session.preferredIOBufferDuration - variant.bufferDuration) > 0.0001 {
            try? session.setPreferredIOBufferDuration(variant.bufferDuration)
        }
        try? await Task.sleep(for: .milliseconds(400))

        let engine = AVAudioEngine()
        let counts = SelfTestCounts()
        let changes = SelfTestCounts()
        let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            changes.addRender()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        var tapped: AVAudioNode?
        do {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let hardware = input.inputFormat(forBus: 0)
            write("input format \(describe(format)), hardware \(describe(hardware))")
            guard format.sampleRate > 0, format.channelCount > 0 else {
                write("FAIL the input has no channels")
                return false
            }
            if variant.source {
                let stereo = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: session.sampleRate > 0 ? session.sampleRate : 48000,
                                           channels: 2, interleaved: false)!
                let source = makeSource(stereo, counts: counts)
                engine.attach(source)
                try engine.connectNode(source, to: engine.mainMixerNode, format: stereo)
            }
            var monitor: AVAudioMixerNode?
            switch variant.path {
            case .none:
                break
            case .main:
                try engine.connectNode(input, to: engine.mainMixerNode, format: format)
                if let volume = variant.inputBusVolume { input.volume = volume }
            case .monitor:
                let mixer = AVAudioMixerNode()
                engine.attach(mixer)
                try engine.connectNode(input, to: mixer, format: format)
                try engine.connectNode(mixer, to: engine.mainMixerNode, format: nil)
                mixer.outputVolume = variant.monitorVolume
                if let volume = variant.monitorBusVolume { mixer.volume = volume }
                monitor = mixer
            }
            engine.mainMixerNode.outputVolume = variant.mainVolume
            let node: AVAudioNode = switch variant.tap {
            case .input: input
            case .monitor: monitor ?? input
            case .main: engine.mainMixerNode
            }
            let tapFormat = node === input ? format : node.outputFormat(forBus: 0)
            if variant.classic {
                installClassicTap(on: node, format: tapFormat, counts: counts)
            } else {
                try installNewTap(on: node, format: tapFormat, counts: counts)
            }
            tapped = node
            engine.prepare()
            try engine.start()
            write("started, running \(engine.isRunning)")
        } catch {
            write("FAIL \(describe(error))")
            engine.stop()
            return false
        }
        try? await Task.sleep(for: .milliseconds(2500))
        let result = counts.snapshot()
        write("buffers \(result.buffers), frames \(result.frames), peak \(String(format: "%.6f", result.peak)), output renders \(result.renders), first buffer \(result.firstFrames) frames of \(result.firstChannels) channels, running \(engine.isRunning), configuration changes \(changes.snapshot().renders)")
        self.session("after the run")
        tapped?.removeTap(onBus: 0)
        engine.stop()
        return result.buffers > 0 && result.peak > 0
    }

    /// AVAudioRecorder on the same session: whether the microphone gives sound outside AVAudioEngine.
    /// Gives whether the recorder's meter rose above silence.
    private static func recorder() async -> Bool {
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
            try? FileManager.default.removeItem(at: url)
            return peak > -100
        } catch {
            write("FAIL \(describe(error))")
        }
        try? FileManager.default.removeItem(at: url)
        return false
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
