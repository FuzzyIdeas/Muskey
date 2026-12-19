import Foundation

/// `--title-model-selftest [file]`: titles of videos, named by the language model and by the rules side by side, to see
/// what the model changes. The model is asked about them again, the way an album is asked about, without the answers
/// kept from downloads, and nothing is kept. The titles are invented, or read from a file with a title and a channel
/// on each line, separated by a tab, and the track and the artist that the site names, when it names them.
///
/// The model is the one that Settings sets up, or with `--key-stdin` another one, without changing Settings:
///
///     printf '%s' "$KEY" | Muskey --title-model-selftest --key-stdin [--provider gemini|openai] [--server URL] [--model NAME]
enum TitleModelSelfTest {
    static let videos: [TitleModel.Video] = [
        .init(title: "Mira Vale - Low Tide (Official Video)", channel: "Mira Vale"),
        .init(title: "LOW TIDE | Mira Vale | Harbour Sessions", channel: "Northside TV"),
        .init(title: "Summer Groove Backing Track in A minor", channel: "Riverton Radio"),
        .init(title: "Summer Groove Backing Track in A minor | RVRT 412", channel: "Riverton Radio"),
        .init(title: "Slow Blues Backing Track in E (70 bpm)", channel: "Riverton Radio"),
        .init(title: "Drum Loop 90 BPM Hip Hop", channel: "Riverton Radio"),
        .init(title: "(FREE TAGLESS) Big Rapper Type Beat - Dark Harbour | G minor/114 BPM", channel: "Kilo Beats"),
        .init(title: "[107 BPM G Minor] Big Rapper Afroswing Type Beat ft. Lil Kilo Type Beat 2019 | PAPAYA | Kilo Beats", channel: "Kilo Beats"),
        .init(title: "Big Rapper Type Beat 2020 105bpm A minor", channel: "Kilo Beats"),
        .init(title: "A Minor Slow Soul Trap Beat Groove Jam Track \u{2746}", channel: "Riverton Radio"),
        .init(title: "A Minor Arabic Beat Backing Track", channel: "Riverton Radio - Topic"),
        .init(title: "Mystical Am (A minor) CHORD - Ambient Backing Track #33", channel: "Riverton Radio"),
        .init(title: "Lofi Hip Hop Backing Track - Rainy Window | 80 BPM", channel: "Kilo Beats"),
        .init(title: "Dark Trap Beat - Cold Streets | 140 BPM", channel: "Kilo Beats"),
        .init(title: "Night Drive - Neon Lights | Synthwave Backing Track", channel: "Kilo Beats"),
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

    /// The videos of the file named after the flag, or the invented ones.
    static func chosen() -> [TitleModel.Video] {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--title-model-selftest"), flag + 1 < arguments.count,
              !["--key-stdin", "--provider", "--server", "--model"].contains(arguments[flag + 1]),
              !arguments[flag + 1].hasPrefix("-"), let text = try? String(contentsOfFile: arguments[flag + 1], encoding: .utf8) else { return videos }
        return text.split(separator: "\n").map { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            func field(_ index: Int) -> String? { fields.count > index && !fields[index].isEmpty ? fields[index] : nil }
            return TitleModel.Video(title: fields[0], channel: field(1), track: field(2), artist: field(3))
        }
    }

    /// The endpoint of `--key-stdin`, with the key read from standard input, or nil for the one of Settings.
    static func givenEndpoint() -> LanguageEndpoint? {
        guard TestFlags.has("--key-stdin") else { return nil }
        let key = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = TestFlags.value("--provider").flatMap(LanguageEndpoint.Provider.init(name:)) ?? .gemini
        return LanguageEndpoint(provider: provider, server: TestFlags.value("--server") ?? "", model: TestFlags.value("--model") ?? provider.defaultModel, key: key)
    }

    static func runAll() -> Never {
        let endpoint = givenEndpoint()
        Task.detached {
            print(TitleModel.describeModels(endpoint))
            print("")
            let videos = chosen()
            let started = Date()
            let outcomes = await TitleModel.ask(videos, endpoint: endpoint)
            let seconds = Date().timeIntervalSince(started)
            for (video, outcome) in zip(videos, outcomes) {
                let rules = AlbumNames.song(title: video.title, channel: video.channel)
                print("\(video.title)   [channel: \(video.channel ?? "none")]")
                print("  sent   \(TitleModel.prepared(video))   (\(TitleModel.way(video)))")
                print("  model  \(describe(outcome))")
                print("  rules  \(rules.artist ?? "no artist") / \(rules.title)")
            }
            let perCall = TitleModel.perCall(endpoint ?? LanguageEndpoint.current)
            let picks = videos.filter { TitleModel.way($0) == .picked }.count
            let songs = videos.filter { TitleModel.way($0) == .song }.count
            let calls = (picks + perCall - 1) / perCall + (songs + perCall - 1) / perCall
            print(String(format: "\n%d videos in %d calls of up to %d, %.1f s", videos.count, calls, perCall, seconds))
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
            (session, Guess(artist: "Northside TV", title: "Low Tide", song: true), nil),
            (Video(title: "Low Tide ft. June Harlow", channel: "Mira Vale"), Guess(artist: "Mira Vale", title: "Low Tide (ft. June Harlow)", song: true),
             Names(title: "Low Tide (ft. June Harlow)", artist: "Mira Vale", song: true, model: "test")),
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
            // An answer all in capitals or all in lowercase is written as the title writes it, and a name in capitals
            // gets the usual capitals.
            (romanian, Guess(artist: "MIRA VALE", title: "MAREA DE SEARĂ", song: true), Names(title: "Marea de seară", artist: "Mira Vale", song: true, model: "test")),
            // A title that the video writes in capitals takes the model's capitals, which follow its language, and a
            // word that the title and the artist share keeps the capitals of each.
            (Video(title: "Corul Harbour - COLINDUL LUNII", channel: "Corul Harbour"), Guess(artist: "Corul Harbour", title: "Colindul lunii", song: true),
             Names(title: "Colindul lunii", artist: "Corul Harbour", song: true, model: "test")),
            (Video(title: "De demult", channel: "Corul de psalți"), Guess(artist: "Corul de psalți", title: "De demult", song: true),
             Names(title: "De demult", artist: "Corul de psalți", song: true, model: "test")),
            // An artist that names more than the channel, and a year or a note in brackets that the answer leaves out.
            (Video(title: "Ada Brook & Tom Reyes - Paper Moon", channel: "Ada Brook"), Guess(artist: "Ada Brook & Tom Reyes", title: "Paper Moon", song: true),
             Names(title: "Paper Moon", artist: "Ada Brook & Tom Reyes", song: true, model: "test")),
            (Video(title: "Paper Moon - Winter Lights Gala - 2023", channel: "Ada Brook"), Guess(artist: "Ada Brook", title: "Paper Moon (Winter Lights Gala)", song: true),
             Names(title: "Paper Moon (Winter Lights Gala)", artist: "Ada Brook", song: true, model: "test")),
            (Video(title: "Paper Moon (Colind)", channel: "Ada Brook"), Guess(artist: "Ada Brook", title: "Paper Moon", song: true),
             Names(title: "Paper Moon", artist: "Ada Brook", song: true, model: "test")),
            (Video(title: "Ada Brook, \"Paper Moon\" (original composition)", channel: "Ada Brook"), Guess(artist: "Ada Brook", title: "Paper Moon", song: true),
             Names(title: "Paper Moon", artist: "Ada Brook", song: true, model: "test")),
            (session, Guess(artist: "mira vale", title: "LOW TIDE (Harbour Sessions)", song: true),
             Names(title: "Low Tide (Harbour Sessions)", artist: "Mira Vale", song: true, model: "test")),
        ]
        let wrong = cases.filter { check($0.1, for: $0.0, model: "test") != $0.2 }.map { video, guess, _ in
            let names = check(guess, for: video, model: "test")
            return "\(guess.artist) / \(guess.title) → \(names.map { "\($0.artist ?? "nil") / \($0.title)" } ?? "rejected")"
        }
        report(wrong.isEmpty, "title model      \(cases.count) answers checked against their titles\(wrong.isEmpty ? "" : ", wrong: " + wrong.joined(separator: "; "))")

        // A backing track's title loses its key, tempo, tags, the artist that it imitates, a credit, a catalog number
        // and its channel before the model reads it. A song keeps its words, the key of a classical piece too.
        let cleaned: [(Video, String)] = [
            (Video(title: "(FREE TAGLESS) Big Rapper Type Beat - Dark Harbour | G minor/114 BPM", channel: "Kilo Beats"), "Dark Harbour"),
            (Video(title: "[107 BPM G Minor] Big Rapper Afroswing Type Beat ft. Lil Kilo Type Beat 2019 | PAPAYA | Kilo Beats", channel: "Kilo Beats"), "PAPAYA"),
            (Video(title: "Big Rapper Type Beat 2020 105bpm A minor", channel: "Kilo Beats"), "Big Rapper Type Beat"),
            (Video(title: "[FREE] Big Rapper Type Beat - Lost Signal (Prod. Kilo)", channel: "Kilo Beats"), "Lost Signal"),
            (Video(title: "Summer Groove Backing Track in A minor | RVRT 412", channel: "Riverton Radio"), "Summer Groove"),
            (Video(title: "A Minor Slow Soul Trap Beat Groove Jam Track \u{2746}", channel: "Riverton Radio"), "Slow Soul Trap Groove"),
            (Video(title: "A Minor Arabic Beat Backing Track", channel: "Riverton Radio - Topic"), "Arabic Beat"),
            (Video(title: "Chrome Instrumental Beat Backing Track in A Minor", channel: "Riverton Radio"), "Chrome Beat"),
            (Video(title: "Dreamy Lofi Hip Hop Beat Backing Track (A Minor) \u{2746}", channel: "Riverton Radio"), "Dreamy Lofi Hip Hop"),
            (Video(title: "Slow Blues Backing Track in E (70 bpm)", channel: "Riverton Radio"), "Slow Blues"),
            (Video(title: "Mystical Am (A minor) CHORD - Ambient Backing Track #33", channel: "Riverton Radio"), "Mystical - Ambient"),
            (Video(title: "Lofi Hip Hop Backing Track - Rainy Window | 80 BPM", channel: "Kilo Beats"), "Rainy Window - Lofi Hip Hop"),
            (Video(title: "Chill Modern Lofi/Nu-jazz Backing Track in A minor", channel: "Riverton Radio"), "Chill Modern Lofi/Nu-jazz"),
            (Video(title: "Groove Backing Track - Riverton Radio", channel: "Riverton Radio"), "Groove"),
            (Video(title: "Prelude in E minor - Riverton Quartet", channel: "Riverton Radio"), "Prelude in E minor - Riverton Quartet"),
            (Video(title: "Mira Vale - Low Tide \u{2746} (Official Video)", channel: "Mira Vale"), "Mira Vale - Low Tide (Official Video)"),
        ]
        let misread = cleaned.filter { prepared($0.0) != $0.1 }.map { "\(prepared($0.0)) for \($0.0.title)" }
        report(misread.isEmpty, "title model      \(cleaned.count) titles cleaned before the model reads them\(misread.isEmpty ? "" : ", wrong: " + misread.joined(separator: "; "))")

        // The model picks one of the parts of a backing track's cleaned title, or the first part names it.
        let rainy = Video(title: "Lofi Hip Hop Backing Track - Rainy Window | 80 BPM", channel: "Kilo Beats - Topic")
        let picks: [(Names?, Names)] = [
            (cleanedNames(rainy, picked: "rainy window", model: "test"), Names(title: "Rainy Window", artist: "Kilo Beats", song: false, model: "test")),
            (cleanedNames(rainy, picked: "Rainy Night", model: "test"), Names(title: "Rainy Window", artist: "Kilo Beats", song: false, model: "cleaned title")),
            (cleanedNames(Video(title: "Dark Trap Beat - Cold Streets | 140 BPM", channel: "Kilo Beats")),
             Names(title: "Cold Streets", artist: "Kilo Beats", song: false, model: "cleaned title")),
            (cleanedNames(Video(title: "Low Tide - Mira Vale (Backing Track in A minor)", channel: "Riverton Radio")),
             Names(title: "Low Tide (Backing Track)", artist: "Riverton Radio", song: false, model: "cleaned title")),
            (cleanedNames(Video(title: "SUMMER GROOVE BACKING TRACK", channel: "Riverton Radio")),
             Names(title: "Summer Groove", artist: "Riverton Radio", song: false, model: "cleaned title")),
        ]
        let mispicked = picks.filter { $0.0 != $0.1 }.map { "\($0.0?.title ?? "nil") instead of \($0.1.title)" }
        let neon = Video(title: "Night Drive - Neon Lights | Synthwave Backing Track", channel: "Kilo Beats")
        let ways = [way(neon), way(rainy), way(Video(title: "Summer Groove Backing Track", channel: nil)), way(Video(title: "Dark Trap Beat", channel: nil)),
                    way(Video(title: "Beat It", channel: "Mira Vale")), way(Video(title: "Low Tide", channel: "Mira Vale", track: "Low Tide", artist: "Mira Vale"))]
        report(mispicked.isEmpty && ways == [.picked, .cleaned, .cleaned, .cleaned, .song, .notAsked],
               "title model      backing tracks named by a part of their cleaned title\(mispicked.isEmpty ? "" : ", wrong: " + mispicked.joined(separator: "; "))\(ways == [.picked, .cleaned, .cleaned, .cleaned, .song, .notAsked] ? "" : ", ways \(ways)")")

        let same = Video(title: "Mira Vale \u{2013} Low Tide!", channel: "mira vale").key == Video(title: "MIRA VALE - LOW TIDE", channel: "Mira Vale").key
        let other = Video(title: "Low Tide", channel: "Mira Vale").key != Video(title: "Low Tide", channel: "June Harlow").key
        let named = Video(title: "Low Tide - Remastered", channel: "Mira Vale - Topic", track: "Low Tide", artist: "Mira Vale").named
        report(same && other && named && joinedParts("AdaBrookVEVO") == ["Ada", "Brook", "VEVO"] && joinedParts("ABBA").isEmpty,
               "title model keys answers kept by their words, a site's track and artist kept, names joined by their capitals")
    }
}
