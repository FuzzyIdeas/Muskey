import SwiftUI

/// Add a Link while the search bar at the bottom doesn't hold a link: what a link adds and the Paste button, in place of
/// the songs. A pasted link fills the bar, and the songs face shows what the link holds.
struct SongsLinkPrompt: View {
    let state: SongsState

    #if APPSTORE
        static let subtitle: LocalizedStringKey = "Download MP3, AAC or FLAC files to your library from a link"
        static let noLink: LocalizedStringKey = "No link to an MP3, AAC or FLAC file"
    #else
        static let subtitle: LocalizedStringKey = "Play or download songs to your library from a YouTube or Spotify link"
        static let noLink: LocalizedStringKey = "No link found"
    #endif

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: SongsFloatingControls.linkSymbol)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(SongsPalette.honeyInk)
                .frame(width: 64, height: 64)
                .background(SongsPalette.honey, in: .circle)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text("Add a Link")
                .themeFont(24, .bold)
                .foregroundStyle(Theme.ink)
            Text(Self.subtitle)
                .themeFont(15)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            // The system's button reads the clipboard only when it is tapped, so iOS doesn't ask to allow pasting.
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
                Task { @MainActor in state.query = text }
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(SongsPalette.honey)
            .padding(.top, 8)
            .accessibilityIdentifier("link-paste")
            if !state.query.isEmpty {
                Text(Self.noLink)
                    .themeFont(13, .semibold)
                    .foregroundStyle(Theme.failedText)
                    .accessibilityIdentifier("link-none")
            }
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, SongsEmpty.controls)
        .background(Theme.background)
        .contentShape(Rectangle())
        .onTapGesture {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        // A container of its own, or SwiftUI hands its identifier to every child and the Paste button loses its own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("link-prompt")
    }
}
