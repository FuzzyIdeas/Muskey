import SwiftUI

/// The TV's one screen: the song that plays, or the wait for an iPhone to hand one over.
struct TVRootView: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let song = player.song {
                TVNowPlaying(song: song)
                    .transition(.opacity)
            } else {
                TVWaiting()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: player.song?.entry)
        // Nothing on the screen takes focus, so the screen itself takes the Siri Remote's play and pause.
        .focusable()
        .focusEffectDisabled()
        .onPlayPauseCommand { player.togglePlay() }
    }
}

struct TVWaiting: View {
    var body: some View {
        VStack(spacing: 32) {
            Image(systemName: "iphone")
                .font(.system(size: 120, weight: .light))
                .foregroundStyle(Theme.muted)
            Text("Waiting for an iPhone or iPad")
                .font(Theme.font(56, .bold))
                .foregroundStyle(Theme.ink)
            Text("Pick this Apple TV in the Output menu of Muskey on an iPhone or iPad")
                .font(Theme.font(32, .medium))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
        .padding(120)
    }
}

struct TVNowPlaying: View {
    @Environment(TVPlayer.self) private var player
    let song: TVHandoff.Song

    var body: some View {
        ZStack {
            // The cover, blurred over the whole screen, tints the background.
            if let cover = player.cover {
                Image(uiImage: cover)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 90)
                    .opacity(0.35)
                    .ignoresSafeArea()
            }
            HStack(spacing: 90) {
                TVCover(image: player.cover)
                    .frame(width: 640, height: 640)
                VStack(alignment: .leading, spacing: 18) {
                    Text(song.title)
                        .font(Theme.font(64, .bold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                    Text(subtitle)
                        .font(Theme.font(36, .medium))
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                    TVStatusLine()
                        .padding(.top, 8)
                    TVProgress()
                        .padding(.top, 48)
                }
                .frame(maxWidth: 860, alignment: .leading)
            }
            .padding(.horizontal, 120)
        }
    }

    private var subtitle: String {
        [song.artist, song.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct TVCover: View {
    let image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        ZStack {
            shape.fill(Theme.fill)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 160, weight: .light))
                    .foregroundStyle(Theme.muted)
            }
        }
        .clipShape(shape)
        .shadow(color: Theme.shadow, radius: 40, y: 20)
    }
}

/// What the TV does when it isn't just playing: a dot and a few words, red for a failure.
struct TVStatusLine: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        if let (text, failed) = status {
            HStack(spacing: 14) {
                Circle()
                    .fill(failed ? Theme.failed : Theme.muted)
                    .frame(width: 14, height: 14)
                Text(text)
                    .font(Theme.font(30, .semibold))
                    .foregroundStyle(failed ? Theme.failedText : Theme.muted)
            }
        }
    }

    private var status: (LocalizedStringKey, Bool)? {
        let mac = player.macName ?? "Mac"
        switch player.phase {
        case .waiting: return nil
        case .connecting: return ("Connecting to \(mac)", false)
        case .loading: return ("Loading", false)
        case .ready: return player.paused && !player.ended ? ("Paused", false) : nil
        case .failed(.macUnreachable): return ("\(mac) not reachable", true)
        case .failed(.unplayable): return ("Couldn't play the song", true)
        }
    }
}

struct TVProgress: View {
    @Environment(TVPlayer.self) private var player

    var body: some View {
        let duration = max(player.duration, 0)
        let position = min(player.position, duration > 0 ? duration : player.position)
        VStack(spacing: 16) {
            GeometryReader { box in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.fill)
                    Capsule()
                        .fill(Theme.honeyBar)
                        .frame(width: duration > 0 ? box.size.width * position / duration : 0)
                }
            }
            .frame(height: 10)
            HStack {
                Text(Self.time(position))
                Spacer()
                Text("-" + Self.time(max(0, duration - position)))
            }
            .font(Theme.font(28, .semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.muted)
        }
        .animation(.linear(duration: 0.5), value: player.position)
    }

    /// Minutes and seconds, with hours before them from an hour on.
    static func time(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
