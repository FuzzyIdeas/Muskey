import AVFoundation
import MediaPlayer
import OSLog
import SwiftUI

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Volume")

/// Play or Pause with this device's volume as a ring around it: a slide up or down on the button changes the volume, for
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
        /// Where the slide counts from, on the screen.
        var y: CGFloat
        /// The volume when the slide started, or nil while the touch can still be a tap.
        var level: Double?
        /// How far the finger is above the place where it landed.
        var rise: CGFloat = 0
    }

    /// Travel before a touch becomes a slide. More than on an instrument, so a tap in a hurry still plays or pauses.
    private static let slack: CGFloat = 12
    /// Travel from silent to the full volume.
    private static let travel: CGFloat = 190

    var body: some View {
        let volume = SystemVolume.shared
        let held = PlayerTestHooks.volumeRise
        let bright = press?.level != nil || lit || held != nil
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
            .background { if settled, !model.recordingScreen { VolumeLink() } }
            .onAppear { volume.read() }
            .onChange(of: volume.presses) { light() }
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
        let volume = SystemVolume.shared
        var current = press ?? Press(y: start)
        if current.level == nil, abs(y - start) >= Self.slack {
            volume.read()
            current.level = volume.level
            // Counts from here, so the volume doesn't jump as the slide begins.
            current.y = y
        }
        current.rise = start - y
        press = current
        guard let level = current.level else { return }
        let before = volume.level
        let next = max(0, min(1, level + (current.y - y) / Self.travel))
        guard next != before else { return }
        volume.set(next)
        if Int(before * 20) != Int(next * 20) || next == 0 { Haptics.tick() }
    }

    private func ended(lifted: Bool) {
        guard let last = press else { return }
        press = nil
        if last.level != nil {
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
private struct VolumeLink: View {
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

    /// From 0 to 1.
    private(set) var level: Double
    /// How many times something other than `set` changed the volume.
    private(set) var presses = 0

    @ObservationIgnored weak var control: MPVolumeView?
    @ObservationIgnored private var watch: NSKeyValueObservation?
    /// The session reports a change a moment after it is made, so its reports wait until a slide has settled.
    @ObservationIgnored private var settling: Task<Void, Never>?

    private init() {
        #if targetEnvironment(simulator)
            level = 0.6
        #else
            level = Double(AVAudioSession.sharedInstance().outputVolume)
            watch = AVAudioSession.sharedInstance().observe(\.outputVolume) { [weak self] _, _ in
                Task { @MainActor in self?.reported() }
            }
        #endif
    }

    private func reported() {
        guard settling == nil else { return }
        let before = level
        read()
        if level != before { presses += 1 }
    }

    func read() {
        #if !targetEnvironment(simulator)
            let heard = Double(AVAudioSession.sharedInstance().outputVolume)
            if heard != level { level = heard }
        #endif
    }

    func set(_ wanted: Double) {
        level = max(0, min(1, wanted))
        #if !targetEnvironment(simulator)
            if let slider = control?.subviews.lazy.compactMap({ $0 as? UISlider }).first {
                slider.setValue(Float(level), animated: false)
                slider.sendActions(for: .valueChanged)
            } else {
                log.error("the volume can't be set: \(self.control == nil ? "no volume view" : "the volume view has no slider", privacy: .public)")
            }
            settling?.cancel()
            settling = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.5))
                guard let self, !Task.isCancelled else { return }
                self.settling = nil
                self.read()
            }
        #endif
    }
}
