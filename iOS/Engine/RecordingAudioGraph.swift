import Accelerate
import AVFoundation
import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Studio")

/// A sound file played in place of the microphone, in real time, for the simulator and for tests: the simulator has no
/// microphone that works reliably. `--studio-input=<file in the app's Documents>` sets it at launch.
enum StudioDebugInput {
    struct Source: Sendable {
        var samples: [Float]
        var rate: Double
        /// Starts over at the end; otherwise silence follows.
        var loops = true
    }

    /// Set by tests. Wins over the launch argument.
    nonisolated(unsafe) static var override: Source?

    static let fromLaunch: Source? = {
        guard let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--studio-input=") }) else { return nil }
        let path = String(argument.dropFirst("--studio-input=".count))
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : StudioFolders.documents.appendingPathComponent(path)
        guard let (samples, rate) = EssentiaAnalyzer.mono(url, seconds: 600) else {
            log.error("studio: --studio-input couldn't read \(url.lastPathComponent, privacy: .public)")
            return nil
        }
        return Source(samples: samples, rate: rate)
    }()

    static var current: Source? { override ?? fromLaunch }
}

/// The time that the live values are read at: the host clock, or the clock that tests move.
final class StudioClock: @unchecked Sendable {
    private let lock = NSLock()
    private var manual: UInt64?

    init(manual: UInt64? = nil) { self.manual = manual }

    func now() -> UInt64 { lock.withLock { manual } ?? mach_absolute_time() }

    func advance(_ ticks: UInt64) { lock.withLock { manual = (manual ?? 0) &+ ticks } }
}

/// The AVAudioEngine of the recording screen: the microphone's tap, the transport as a source node, and the microphone
/// into the output for the headphones while recording.
@MainActor
final class StudioAudioGraph {
    let engine = AVAudioEngine()
    /// The channels that the microphone's tap delivers: 2 when stereo was asked for and the input gives two channels or
    /// more (the first two are kept), 1 otherwise (all the input's channels mixed).
    private(set) var inputChannels = 1
    private let source: AVAudioSourceNode
    private var monitorsInput = false
    private var feeder: DispatchSourceTimer?
    private let usesMicrophone: Bool
    private var tapCount: StudioTapCount?

    init(transport: StudioTransport, pipeline: StudioInputPipeline, outputMeter: StudioMeter, voiceIsolation: Bool, stereo: Bool,
         debug: StudioDebugInput.Source?, muted: Bool) throws {
        usesMicrophone = debug == nil
        // The lanes play in stereo: a stereo clip on both sides, a mono one in the middle.
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: transport.rate, channels: 2, interleaved: false)!
        source = AVAudioSourceNode(format: format) { _, timestamp, frameCount, data -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(data)
            guard let out = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            let host = timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : mach_absolute_time()
            transport.render(out, right: right, count: Int(frameCount), host: host)
            for b in buffers.indices.dropFirst(2) {
                buffers[b].mData?.assumingMemoryBound(to: Float.self).update(from: out, count: Int(frameCount))
            }
            return noErr
        }
        engine.attach(source)
        try engine.connectNode(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = muted ? 0 : 1
        // What plays, for the level and the dots while playing, with its channels mixed.
        try source.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { buffer, when in
            guard let samples = Self.mono(buffer) else { return }
            let host = when.isHostTimeValid ? when.hostTime : mach_absolute_time()
            samples.withUnsafeBufferPointer { outputMeter.take($0, host: host) }
        }

        if let debug {
            startFeeder(debug, pipeline: pipeline)
            return
        }
        let input = engine.inputNode
        if voiceIsolation {
            try input.setVoiceProcessingEnabled(true)
            // Voice processing would turn down the lanes that play during an overdub, so ducking is kept at its minimum.
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        // The channels that the input gives decide, not the ones asked for: an input that ignored the request records
        // in mono.
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw MicError.noInput }
        let channels = stereo && inputFormat.channelCount >= 2 ? 2 : 1
        inputChannels = channels
        let route = AVAudioSession.sharedInstance().currentRoute.inputs.first
        let source = route?.selectedDataSource
        log.notice("studio: input \(inputFormat.channelCount) channels at \(Int(inputFormat.sampleRate)) Hz, recording \(channels); port \(route?.portType.rawValue ?? "none", privacy: .public), source \(source?.dataSourceName ?? "none", privacy: .public), pattern \(source?.selectedPolarPattern?.rawValue ?? "none", privacy: .public), voice processing \(voiceIsolation)")
        pipeline.resetProbe()
        // The input goes straight into the main mixer, and its volume there is the headphones' monitor level. Behind a
        // mixer node of its own, the input's tap got no buffers at all on iOS 27, at any volume.
        try engine.connectNode(input, to: engine.mainMixerNode, format: inputFormat)
        input.volume = 0
        monitorsInput = true
        let inputRate = inputFormat.sampleRate
        let taps = StudioTapCount()
        tapCount = taps
        try input.installAudioTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, when in
            if taps.add() == 1 {
                log.notice("studio: first microphone buffer, \(buffer.frameLength) frames, \(buffer.format.channelCount) channels, interleaved \(buffer.format.isInterleaved), format \(buffer.format.commonFormat.rawValue)")
            }
            guard let samples = Self.samples(buffer, channels: channels) else {
                if taps.dropped() == 1 { log.error("studio: a microphone buffer couldn't be read") }
                return
            }
            let duration = Double(buffer.frameLength) / inputRate
            let host = when.isHostTimeValid ? when.hostTime : mach_absolute_time() &- StudioTransport.ticks(duration)
            pipeline.take(samples, channels: channels, rate: inputRate, host: host)
        }
    }

    func start() throws {
        engine.prepare()
        try engine.start()
        // What the microphone delivered in the first seconds, for a recording that stays empty.
        let engine = engine
        let taps = tapCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            let session = AVAudioSession.sharedInstance()
            log.notice("studio: 3 s after the start: engine running \(engine.isRunning), \(taps?.count ?? -1) microphone buffers, category \(session.category.rawValue, privacy: .public), input available \(session.isInputAvailable), permission \(AVAudioApplication.shared.recordPermission.rawValue), input \(engine.inputNode.outputFormat(forBus: 0).channelCount) channels at \(Int(engine.inputNode.outputFormat(forBus: 0).sampleRate)) Hz, output \(Int(engine.outputNode.outputFormat(forBus: 0).sampleRate)) Hz")
        }
    }

    func stop() {
        feeder?.cancel()
        feeder = nil
        source.removeTap(onBus: 0)
        if usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
    }

    var isRunning: Bool { engine.isRunning }

    /// The microphone in the headphones, 0 to turn it off.
    func setMonitor(_ volume: Float) {
        guard monitorsInput else { return }
        engine.inputNode.volume = volume
    }

    /// Plays the debug source into the pipeline as the microphone would, a block every 21 ms.
    private func startFeeder(_ debug: StudioDebugInput.Source, pipeline: StudioInputPipeline) {
        let block = 1024
        let interval = Double(block) / debug.rate
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "muskey.studio.debug-input", qos: .userInteractive))
        var position = 0
        var due = mach_absolute_time()
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(2))
        timer.setEventHandler {
            // Every block that is due by now, as a block captured in the interval before it.
            let now = mach_absolute_time()
            while due &+ StudioTransport.ticks(interval) <= now {
                var chunk = [Float](repeating: 0, count: block)
                for i in 0 ..< block {
                    if position >= debug.samples.count {
                        guard debug.loops, !debug.samples.isEmpty else { break }
                        position = 0
                    }
                    chunk[i] = debug.samples[position]
                    position += 1
                }
                pipeline.take(chunk, rate: debug.rate, host: due)
                due &+= StudioTransport.ticks(interval)
            }
        }
        timer.resume()
        feeder = timer
    }

    /// A tap's buffer of Float32 samples as `channels` channels: all of its channels mixed to one, or its first two
    /// interleaved, left first. A buffer of one channel asked for two has it in both.
    nonisolated static func samples(_ buffer: AVReadOnlyAudioPCMBuffer, channels: Int) -> [Float]? {
        guard channels > 1 else { return mono(buffer) }
        let count = buffer.frameLength
        let format = buffer.format
        let available = Int(format.channelCount)
        guard count > 0, available > 0, format.commonFormat == .pcmFormatFloat32 else { return nil }
        return buffer.withUnsafeAudioBufferList { list -> [Float]? in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            var out = [Float](repeating: 0, count: count * 2)
            for c in 0 ..< 2 {
                let from = min(c, available - 1)
                let data: UnsafePointer<Float>
                let stride: Int
                if format.isInterleaved {
                    guard let first = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return nil }
                    data = UnsafePointer(first + from)
                    stride = available
                } else {
                    guard from < buffers.count, let channel = buffers[from].mData?.assumingMemoryBound(to: Float.self) else { return nil }
                    data = UnsafePointer(channel)
                    stride = 1
                }
                for i in 0 ..< count { out[i * 2 + c] = data[i * stride] }
            }
            return out
        }
    }

    /// A tap's buffer of Float32 samples mixed to one channel.
    nonisolated static func mono(_ buffer: AVReadOnlyAudioPCMBuffer) -> [Float]? {
        let count = buffer.frameLength
        let format = buffer.format
        guard count > 0, format.commonFormat == .pcmFormatFloat32 else { return nil }
        let channels = Int(format.channelCount)
        return buffer.withUnsafeAudioBufferList { list -> [Float]? in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
            var out = [Float](repeating: 0, count: count)
            if format.isInterleaved {
                guard let data = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return nil }
                for c in 0 ..< channels { vDSP_vadd(out, 1, data + c, vDSP_Stride(channels), &out, 1, vDSP_Length(count)) }
            } else {
                for b in buffers.indices {
                    guard let data = buffers[b].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    vDSP_vadd(out, 1, data, 1, &out, 1, vDSP_Length(count))
                }
            }
            if channels > 1 {
                var scale = 1 / Float(channels)
                vDSP_vsmul(out, 1, &scale, &out, 1, vDSP_Length(count))
            }
            return out
        }
    }

    // MARK: Audio session

    /// Recording and playback together, out of the speaker unless headphones are on, AirPods included. AirPods that
    /// record in full bandwidth are offered as a microphone; without that support iOS ignores the option, and the
    /// call-quality Bluetooth profile, which would also lower the playback's quality, is never used.
    static func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .bluetoothHighQualityRecording])
        try? session.setPreferredSampleRate(48000)
        // Short buffers keep the microphone in the headphones close to the playing.
        try? session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
    }

    /// Asks the input in use for two channels, or lets it give its usual one, once the session is active. The built-in
    /// microphones record in stereo through a data source with the stereo polar pattern, as Apple's "Capturing stereo
    /// audio from built-in microphones" sets them up, with left and right placed by `orientation`, which stays as it is
    /// until the engine starts again, so it never changes during a recording. An audio interface is asked for two
    /// channels. Bluetooth microphones give one. Each preference is set only when it differs from the one in place,
    /// since a change reconfigures the route and the engine starts again after it.
    static func configureInput(stereo: Bool, orientation: AVAudioSession.StereoOrientation) {
        let session = AVAudioSession.sharedInstance()
        guard let current = session.currentRoute.inputs.first else { return }
        // The data sources are set through the port that availableInputs lists.
        let port = session.availableInputs?.first { $0.uid == current.uid } ?? current
        if port.portType == .builtInMic {
            let sources = port.dataSources ?? []
            if stereo, let source = stereoSource(sources) {
                do {
                    if source.preferredPolarPattern != .stereo { try source.setPreferredPolarPattern(.stereo) }
                    if port.preferredDataSource?.dataSourceID != source.dataSourceID { try port.setPreferredDataSource(source) }
                    if session.preferredInputOrientation != orientation { try session.setPreferredInputOrientation(orientation) }
                } catch {
                    log.error("studio: stereo couldn't be set up: \(error.localizedDescription, privacy: .public)")
                }
            } else {
                // Mono: the microphones as iOS sets them up for one channel.
                for source in sources where source.preferredPolarPattern == .stereo { try? source.setPreferredPolarPattern(nil) }
                if port.preferredDataSource != nil { try? port.setPreferredDataSource(nil) }
            }
        } else if stereo, !isBluetooth(port), session.maximumInputNumberOfChannels >= 2, session.preferredInputNumberOfChannels != 2 {
            do { try session.setPreferredInputNumberOfChannels(2) } catch {
                log.error("studio: two input channels couldn't be set: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The input in use can record two channels: the built-in microphones through a data source that has the stereo
    /// polar pattern, or a wired input such as an audio interface with two channels or more. Bluetooth microphones
    /// record one.
    static var offersStereo: Bool {
        let session = AVAudioSession.sharedInstance()
        guard let current = session.currentRoute.inputs.first else { return false }
        if current.portType == .builtInMic {
            let port = session.availableInputs?.first { $0.uid == current.uid } ?? current
            return stereoSource(port.dataSources ?? []) != nil
        }
        return !isBluetooth(current) && session.maximumInputNumberOfChannels >= 2
    }

    /// The built-in data source that records in stereo: the front one, which faces the person who looks at the screen,
    /// then the back one, then any other.
    private static func stereoSource(_ sources: [AVAudioSessionDataSourceDescription]) -> AVAudioSessionDataSourceDescription? {
        let stereo = sources.filter { $0.supportedPolarPatterns?.contains(.stereo) == true }
        return stereo.first { $0.orientation == .front } ?? stereo.first { $0.orientation == .back } ?? stereo.first
    }

    /// AirPods that record in full bandwidth have the Bluetooth microphone extension, whatever their port type.
    private static func isBluetooth(_ port: AVAudioSessionPortDescription) -> Bool {
        [.bluetoothHFP, .bluetoothLE, .bluetoothA2DP].contains(port.portType) || port.bluetoothMicrophoneExtension != nil
    }

    /// How the screen is turned, which places left and right for the built-in microphones' stereo. The iPhone's recording
    /// screen stays upright; an iPad's turns every way.
    static var inputOrientation: AVAudioSession.StereoOrientation {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        switch scene?.effectiveGeometry.interfaceOrientation {
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .portrait
        }
    }

    /// The player's session, as the microphone recording leaves it.
    static func restoreSession() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
    }

    static var sessionRate: Double {
        let rate = AVAudioSession.sharedInstance().sampleRate
        return rate > 0 ? rate : 48000
    }

    /// Headphones of any kind are the output, so the microphone can play into them without feedback.
    static var headphones: Bool {
        let kinds: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { kinds.contains($0.portType) }
    }

    /// From the moment a sound is played to the moment the microphone's answer to it is captured: the output's and the
    /// input's latency, and one I/O buffer.
    static var roundTrip: TimeInterval {
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--studio-latency=") }),
           let seconds = Double(argument.dropFirst("--studio-latency=".count)) {
            return seconds
        }
        let session = AVAudioSession.sharedInstance()
        return session.inputLatency + session.outputLatency + session.ioBufferDuration
    }
}

/// Counts the microphone's buffers from its tap's thread, for the log of a recording that stays empty.
final class StudioTapCount: @unchecked Sendable {
    private let lock = NSLock()
    private var buffers = 0
    private var unreadable = 0

    var count: Int { lock.withLock { buffers } }

    /// Returns the count with this buffer.
    func add() -> Int { lock.withLock { buffers += 1; return buffers } }

    /// Returns the count of buffers that couldn't be read, with this one.
    func dropped() -> Int { lock.withLock { unreadable += 1; return unreadable } }
}
