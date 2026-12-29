import AudioToolbox
import CoreAudio
import Foundation
import OSLog

private let captureLog = Logger(subsystem: LOG_SUBSYSTEM, category: "AudioCapture")

struct TapError: Error, CustomStringConvertible {
    let step: String
    let status: OSStatus
    var description: String { "\(step) failed (\(status))" }
}

func check(_ status: OSStatus, _ step: String) throws {
    guard status == noErr else { throw TapError(step: step, status: status) }
}

/// Where the lyrics hear the song: the system's audio, or a file in the replay test.
protocol AudioTapping: AnyObject {
    var sampleRate: Double { get }
    func prepare() throws
    func start(onSamples: @escaping ([Float]) -> Void) throws
    func stop()
}

/// Everything the Mac is playing, mixed down to mono, through a Core Audio process tap.
/// A global tap needs no output device in the aggregate, so no microphone channels leak in.
/// Muskey's own output is left out, so a listen during a pitch change hears the song in its original key.
final class SystemAudioTap: AudioTapping {
    /// The Core Audio objects of one start. `stop` hands them to a teardown on `control` and takes a new set, so a
    /// teardown queued from `deinit` still reaches them, and a tap that starts on `control` fills them in there.
    private final class Devices: @unchecked Sendable {
        var tap = AudioObjectID(kAudioObjectUnknown)
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        var proc: AudioDeviceIOProcID?
    }

    private var devices = Devices()
    private let queue = DispatchQueue(label: "muskey.io", qos: .userInitiated)
    private(set) var sampleRate: Double = 48000

    /// Closed by `stop`, which returns before Core Audio has stopped the device: no samples are handed on after it.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var isOpen = true
        var open: Bool { lock.withLock { isOpen } }
        func close() { lock.withLock { isOpen = false } }
    }

    private var gate: Gate?
    /// Creating a tap and tearing it down are calls to coreaudiod, which usually answers in tens of milliseconds, but
    /// has kept the main thread of Muskey 1.5.0 waiting for over 30 seconds while it created an IO proc. The main thread
    /// doesn't wait for a teardown, since the HUD starts and stops a tap whenever it shows and hides, nor for a tap
    /// started with `startInBackground`. One serial queue runs them all, so a teardown always runs after the start that
    /// it undoes.
    private static let control = DispatchQueue(label: "muskey.io.control", qos: .userInitiated)

    /// Made on first use, which is on `control` for a tap started in the background, since finding Muskey's own
    /// process object is a call to coreaudiod too.
    private lazy var description = CATapDescription(stereoGlobalTapButExcludeProcesses: AudioProcess.own.map { [$0] } ?? [])

    /// Creates the tap and reads its format, so `sampleRate` is known before any audio arrives.
    func prepare() throws {
        sampleRate = try create(in: devices)
    }

    func start(onSamples: @escaping ([Float]) -> Void) throws {
        let gate = Gate()
        self.gate = gate
        try run(devices, gate: gate, onSamples: onSamples)
    }

    /// Creates and starts the tap on `control`, for a listen that nobody waits for, so the main thread never waits
    /// for coreaudiod. `make` gets the tap's sample rate and returns what takes its samples, which `completion` gets on
    /// the main thread. A `stop` before then tears down whatever was created.
    func startInBackground<Consumer>(
        make: @escaping (Double) -> Consumer,
        onSamples: @escaping (Consumer, [Float]) -> Void,
        completion: @escaping (Result<Consumer, Error>) -> Void
    ) {
        let gate = Gate()
        self.gate = gate
        let devices = devices
        Self.control.async { [self] in
            let result = Result<Consumer, Error> {
                guard gate.open else { throw TapError(step: "Stopped before it started", status: -1) }
                let rate = try create(in: devices)
                guard gate.open else { throw TapError(step: "Stopped before it started", status: -1) }
                let consumer = make(rate)
                try run(devices, gate: gate) { onSamples(consumer, $0) }
                return consumer
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Returns the tap's sample rate.
    private func create(in devices: Devices) throws -> Double {
        try AudioCapturePermission.require()
        description.uuid = UUID()
        description.isPrivate = true
        try check(AudioHardwareCreateProcessTap(description, &devices.tap), "Creating the process tap")

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        try check(AudioObjectGetPropertyData(devices.tap, &address, 0, nil, &size, &format), "Reading the tap format")
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32
        else { throw TapError(step: "Tap format is not Float32", status: -1) }
        return format.mSampleRate
    }

    private func run(_ devices: Devices, gate: Gate, onSamples: @escaping ([Float]) -> Void) throws {
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Muskey",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &devices.aggregate), "Creating the aggregate device")

        try check(AudioDeviceCreateIOProcIDWithBlock(&devices.proc, devices.aggregate, queue) { _, input, _, _, _ in
            guard gate.open else { return }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            let channels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
            guard channels > 0, let first = buffers.first, first.mNumberChannels > 0 else { return }

            let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * Int(first.mNumberChannels))
            guard frames > 0 else { return }

            // Interleaved or not, every channel lands in the same mono frame.
            var mono = [Float](repeating: 0, count: frames)
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let stride = Int(buffer.mNumberChannels)
                let available = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * stride)
                for frame in 0 ..< min(frames, available) {
                    for channel in 0 ..< stride {
                        mono[frame] += data[frame * stride + channel]
                    }
                }
            }
            let scale = 1 / Float(channels)
            for i in mono.indices { mono[i] *= scale }
            onSamples(mono)
        }, "Creating the IO proc")

        try check(AudioDeviceStart(devices.aggregate, devices.proc), "Starting the aggregate device")
    }

    func stop() {
        gate?.close()
        gate = nil
        // The objects are read on `control`, where a tap started with `startInBackground` may still be creating them.
        let devices = devices
        self.devices = Devices()
        Self.control.async {
            if devices.aggregate != kAudioObjectUnknown {
                if let proc = devices.proc {
                    AudioDeviceStop(devices.aggregate, proc)
                    AudioDeviceDestroyIOProcID(devices.aggregate, proc)
                }
                AudioHardwareDestroyAggregateDevice(devices.aggregate)
            }
            if devices.tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(devices.tap) }
        }
    }

    deinit { stop() }
}

enum AudioProcess {
    /// Muskey's Core Audio process object, which a global tap leaves out to avoid hearing its own output.
    static var own: AudioObjectID? { object(for: getpid()) }

    /// The Core Audio process object of a running process, once it has played audio.
    static func object(for pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
}

/// System audio capture sits behind TCC's kTCCServiceAudioCapture, which has no public preflight API.
///
/// Without it, Muskey works with files and links only: Muskey Player plays them, their key is read from the file, and
/// Muskey Player changes their key, keeps their pitch at another tempo and plays their stems itself. Muskey asks for it only when a
/// feature that hears other apps is used, never at launch or for a file.
enum AudioCapturePermission {
    enum Status { case granted, denied, undetermined }

    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    private static let service = "kTCCServiceAudioCapture"

    /// `--audio-capture denied` or `--audio-capture undetermined` makes a dev build act as if macOS answered that, to
    /// test the files-only mode without touching the permission that the installed Muskey shares with it. A request
    /// then answers no without asking.
    private static let simulated: Status? = switch TestFlags.value("--audio-capture") {
    case "denied": .denied
    case "undetermined": .undetermined
    case "granted": .granted
    default: nil
    }

    static var status: Status { simulated ?? answer(for: service) }

    /// What macOS would answer for a privacy service that has no public check, without asking anyone.
    static func answer(for service: String) -> Status {
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
        guard let symbol = dlsym(tcc, "TCCAccessPreflight") else { return .undetermined }
        switch unsafeBitCast(symbol, to: Preflight.self)(service as CFString, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .undetermined
        }
    }

    static var granted: Bool { status == .granted }

    /// A tap made without the permission asks for it, so every tap checks it first: only a person using a feature that
    /// hears other apps makes Muskey ask.
    static func require() throws {
        guard granted else { throw TapError(step: "System audio recording is not allowed", status: -1) }
    }

    /// How often a feature asked, for `--player-stems`.
    nonisolated(unsafe) static var asked = 0

    static func request(_ completion: @escaping (Bool) -> Void) {
        asked += 1
        captureLog.notice("asking for System Audio Recording")
        if let simulated {
            captureLog.notice("System Audio Recording is simulated as \(String(describing: simulated), privacy: .public), answering \(simulated == .granted ? "allowed" : "not allowed", privacy: .public)")
            return DispatchQueue.main.async { completion(simulated == .granted) }
        }
        typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
        guard let symbol = dlsym(tcc, "TCCAccessRequest") else { return completion(true) }
        unsafeBitCast(symbol, to: Request.self)(service as CFString, nil) { granted in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: changed, object: nil)
                completion(granted)
            }
        }
    }

    /// Posted when a request was answered, and when Muskey becomes active with another answer than before, as after a
    /// change in System Settings.
    static let changed = Notification.Name("muskey.audioCapture.changed")
}
