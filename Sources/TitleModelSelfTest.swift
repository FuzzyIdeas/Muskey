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

extension TitleModel {
    /// For `--selftest`: answers checked against the words of their inputs, without a model.
    static func selfTest(report: (Bool, String) -> Void) {
        let session = Video(title: "LOW TIDE | Mira Vale | Harbour Sessions", channel: "Northside TV")
        let backing = Video(title: "Summer Groove Backing Track in A minor | Jam Track", channel: "Riverton Radio")
        let vevo = Video(title: "Low Tide (Official Video)", channel: "MiraValeVEVO")
        let featured = Video(title: "Night Ferry (feat. June Harlow) - Mira Vale", channel: "Mira Vale")
        let romanian = Video(title: "Mira Vale - Marea de seară (Videoclip Oficial)", channel: "Mira Vale")
        let shouted = Video(title: "LOW TIDE - MIRA VALE", channel: nil)
        let cases: [(Video, Guess, Names?)] = [
            (session, Guess(artist: "Mira Vale", title: "Low Tide (Harbour Sessions)", song: true),
             Names(title: "Low Tide (Harbour Sessions)", artist: "Mira Vale", song: true, model: "test")),
            // A word that the title doesn't have, and a name that it doesn't have.
            (session, Guess(artist: "Mira Vale", title: "Low Tide (Live)", song: true), nil),
            (session, Guess(artist: "Ada Brook", title: "Low Tide", song: true), nil),
            (session, Guess(artist: "", title: "Low Tide", song: true), nil),
            (vevo, Guess(artist: "Mira Vale", title: "(Official Video)", song: true), nil),
            // A backing track is by its channel, whatever the model named.
            (backing, Guess(artist: "Summer Groove", title: "Summer Groove Backing Track in A minor", song: false),
             Names(title: "Summer Groove Backing Track in A minor", artist: "Riverton Radio", song: false, model: "test")),
            // A song from a show's channel that the model calls no song, or names by the channel, is named by the rules.
            (session, Guess(artist: "Northside TV", title: "Low Tide (Harbour Sessions)", song: false), nil),
            (Video(title: "June Harlow - Slow Signal (Acoustic)", channel: "Northside TV"), Guess(artist: "Northside TV", title: "Slow Signal (Acoustic)", song: true), nil),
            // The artist's own channel names a live version that the rules read as "Song - Artist".
            (Video(title: "Night Ferry - Live at the Dome", channel: "Mira Vale"), Guess(artist: "Mira Vale", title: "Night Ferry (Live at the Dome)", song: true),
             Names(title: "Night Ferry (Live at the Dome)", artist: "Mira Vale", song: true, model: "test")),
            (vevo, Guess(artist: "Mira Vale", title: "Low Tide (Official Video)", song: true), Names(title: "Low Tide", artist: "Mira Vale", song: true, model: "test")),
            (vevo, Guess(artist: "MiraValeVEVO", title: "Low Tide", song: true), Names(title: "Low Tide", artist: "MiraVale", song: true, model: "test")),
            (featured, Guess(artist: "Mira Vale", title: "Night Ferry (feat. June Harlow)", song: true),
             Names(title: "Night Ferry (feat. June Harlow)", artist: "Mira Vale", song: true, model: "test")),
            (featured, Guess(artist: "Mira Vale", title: "Night Ferry (ft. June Harlow)", song: true), nil),
            // Letters with diacritics have to stay as the title writes them.
            (romanian, Guess(artist: "Mira Vale", title: "Marea de seară (Videoclip Oficial)", song: true),
             Names(title: "Marea de seară", artist: "Mira Vale", song: true, model: "test")),
            (romanian, Guess(artist: "Mira Vale", title: "Marea de seara", song: true), nil),
            (shouted, Guess(artist: "MIRA VALE", title: "LOW TIDE", song: true), Names(title: "Low Tide", artist: "Mira Vale", song: true, model: "test")),
            // A karaoke version keeps its label when the model leaves it out.
            (Video(title: "Night Ferry - Mira Vale (Karaoke Version)", channel: "Sing Along Studio"), Guess(artist: "Mira Vale", title: "Night Ferry", song: true),
             Names(title: "Night Ferry (Karaoke Version)", artist: "Mira Vale", song: true, model: "test")),
            // Capitals that the model changed are written as the title writes them, and a name in capitals gets the
            // usual capitals.
            (romanian, Guess(artist: "MIRA VALE", title: "MAREA DE SEARĂ", song: true), Names(title: "Marea de seară", artist: "Mira Vale", song: true, model: "test")),
            (session, Guess(artist: "mira vale", title: "LOW TIDE (Harbour Sessions)", song: true),
             Names(title: "Low Tide (Harbour Sessions)", artist: "Mira Vale", song: true, model: "test")),
        ]
        let wrong = cases.filter { check($0.1, for: $0.0, model: "test") != $0.2 }.map { video, guess, _ in
            let names = check(guess, for: video, model: "test")
            return "\(guess.artist) / \(guess.title) → \(names.map { "\($0.artist ?? "nil") / \($0.title)" } ?? "rejected")"
        }
        report(wrong.isEmpty, "title model      \(cases.count) answers checked against their titles\(wrong.isEmpty ? "" : ", wrong: " + wrong.joined(separator: "; "))")

        let same = Video(title: "Mira Vale \u{2013} Low Tide!", channel: "mira vale").key == Video(title: "MIRA VALE - LOW TIDE", channel: "Mira Vale").key
        let other = Video(title: "Low Tide", channel: "Mira Vale").key != Video(title: "Low Tide", channel: "June Harlow").key
        let named = Video(title: "Low Tide - Remastered", channel: "Mira Vale - Topic", track: "Low Tide", artist: "Mira Vale").named
        report(same && other && named && joinedParts("AdaBrookVEVO") == ["Ada", "Brook", "VEVO"] && joinedParts("ABBA").isEmpty,
               "title model keys answers kept by their words, a site's track and artist kept, names joined by their capitals")
    }
}
