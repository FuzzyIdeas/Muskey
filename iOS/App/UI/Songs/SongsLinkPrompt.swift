import SwiftUI

/// Add a Link while the search bar at the bottom doesn't hold a link: what a link adds and the Paste button, in place of
/// the songs, with the downloads that run under them. A pasted link fills the bar, and the songs face shows what the
/// link holds.
struct SongsLinkPrompt: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    #if APPSTORE
        static let subtitle: LocalizedStringKey = "Download MP3, AAC or FLAC files to your library from a link"
        static let noLink: LocalizedStringKey = "No link to an MP3, AAC or FLAC file"
    #else
        static let subtitle: LocalizedStringKey = "Play or download songs to your library from a YouTube or Spotify link"
        static let noLink: LocalizedStringKey = "No link found"
    #endif

    var body: some View {
        let downloads = SongsWork.downloads(model, state)
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 28) {
                    prompt
                    if !downloads.isEmpty { list(downloads) }
                }
                .padding(.top, 24)
                .padding(.bottom, SongsEmpty.controls + 24)
                // Centred while it fits, and scrolled once the downloads make it taller than the screen.
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.immediately)
        }
        .background(Theme.background)
        .animation(.snappy(duration: 0.25), value: downloads.map(\.id))
        // A container of its own, or SwiftUI hands its identifier to every child and the Paste button loses its own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("link-prompt")
    }

    /// The downloads that run, and the ones that failed, as in the songs face's pill.
    private func list(_ downloads: [SongsWork]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel(text: "Downloads")
                .padding(.horizontal, 4)
            VStack(spacing: 4) {
                ForEach(downloads) { work in
                    SongsWorkRow(work: work, count: 1, state: state) {
                        SongsWorkActions.open(work, model: model, state: state)
                    }
                    .frame(height: 52)
                    .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.fill.opacity(0.5), in: .rect(cornerRadius: 18))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 480)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("link-downloads")
    }

    private var prompt: some View {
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
        .contentShape(Rectangle())
        .onTapGesture {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }
}
