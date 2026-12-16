import Foundation

/// `--title-model-selftest`: invented titles of videos, named by the language model and by the rules side by side, to
/// see what the model changes. The model is asked about each one again, without the answers kept from downloads, and
/// nothing is kept.
enum TitleModelSelfTest {
    static let videos: [TitleModel.Video] = [
        .init(title: "Mira Vale - Low Tide (Official Video)", channel: "Mira Vale"),
        .init(title: "LOW TIDE | Mira Vale | Harbour Sessions", channel: "Northside TV"),
        .init(title: "Summer Groove Backing Track in A minor", channel: "Riverton Radio"),
        .init(title: "Summer Groove Backing Track in A minor | Jam Track", channel: "Riverton Radio"),
        .init(title: "Slow Blues Backing Track in E (70 bpm)", channel: "Riverton Radio"),
        .init(title: "Drum Loop 90 BPM Hip Hop", channel: "Riverton Radio"),
        // An en dash, as some channels write it.
        .init(title: "Mira Vale & June Harlow \u{2013} Night Ferry [Lyrics]", channel: "Lyric Lantern"),
        .init(title: "Night Ferry (feat. June Harlow) - Mira Vale", channel: "Mira Vale"),
        .init(title: "Night Ferry - Mira Vale (Karaoke Version)", channel: "Sing Along Studio"),
        .init(title: "Mira Vale - Marea de seară (Videoclip Oficial)", channel: "Mira Vale"),
        .init(title: "June Harlow cântă Noapte albă, live la Radio Riverton", channel: "Riverton Radio"),
        .init(title: "Low Tide", channel: "MiraValeVEVO"),
        .init(title: "Paper Lanterns", channel: "June Harlow - Topic"),
        .init(title: "June Harlow - Slow Signal (Acoustic) | Live at the Dome", channel: "Northside TV"),
        .init(title: "Mira Vale: Night Ferry (Live on Northside TV)", channel: "Northside TV"),
        .init(title: "Low Tide - Remastered", channel: "Mira Vale - Topic", track: "Low Tide", artist: "Mira Vale"),
    ]

    static func runAll() -> Never {
        Task.detached {
            print(TitleModel.describeModels())
            print("")
            for video in videos {
                let started = Date()
                let outcome = video.named ? .rejected("the site names the track and the artist, the model isn't asked") : await TitleModel.ask(video)
                let seconds = Date().timeIntervalSince(started)
                let rules = AlbumNames.song(title: video.title, channel: video.channel)
                print("\(video.title)   [channel: \(video.channel ?? "none")]")
                print("  model  \(describe(outcome))\(String(format: "   %.1f s", seconds))")
                print("  rules  \(rules.artist ?? "no artist") / \(rules.title)")
            }
            exit(0)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(600))
        exit(2)
    }

    static func describe(_ outcome: TitleModel.Outcome) -> String {
        switch outcome {
        case let .names(names): "\(names.artist ?? "no artist") / \(names.title)\(names.song ? "" : ", no song") (\(names.model))"
        case let .rejected(reason): "rejected: \(reason)"
        case let .unavailable(reason): "unavailable: \(reason)"
        case let .timedOut(model): "\(model) didn't answer in time"
        case let .failed(reason): "failed: \(reason)"
        }
    }
}
