import SwiftUI

/// The round glass button of the top row (Songs, Share), as in the web remote.
struct GlassCircleButton: View {
    let systemImage: String
    let label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .frame(width: 44, height: 44)
        }
        .faceGlass(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}
