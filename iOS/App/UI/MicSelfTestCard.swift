import SwiftUI
import UIKit

/// Where the microphone test is, for the card that shows while it runs.
@MainActor @Observable
final class MicSelfTestProgress {
    private(set) var step = 0
    private(set) var total = 0
    private(set) var name = ""
    private(set) var sound = 0
    private(set) var silent = 0
    private(set) var done = false

    var finished: Int { sound + silent }

    func reset(total: Int) {
        step = 0
        self.total = total
        name = ""
        sound = 0
        silent = 0
        done = false
    }

    func begin(_ name: String) {
        step = min(step + 1, total)
        self.name = name
    }

    func end(sound heard: Bool) {
        if heard { sound += 1 } else { silent += 1 }
    }

    func finish() {
        name = ""
        done = true
    }
}

/// The card sits in a window of its own above the app's windows, so that it also shows over the recording screen,
/// Settings and any other sheet. Touches outside the card reach the app under it.
@MainActor
enum MicSelfTestCard {
    private static var window: UIWindow?

    static func show(_ progress: MicSelfTestProgress) {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let host = UIHostingController(rootView: MicSelfTestCardView(progress: progress, close: hide))
        host.view.backgroundColor = .clear
        let window = PassthroughWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = host
        window.isHidden = false
        self.window = window
    }

    static func hide() {
        window?.isHidden = true
        window = nil
    }
}

private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        return view === rootViewController?.view ? nil : view
    }
}

private struct MicSelfTestCardView: View {
    let progress: MicSelfTestProgress
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Microphone test")
                    .themeFont(17, .semibold)
                    .foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Pill(text: progress.done ? "Done" : "\(progress.step) of \(progress.total)")
                Button(action: close) {
                    Image(systemName: "xmark")
                        .symbolFont(13, .bold)
                        .foregroundStyle(Theme.ink)
                        .frame(width: 30, height: 30)
                        .background(Theme.fill, in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            ProgressView(value: Double(progress.finished), total: Double(max(progress.total, 1)))
                .tint(Theme.ink)
            if !progress.name.isEmpty {
                Text(verbatim: progress.name)
                    .themeFont(13)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 6) {
                Pill(text: "Sound \(progress.sound)")
                Pill(text: "Silent \(progress.silent)")
            }
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.easeOut(duration: 0.2), value: progress.done)
    }
}
