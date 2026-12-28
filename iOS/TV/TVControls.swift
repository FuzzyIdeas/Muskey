import Observation
import SwiftUI

/// What the Siri Remote focuses on Now Playing: the record (or the lyrics in its place), a control of the row under
/// the title, or the waveform.
enum TVFocus: Hashable {
    case record, waveform
    // The row of controls.
    case previous, next, shuffle, dislike, like, lyrics, timing, vocals, loop, key, tempo, instruments
    // The Key row.
    case keyDown, keyCircle, keyUp, lockKey
    // The Tempo row.
    case tempoStep(Int), tempoValue, lockTempo
    // The Timing row.
    case earlier, timingValue, later
    // The Instruments row.
    case stem(Stem), playAll, lockInstruments

    /// For `--mock-focus=<name>`: `record`, `waveform`, a control of the row (`key`, `vocals`…), `keyCircle`,
    /// `tempoValue`, `tempo-5`, `tempo+1`, `stem-vocals`, `playAll`, `lockKey`…
    init?(mock: String) {
        if mock.hasPrefix("stem-") {
            guard let stem = Stem.allCases.first(where: { $0.name.lowercased() == mock.dropFirst(5).lowercased() }) else { return nil }
            self = .stem(stem)
            return
        }
        if mock.hasPrefix("tempo"), let percent = Int(mock.dropFirst(5)) {
            self = .tempoStep(percent)
            return
        }
        let all: [TVFocus] = [.record, .waveform, .previous, .next, .shuffle, .dislike, .like, .lyrics, .timing, .earlier, .timingValue, .later, .vocals, .loop, .key, .tempo, .instruments, .keyDown,
                              .keyCircle, .keyUp, .lockKey, .tempoValue, .lockTempo, .playAll, .lockInstruments]
        guard let focus = all.first(where: { "\($0)" == mock }) else { return nil }
        self = focus
    }

    /// The row that holds the control, nil for the row of controls, the record and the waveform.
    var section: TVSection? {
        switch self {
        case .keyDown, .keyCircle, .keyUp, .lockKey: .key
        case .tempoStep, .tempoValue, .lockTempo: .tempo
        case .earlier, .timingValue, .later: .timing
        case .stem, .playAll, .lockInstruments: .instruments
        default: nil
        }
    }

    /// The value that a click up or down on the Siri Remote changes while the control is focused, instead of moving the
    /// focus. Key, Tempo and Timing do it in the row of controls too.
    var adjusts: Bool {
        switch self {
        case .key, .keyCircle, .tempo, .tempoValue, .timing, .timingValue, .stem: true
        default: false
        }
    }
}

/// The rows that Key, Tempo and Instruments open in place of the row of controls, until Back.
enum TVSection: String {
    case key, tempo, timing, instruments

    /// The control that a row opens on: the one that up and down change.
    var first: TVFocus {
        switch self {
        case .key: .keyCircle
        case .tempo: .tempoValue
        case .timing: .timingValue
        case .instruments: .stem(.vocals)
        }
    }

    /// The control of the row of controls that opened it, which takes the focus again after Back.
    var opener: TVFocus {
        switch self {
        case .key: .key
        case .tempo: .tempo
        case .timing: .timing
        case .instruments: .instruments
        }
    }
}

/// Where the Siri Remote is on Now Playing, for the recognizers on the window (TVRemote.swift), which act only on the
/// record, the waveform and a value that up and down change.
@MainActor @Observable
final class TVRemoteState {
    /// The focused control, as SwiftUI's focus has it.
    var focus: TVFocus?
    /// The row that Key, Tempo or Instruments opened.
    var section: TVSection?
    /// A swipe up or down changes the focused instrument's volume.
    var sliding = false
    /// The clicks on the key that hit an octave from the song's key, which shake it (`TVKeyControl`).
    var keyShakes = 0
    /// The record is turned over to the songs of its album, and the highlighted song of them.
    var tracks = false
    var track = 0

    var area: TVRemoteGestureView.Area {
        guard let focus else { return .none }
        if section == nil, focus == .record { return tracks ? .tracks : .record }
        if section == nil, focus == .waveform { return .waveform }
        return focus.adjusts ? .adjust : .none
    }
}

extension View {
    /// Draws a view of the iPhone's size `scale` times larger, in the room of the larger size: the iPhone's controls keep
    /// their proportions and read from a sofa.
    func magnified(_ scale: CGFloat = TVControlStyle.scale) -> some View {
        Magnified(scale: scale) { scaleEffect(scale) }
    }
}

private struct Magnified: Layout {
    let scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(ProposedViewSize(width: proposal.width.map { $0 / scale }, height: proposal.height.map { $0 / scale }))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: ProposedViewSize(width: bounds.width / scale, height: bounds.height / scale))
    }
}

/// A control of Now Playing on the TV: the iPhone's face of the control, drawn larger, which grows and lifts on a
/// light plate while it is focused, with its name under it.
struct TVControlStyle: ButtonStyle {
    /// How much larger than on the iPhone the controls are drawn, for a screen read from a sofa.
    static let scale: CGFloat = 2

    enum Plate { case circle, capsule, rounded(CGFloat) }

    var caption: String?
    var plate = Plate.circle
    /// How far the plate reaches out of the face.
    var inset: CGFloat = -14
    /// Dimmed as disabled. Nil reads whether the button is enabled.
    var dimmed: Bool?

    func makeBody(configuration: Configuration) -> some View {
        TVControlBody(configuration: configuration, caption: caption, plate: plate, inset: inset, dimmed: dimmed)
    }
}

private struct TVControlBody: View {
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    let configuration: ButtonStyleConfiguration
    let caption: String?
    let plate: TVControlStyle.Plate
    let inset: CGFloat
    let dimmed: Bool?

    var body: some View {
        configuration.label
            .opacity(dimmed ?? !enabled ? 0.35 : 1)
            .background {
                plateShape
                    .fill(Theme.ink.opacity(focused ? 0.2 : 0))
                    .padding(inset)
            }
            .scaleEffect(focused ? (configuration.isPressed ? 1.06 : 1.12) : 1)
            .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 24, y: 14)
            .overlay(alignment: .bottom) {
                if focused, let caption {
                    // Under the control, hanging out of its frame, so the row keeps its height.
                    Text(caption)
                        .font(Theme.font(28, .semibold))
                        .foregroundStyle(Theme.ink)
                        .fixedSize()
                        .frame(height: 0, alignment: .top)
                        .offset(y: 22)
                        .transition(.opacity)
                }
            }
            .animation(.snappy(duration: 0.2), value: focused)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
    }

    private var plateShape: AnyShape {
        switch plate {
        case .circle: AnyShape(Circle())
        case .capsule: AnyShape(Capsule())
        case let .rounded(radius): AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }
}

/// A focusable control of Now Playing: the iPhone's `face`, drawn larger, with its name under it while it is focused.
struct TVControl<Face: View>: View {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.tvFocusLocked) private var locked
    @Environment(\.tvControlScale) private var scale
    var caption: String?
    var plate = TVControlStyle.Plate.circle
    var inset: CGFloat = -14
    let action: () -> Void
    let face: Face

    init(caption: String?, plate: TVControlStyle.Plate = .circle, inset: CGFloat = -14, action: @escaping () -> Void,
         @ViewBuilder face: () -> Face) {
        self.caption = caption
        self.plate = plate
        self.inset = inset
        self.action = action
        self.face = face()
    }

    var body: some View {
        Button(action: action) {
            face.magnified(scale)
        }
        .buttonStyle(TVControlStyle(caption: caption, plate: plate, inset: inset * scale / TVControlStyle.scale, dimmed: !enabled))
        // Unfocusable while another view takes the clicks and the swipes, and drawn as before.
        .disabled(locked)
    }
}

extension EnvironmentValues {
    /// The controls take no focus while another view takes the clicks and the swipes of the Siri Remote, such as the
    /// songs on the back of the record, so a click or a swipe there never also moves the focus to them.
    @Entry var tvFocusLocked = false
    /// How much larger than on the iPhone the controls of Now Playing are drawn: smaller under the enlarged lyrics.
    @Entry var tvControlScale = TVControlStyle.scale
}
