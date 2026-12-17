import SwiftUI

/// Settings > Help > Setup: pairing, the songs on the device, the Synced folder, Mac songs, the album view and links,
/// each with what it does.
struct HelpSetupPage: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    private var paired: Bool {
        _ = state.version
        return model.mac?.current != nil
    }

    var body: some View {
        List {
            topic("Mac") { SetupMacTopic(state: state) }
            topic("Songs on this iPhone") { SetupPhoneTopic() }
            topic("Synced folder") {
                if paired {
                    SetupSyncedTopic(state: state)
                } else {
                    SetupText("Pair a Mac first")
                }
            }
            topic("Mac songs") {
                MacSongsPicker()
                SetupText("While a Mac song plays, the Output button at the top of Now Playing picks where it is heard. Output is set to this \(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") each time Muskey opens.")
            }
            topic("Album view") {
                SetupText("Automatic shows the grid in A–Z and the vinyl cabinet in Smart and Random. Settings > Album view picks one for every order.")
            }
            topic("Links") {
                #if APPSTORE
                    SetupText("A link to an audio file pasted in Search downloads the song into the Muskey folder.")
                #else
                    SetupText("A YouTube or Spotify link pasted in Search, or shared to Muskey, shows its songs. Add Album saves a whole album with its tags and cover.")
                #endif
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .listSectionSpacing(14)
        .background(Theme.background)
        .themeFont(16, .medium)
        .foregroundStyle(Theme.ink)
        .navigationTitle("Setup")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func topic(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 14) { content() }
                .padding(.vertical, 8)
                .listRowBackground(Theme.card)
        } header: {
            SongsHeader(title)
        }
    }
}
