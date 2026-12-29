import AudioToolbox
import AVFoundation
import MediaToolbox
import Synchronization

/// Changes the pitch and the stems of the song that Muskey Player plays, for a Mac where Muskey can't record the system's
/// audio and its pitch change can't hear the player. Apple's time-pitch unit shifts the sound by the cents that `pitch`
/// asks for, inside the player's audio mix. The stems that `stems` asks for take the song's place before that.
///
/// A song gets the tap only once it has to change, so the songs played as they are go out untouched. Once attached, the
/// tap stays with the song, and at 0 cents the unit passes the sound through.
///
/// The tap of a pitch change comes after AVPlayer's rate change, close to the moment that is heard. The place in the song
/// that AVPlayer gives for the samples there is a little off, by another amount after each seek. Before the rate change
/// it is exact, which the stems need, so their tap sits there (`early`).
final class PitchTap: @unchecked Sendable {
    let mixer = StemsMixer()
    /// What the tap gave to AVPlayer, for a phone that listens.
    let heard = HeardBlocks()
    /// The tap sits before the rate change, where the stems can play.
    let early: Bool
    /// The unit ran since the song got its tap. Before that, the sound doesn't go through it.
    private var shifted = false
    /// Read and written by the audio thread only, between `prepare` and `unprepare`.
    private var unit: AudioUnit?
    private var sampleTime: Float64 = 0
    private var appliedCents: Float = .nan
    /// The cents that the next render sets, as the bit pattern of a Float, written from the main thread.
    private let wantedCents = Atomic<UInt32>(0)
    /// Set by a seek: the unit drops the sound that it holds from before the move.
    private let resetWanted = Atomic<Bool>(false)

    var cents: Float {
        get { Float(bitPattern: wantedCents.load(ordering: .relaxed)) }
        set { wantedCents.store(newValue.bitPattern, ordering: .relaxed) }
    }

    func reset() { resetWanted.store(true, ordering: .relaxed) }

    init(cents: Float, early: Bool = false) {
        self.early = early
        self.cents = cents
    }

    /// The audio mix that runs the song's audio track through the tap.
    func mix(for asset: AVAsset) async -> AVAudioMix? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let tap = makeTap() else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    private func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in Unmanaged<PitchTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, maxFrames, format in PitchTap.of(tap).prepare(tap, maxFrames: maxFrames, format: format) },
            unprepare: { tap in PitchTap.of(tap).unprepare() },
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                PitchTap.of(tap).process(tap, frames: frames, buffers: buffers, framesOut: framesOut, flagsOut: flagsOut)
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                               early ? kMTAudioProcessingTapCreationFlag_PreEffects : kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged<PitchTap>.fromOpaque(callbacks.clientInfo!).release()
            FileHandle.standardError.write(Data("pitch tap failed (\(status))\n".utf8))
            return nil
        }
        return tap
    }

    private static func of(_ tap: MTAudioProcessingTap) -> PitchTap {
        Unmanaged<PitchTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    /// The next samples of the song, with its stems in place of it when they play.
    private func pull(_ tap: MTAudioProcessingTap, frames: CMItemCount, into buffers: UnsafeMutablePointer<AudioBufferList>,
                      flags: UnsafeMutablePointer<MTAudioProcessingTapFlags>) -> (status: OSStatus, frames: CMItemCount) {
        var range = CMTimeRange(), got: CMItemCount = 0
        let status = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flags, &range, &got)
        if !pulled.isFinite, range.start.isNumeric { pulled = range.start.seconds }
        guard status == noErr, early, got > 0 else { return (status, got) }
        let list = UnsafeMutableAudioBufferListPointer(buffers)
        // AVPlayer hands out floats with a buffer for each channel. Any other format stays as it is.
        guard planar, !list.contains(where: { $0.mNumberChannels != 1 || $0.mData == nil }) else { return (status, got) }
        // The first buffer of a song that just opened has no place yet.
        mixer.process(list.map { $0.mData!.assumingMemoryBound(to: Float.self) }, count: got, at: range.start.isNumeric ? range.start.seconds : nil)
        return (status, got)
    }

    private var planar = false
    private var rate = 44100.0
    /// Where the samples of this round start in the song.
    private var pulled = Double.nan

    private func prepare(_ tap: MTAudioProcessingTap, maxFrames: CMItemCount, format: UnsafePointer<AudioStreamBasicDescription>) {
        let float = kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved
        planar = format.pointee.mFormatFlags & float == float && format.pointee.mBitsPerChannel == 32
        mixer.prepare(rate: format.pointee.mSampleRate, maxFrames: maxFrames)
        rate = format.pointee.mSampleRate
        heard.prepare(maxFrames: maxFrames)
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_FormatConverter, componentSubType: kAudioUnitSubType_NewTimePitch,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else { return }
        var made: AudioUnit?
        guard AudioComponentInstanceNew(component, &made) == noErr, let unit = made else { return }
        var stream = format.pointee
        let streamSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var frames = UInt32(maxFrames)
        var callback = AURenderCallbackStruct(
            inputProc: { refCon, _, _, _, frames, buffers in
                guard let buffers else { return kAudio_ParamError }
                let tap = Unmanaged<MTAudioProcessingTap>.fromOpaque(refCon).takeUnretainedValue()
                var flags = MTAudioProcessingTapFlags()
                return PitchTap.of(tap).pull(tap, frames: CMItemCount(frames), into: buffers, flags: &flags).status
            },
            inputProcRefCon: Unmanaged.passUnretained(tap).toOpaque()
        )
        let steps: [OSStatus] = [
            AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &stream, streamSize),
            AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &stream, streamSize),
            AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &frames, UInt32(MemoryLayout<UInt32>.size)),
            AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)),
            AudioUnitInitialize(unit),
        ]
        // A format that the unit doesn't take leaves the song as it is.
        if let failed = steps.first(where: { $0 != noErr }) {
            FileHandle.standardError.write(Data("pitch unit refused the song's format (\(failed))\n".utf8))
            AudioComponentInstanceDispose(unit)
            return
        }
        self.unit = unit
        sampleTime = 0
        appliedCents = .nan
    }

    private func unprepare() {
        guard let unit else { return }
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        self.unit = nil
    }

    private func process(
        _ tap: MTAudioProcessingTap, frames: CMItemCount, buffers: UnsafeMutablePointer<AudioBufferList>,
        framesOut: UnsafeMutablePointer<CMItemCount>, flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
    ) {
        pulled = .nan
        defer {
            if planar, HeardBlocks.wanted.load(ordering: .relaxed) {
                heard.add(buffers, frames: framesOut.pointee, start: pulled, rate: rate, early: early)
            }
        }
        guard let unit, shifted || cents != 0 else {
            framesOut.pointee = pull(tap, frames: frames, into: buffers, flags: flagsOut).frames
            return
        }
        shifted = true
        if resetWanted.exchange(false, ordering: .relaxed) {
            AudioUnitReset(unit, kAudioUnitScope_Global, 0)
        }
        let cents = self.cents
        if cents != appliedCents {
            appliedCents = cents
            AudioUnitSetParameter(unit, kNewTimePitchParam_Pitch, kAudioUnitScope_Global, 0, min(max(cents, -2400), 2400), 0)
        }
        var timestamp = AudioTimeStamp()
        timestamp.mFlags = .sampleTimeValid
        timestamp.mSampleTime = sampleTime
        var actionFlags = AudioUnitRenderActionFlags()
        let status = AudioUnitRender(unit, &actionFlags, &timestamp, 0, UInt32(frames), buffers)
        sampleTime += Float64(frames)
        framesOut.pointee = status == noErr ? frames : 0
    }
}
