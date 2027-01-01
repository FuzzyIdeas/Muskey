import AVFoundation
import MediaPlayer
import OSLog
import SwiftUI

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Volume")

/// Play or Pause with the volume as a ring around it, this device's or the one of the Apple TV that plays the song: a slide up or down on the button changes the volume, for
/// an iPhone or iPad on a stand, where the volume buttons are awkward to press. The ring is faint until a finger slides
/// or a volume button is pressed.
///
/// A tap acts when the finger lifts, since the first moment of a touch can still become a slide.
struct VolumeOrb: View {
    @Environment(AppModel.self) private var model
    /// This face is on screen and its page doesn't turn.
    @Environment(\.pageGlass) private var settled
    @Environment(\.isEnabled) private var enabled
    let systemImage: String
    let label: String
    let identifier: String
    var size: CGFloat = 56
    var busy = false
    let action: () -> Void

    @State private var press: Press?
    /// The ring stays bright for a moment after a slide, and after a press of a volume button.
    @State private var lit = false
    @State private var fading: Task<Void, Never>?

    private struct Press {
        /// Nil while the touch can still be a tap.
        var slide: VolumeSlide?
        /// How far the finger is above the place where it landed.
        var rise: CGFloat = 0
    }

    /// Travel before a touch becomes a slide. More than on an instrument, so a tap in a hurry still plays or pauses.
    private static let slack: CGFloat = 12

    var body: some View {
        let volume = SystemVolume.shared
        let held = PlayerTestHooks.volumeRise
        let bright = press?.slide != nil || volume.sliding || lit || held != nil
        OrbGlyph(systemImage: systemImage, size: size)
            .opacity(busy || !enabled ? 0.5 : 1)
            .background { Orb(color: Color(Theme.honey), pressed: press != nil, busy: busy, dimmed: !enabled, glow: 14) }
            .overlay { VolumeRing(level: volume.level, bright: bright).padding(-7.5) }
            .overlay {
                if bright {
                    // Over the finger, which covers the button and then the room above it.
                    VolumeReadout(level: volume.level)
                        .offset(y: -size / 2 - 38 - max(0, held ?? press?.rise ?? 0))
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: bright)
            .contentShape(.circle)
            .gesture(InstrumentTouch(scrolls: false, circle: size, moved: moved, ended: ended))
            // While a TV plays, `TVVolumeKeys` has the control.
            .background { if settled, !model.recordingScreen, volume.tvLevel == nil { VolumeLink() } }
            .onAppear { volume.read() }
            .onChange(of: volume.presses) { light() }
            .onChange(of: volume.sliding) { _, sliding in if !sliding { light() } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue("Volume \(VolumeReadout.text(volume.level))")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(identifier)
            .accessibilityAction { action() }
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: volume.set(volume.level + SystemVolume.step)
                case .decrement: volume.set(volume.level - SystemVolume.step)
                @unknown default: break
                }
            }
    }

    private func moved(from start: CGFloat, to y: CGFloat) {
        var current = press ?? Press()
        // Counts from here, so the volume doesn't jump as the slide begins.
        if current.slide == nil, abs(y - start) >= Self.slack { current.slide = VolumeSlide(from: y) }
        current.rise = start - y
        press = current
        current.slide?.moved(to: y)
    }

    private func ended(lifted: Bool) {
        guard let last = press else { return }
        press = nil
        if last.slide != nil {
            light()
        } else if lifted {
            action()
        }
    }

    private func light() {
        lit = true
        fading?.cancel()
        fading = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            lit = false
        }
    }
}

/// Three quarters of a circle, open at the bottom, like the rings of the instruments.
private struct VolumeRing: View {
    let level: Double
    let bright: Bool

    var body: some View {
        let style = StrokeStyle(lineWidth: bright ? 6 : 3, lineCap: .round)
        ZStack {
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(Theme.ink.opacity(bright ? 0.16 : 0.07), style: style)
            Circle()
                .trim(from: 0, to: 0.75 * level)
                .stroke(Theme.ink.opacity(bright ? 0.95 : 0.22), style: style)
        }
        .rotationEffect(.degrees(135))
        .allowsHitTesting(false)
    }
}

/// The volume over Play.
private struct VolumeReadout: View {
    let level: Double

    static func text(_ level: Double) -> String { "\(Int((level * 100).rounded()))%" }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: level > 0 ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 20)
            Text(Self.text(level))
                .font(Theme.font(16, .bold))
                .monospacedDigit()
        }
        .foregroundStyle(Theme.ink)
        .padding(.leading, 10)
        .padding(.trailing, 13)
        .frame(height: 34)
        .background(Theme.fill, in: .capsule)
        .background(Theme.card, in: .capsule)
        // The dock of an iPad has the card's colour too.
        .overlay { Capsule().strokeBorder(Theme.ink.opacity(0.12), lineWidth: 1) }
        .shadow(color: .black.opacity(0.22), radius: 10, y: 3)
        .fixedSize()
        .allowsHitTesting(false)
    }
}

/// The system's volume control, one point large behind Play. It is in the window only while the ring can be seen, since
/// iOS leaves out its own volume display while it is there.
struct VolumeLink: View {
    var body: some View {
        Control()
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private struct Control: UIViewRepresentable {
        func makeUIView(context: Context) -> MPVolumeView {
            let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
            SystemVolume.shared.control = view
            return view
        }

        func updateUIView(_: MPVolumeView, context: Context) {}
    }
}

/// This device's volume, the one that its buttons change. Apps read it from the audio session, and iOS lets them change
/// it only through the slider of an `MPVolumeView`. The simulator has no such slider, and there the level is only a
/// number.
@MainActor
@Observable
final class SystemVolume {
    static let shared = SystemVolume()

    /// One press of a volume button.
    static let step = 1.0 / 16

    /// This device's volume, from 0 to 1.
    private var own: Double
    /// The volume of the Apple TV that plays the song, while its Mac can set it. The ring, the slides and the volume buttons
    /// are then about the TV.
    private(set) var tvLevel: Double?
    @ObservationIgnored private var sendToTV: ((Double) -> Void)?
    /// This device's volume from before the TV's, when it had no room for a press of a button up or down.
    @ObservationIgnored private var kept: Double?
    /// The volume that the ring shows.
    var level: Double { tvLevel ?? own }
    /// How many times something other than `set` changed the volume.
    private(set) var presses = 0
    /// A finger beside the record changes the volume (`VolumeSlideRecognizer`).
    var sliding = false

    @ObservationIgnored weak var control: MPVolumeView?
    /// The ring around Play is on screen, with the control that sets the volume.
    var reachable: Bool { control?.window != nil }
    @ObservationIgnored private var watch: NSKeyValueObservation?
    /// The session reports a change a moment after it is made, so its reports wait until a slide has settled.
    @ObservationIgnored private var settling: Task<Void, Never>?

    private init() {
        #if targetEnvironment(simulator)
            own = 0.6
        #else
            own = Double(AVAudioSession.sharedInstance().outputVolume)
            watch = AVAudioSession.sharedInstance().observe(\.outputVolume) { [weak self] _, _ in
                Task { @MainActor in self?.reported() }
            }
        #endif
    }

    private func reported() {
        guard settling == nil else { return }
        if tvLevel != nil { return pressedForTV(heard: Double(AVAudioSession.sharedInstance().outputVolume)) }
        let before = level
        read()
        if level != before { presses += 1 }
    }

    func read() {
        #if !targetEnvironment(simulator)
            let heard = Double(AVAudioSession.sharedInstance().outputVolume)
            if tvLevel == nil, heard != own { own = heard }
        #endif
    }

    func set(_ wanted: Double) {
        let next = max(0, min(1, wanted))
        if tvLevel != nil {
            tvLevel = next
            sendToTV?(next)
            return
        }
        own = next
        setDevice(next)
    }

    // MARK: The Apple TV's volume

    /// The ring shows the TV's volume from now on, and `send` sets it.
    func showTV(_ level: Double, send: @escaping (Double) -> Void) {
        sendToTV = send
        guard tvLevel != level else { return }
        let first = tvLevel == nil
        tvLevel = level
        guard first else { return }
        // iOS reports a press only when it changes this device's volume, which stays one press away from both ends.
        let room = max(Self.step, min(1 - Self.step, own))
        guard room != own else { return }
        kept = own
        own = room
        Task { [weak self] in
            // The control that sets it comes into the window with the TV's volume.
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, self.tvLevel != nil else { return }
            self.setDevice(room)
        }
    }

    func leaveTV() {
        guard tvLevel != nil else { return }
        if let kept {
            own = kept
            setDevice(kept)
        }
        kept = nil
        tvLevel = nil
        sendToTV = nil
    }

    /// A volume button changed this device's volume: the TV's moves one step that way, and this device's goes back.
    func pressedForTV(heard: Double) {
        guard let tv = tvLevel, abs(heard - own) > 0.001 else { return }
        set(tv + (heard > own ? Self.step : -Self.step))
        presses += 1
        setDevice(own)
    }

    private func setDevice(_ level: Double) {
        #if !targetEnvironment(simulator)
            if let slider = control?.subviews.lazy.compactMap({ $0 as? UISlider }).first {
                slider.setValue(Float(level), animated: false)
                slider.sendActions(for: .valueChanged)
            } else {
                log.error("the volume can't be set: \(self.control == nil ? "no volume view" : "the volume view has no slider", privacy: .public)")
            }
            // While a TV plays, the next press counts at once.
            settling?.cancel()
            settling = nil
            guard tvLevel == nil else { return }
            settling = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.5))
                guard let self, !Task.isCancelled else { return }
                self.settling = nil
                self.read()
            }
        #endif
    }
}
