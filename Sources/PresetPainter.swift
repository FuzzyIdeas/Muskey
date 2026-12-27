import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "PresetPainter")

/// Asks Gemini to paint the picture of a preset's cover. The request says what an art director would tell a designer: the
/// name, how the music feels, and one tradition of record sleeves (`RecordSleeve`) with its own colours, subjects and layout.
/// It leaves out the songs of the preset and their artists.
enum PresetPainter {
    /// A tradition in one of its sets of colours.
    struct Pick: Sendable {
        let sleeve: RecordSleeve
        let palette: RecordSleeve.Palette
    }

    /// What a preset says about its music. One of Muskey's that takes sad and happy songs alike says nothing about the mood.
    static func known(_ preset: SongPreset) -> Set<SongTrait> { Set(preset.examples.isEmpty ? Array(preset.ranges.keys) + preset.instruments.keys : SongTrait.allCases) }

    /// The sleeve for a preset. How the music sounds only rules out the ones that would be wrong, and the rest are drawn almost
    /// evenly, so that every press gives something else. A sleeve that belongs to the music, by its instruments or by a word
    /// of the name, is likelier. The other presets' sleeves are out, and so are the last ones of this preset, and a medium or
    /// a set of colours that the other presets have already comes seldom.
    static func pick<R: RandomNumberGenerator>(for look: PresetCover.Look, name: String, known: Set<SongTrait>, traits: [SongTrait: Double], after used: [String],
                                               besides others: [SongPreset.Art], using random: inout R) -> Pick {
        let words = Set(name.lowercased().split { !$0.isLetter && $0 != "-" }.map(String.init))
        let taken = Set(others.compactMap(\.styles.first)).union(used.prefix(6))
        let media = Dictionary(grouping: others.compactMap { art in RecordSleeve.all.first { $0.id == art.styles.first }?.medium }) { $0 }.mapValues(\.count)
        let families = Dictionary(grouping: others.compactMap(\.colours)) { $0 }.mapValues(\.count)
        /// How far a sleeve is from the music, where 1 is as far as it may be.
        func distance(_ sleeve: RecordSleeve) -> Double {
            max(known.contains(.energy) ? abs(sleeve.energy - look.energy) / 0.36 : 0, known.contains(.happiness) ? abs(sleeve.happiness - look.happiness) / 0.5 : 0)
        }
        let free = RecordSleeve.all.filter { !taken.contains($0.id) }
        var open = free.filter { distance($0) <= 1 }
        // After many covers the ones that fit are used up, and then the nearest of the others come in.
        if open.count < 4 { open = Array(free.sorted { distance($0) < distance($1) }.prefix(4)) }
        if open.isEmpty { open = RecordSleeve.all.filter { $0.id != used.first } }
        let choices = open.flatMap { sleeve in
            sleeve.palettes.map { palette in
                var weight = 1 / Double(sleeve.palettes.count)
                if sleeve.sounds.contains(where: { (traits[$0] ?? 0) > 0.75 }) { weight *= 1.6 }
                if !words.isDisjoint(with: sleeve.words) { weight *= 2.2 }
                weight *= pow(0.35, Double(media[sleeve.medium] ?? 0)) * pow(0.3, Double(families[palette.family.rawValue] ?? 0))
                return (pick: Pick(sleeve: sleeve, palette: palette), weight: weight)
            }
        }
        var target = Double.random(in: 0 ..< choices.map(\.weight).reduce(0, +), using: &random)
        for choice in choices {
            target -= choice.weight
            if target < 0 { return choice.pick }
        }
        return choices[choices.count - 1].pick
    }

    // MARK: The request in words

    /// What the measures say about the music, as things that can be seen. Nothing here is about light or colour, which are the
    /// sleeve's.
    static func feeling(_ look: PresetCover.Look, known: Set<SongTrait>, traits: [SongTrait: Double]) -> [String] {
        func pick(_ value: Double, _ steps: [(below: Double, text: String)]) -> String { steps.first { value < $0.below }?.text ?? steps[steps.count - 1].text }
        var lines: [String] = []
        if known.contains(.energy) {
            lines.append(pick(look.energy, [
                (0.15, "Energy: almost none. Nothing moves, and there is a lot of room around things."),
                (0.4, "Energy: low. Slow and gentle, with one small movement."),
                (0.62, "Energy: medium. An easy, steady sway."),
                (0.8, "Energy: high. Something is clearly happening or moving."),
                (2, "Energy: very high. Loud, crowded or explosive."),
            ]))
        }
        if known.contains(.happiness) {
            lines.append(pick(look.happiness, [
                (0.2, "Mood: heavy or sad."), (0.42, "Mood: wistful, about something that is over or far away."), (0.62, "Mood: even, neither sad nor cheerful."),
                (0.8, "Mood: bright and hopeful."), (2, "Mood: joyful and playful, with a sense of humour."),
            ]))
        }
        if known.contains(.pace) {
            lines.append(pick(look.pace, [
                (0.33, "Notes: few and far apart, so few things in the picture."), (0.62, "Notes: a regular pulse, so something that repeats."),
                (2, "Notes: many and fast, so many small things or a dense pattern."),
            ]))
        }
        if (traits[.danceability] ?? 0) > 0.66 { lines.append("People dance to it, or at least sway.") }
        if let vocals = traits[.vocals], vocals < 0.25 { lines.append("Nobody sings in it.") }
        let instruments: [(SongTrait, String)] = [
            (.electricGuitar, "an electric guitar"), (.acousticGuitar, "an acoustic guitar"), (.piano, "a piano"), (.synthesizer, "synthesizers"),
            (.strings, "strings"), (.winds, "brass and woodwinds"), (.drums, "drums"),
        ]
        let heard = instruments.filter { (traits[$0.0] ?? 0) > 0.8 }.map(\.1)
        if !heard.isEmpty { lines.append("The sound that stands out is \(heard.prefix(2).joined(separator: " and ")).") }
        return lines
    }

    static func prompt(name: String, feeling: [String], pick: Pick, ideas: [String]) -> String {
        // The name is somebody's text, and it stays one short line in quotes.
        let name = name.components(separatedBy: CharacterSet(charactersIn: "\"\u{201C}\u{201D}").union(.whitespacesAndNewlines)).filter { !$0.isEmpty }
            .joined(separator: " ").prefix(80)
        let sleeve = pick.sleeve
        let past = ideas.isEmpty ? "" : """

        Earlier covers of this record showed the things below. Do something that has nothing in common with them:
        \(ideas.prefix(5).map { "- \($0.prefix(120))" }.joined(separator: "\n"))
        """
        return """
        Design the front of a record called “\(name)”. It is \(sleeve.era), and it has to pass for a real one from those years that somebody finds in a record shop.

        THE SLEEVE
        \(sleeve.look)
        What it shows: \(sleeve.shows)
        Layout: \(sleeve.layout)
        Colours: \(pick.palette.text). Keep to them, also when the name or the music suggests others.
        \(sleeve.medium.rule)

        THE IDEA
        Think about what the words “\(name)” mean to a person: when they play this music, where they are, what they do and what they feel. Then find the image that a designer of this kind of sleeve would have made of it. Skip the first idea that comes to mind, which is what every stock picture shows. The image is specific and a little strange, and it still makes sense at once next to the name.\(past)

        HOW THE MUSIC FEELS
        \(feeling.isEmpty ? "The name says it." : feeling.map { "- \($0)" }.joined(separator: "\n"))
        This decides how strong and how full the picture is. It doesn't change the kind of sleeve or its colours.

        WHAT STAYS OUT
        No letters, words, numbers, signatures, stamps or logos anywhere, since the name is printed on it later. It is a new design and no copy of a record that exists, with no person, band or brand that anybody could recognise. No headphones, speakers, vinyl records, turntables or musical notes.
        Show only the flat artwork, square, from edge to edge: no border, no frame, no sleeve lying on a table.

        First write one plain line of at most twelve words that says what the picture will show. Then give the picture. Both are needed.
        """
    }

    // MARK: Gemini

    enum Failure: PresetPaintingFailure {
        case endpoint(LanguageEndpoint.Failure)
        /// Gemini answered without a picture, for example because it refused.
        case noPicture(String)

        var shown: String {
            switch self {
            case let .endpoint(failure): failure.text
            case .noPicture: "No picture"
            }
        }

        var logged: String {
            switch self {
            case let .endpoint(failure): failure.detail
            case let .noPicture(reason): "no picture: \(reason)"
            }
        }
    }

    /// The models that paint, the first one that the key can use. When none of them is there any more, a model is found in
    /// Gemini's list.
    static let models = ["gemini-nano-banana-3", "gemini-nano-banana-2.1", "gemini-3.1-flash-lite-image", "gemini-3.1-flash-image"]
    private static let modelKey = "presetPainterModel"

    /// Gemini's key, also with another provider picked for the tags.
    static var key: String? { LanguageKeychain.key(.gemini) }
    static var ready: Bool { key != nil }

    /// Paints a picture for the preset and keeps it on this device. `library` says how its songs sound next to the others, and
    /// `others` are the pictures of the other presets, which it has to differ from.
    static func paint(_ preset: SongPreset, in library: SoundLibrary?, besides others: [SongPreset.Art]) async throws -> SongPreset.Art {
        guard let key else { throw Failure.endpoint(.notSetUp) }
        var random = SystemRandomNumberGenerator()
        let (text, pick) = request(preset, in: library, besides: others, using: &random)
        let started = Date(), used = preset.art
        let answer = try await ask(text, key: key)
        guard let jpeg = PresetArt.jpeg(answer.picture), let id = PresetArt.keep(jpeg) else { throw Failure.noPicture("it can't be read") }
        log.info("painted a cover in \(String(format: "%.0f", Date().timeIntervalSince(started)), privacy: .public) s, \(pick.sleeve.id, privacy: .public), \(jpeg.count / 1000) KB")
        return SongPreset.Art(id: id, styles: Array(([pick.sleeve.id] + (used?.styles ?? [])).prefix(6)),
                              ideas: Array(((answer.caption.map { [$0] } ?? []) + (used?.ideas ?? [])).prefix(5)), colours: pick.palette.family.rawValue)
    }

    /// What Gemini is asked for a preset, a different sleeve each time.
    static func request<R: RandomNumberGenerator>(_ preset: SongPreset, in library: SoundLibrary?, besides others: [SongPreset.Art], using random: inout R) -> (text: String, pick: Pick) {
        let look = PresetCover.Look(preset), known = known(preset)
        let ranges = library.map { PresetMixer.ranges(of: preset, in: $0) } ?? preset.ranges
        // A trait that the songs differ in says nothing about the preset.
        let traits = ranges.filter { $0.value.spread < 0.27 }.mapValues(\.middle)
            .merging(preset.instruments.filter { $0.value != 1 }.mapValues { $0 < 1 ? $0 / 2 : $0 - 0.5 }) { $1 }
        let pick = pick(for: look, name: preset.name, known: known, traits: traits, after: preset.art?.styles ?? [], besides: others, using: &random)
        return (prompt(name: preset.name, feeling: feeling(look, known: known, traits: traits), pick: pick, ideas: preset.art?.ideas ?? []), pick)
    }

    struct Answer: Sendable {
        var picture: Data
        var caption: String?
        var model = ""
        var usage = ""
    }

    static func ask(_ prompt: String, key: String) async throws -> Answer {
        let kept = UserDefaults.standard.string(forKey: modelKey)
        do {
            for model in (kept.map { [$0] } ?? []) + models.filter({ $0 != kept }) {
                do {
                    let answer = try await ask(prompt, model: model, key: key)
                    if model != kept { UserDefaults.standard.set(model, forKey: modelKey) }
                    return answer
                } catch let LanguageEndpoint.Failure.notFound(message) {
                    log.notice("\(model, privacy: .public) isn't there: \(message, privacy: .public)")
                }
            }
            guard let model = try await listed(key: key) else { throw LanguageEndpoint.Failure.notFound("no model that paints") }
            let answer = try await ask(prompt, model: model, key: key)
            UserDefaults.standard.set(model, forKey: modelKey)
            return answer
        } catch let failure as LanguageEndpoint.Failure {
            throw Failure.endpoint(failure)
        }
    }

    private static func ask(_ prompt: String, model: String, key: String) async throws -> Answer {
        var request = URLRequest(url: LanguageEndpoint.geminiAPI.appending(path: "models/\(model):generateContent"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "contents": [["parts": [["text": prompt]]]],
            // The thinking is billed too, and more of it doubles the price of a picture.
            "generationConfig": ["responseModalities": ["TEXT", "IMAGE"], "imageConfig": ["aspectRatio": "1:1", "imageSize": "1K"],
                                 "thinkingConfig": ["thinkingLevel": "MINIMAL"]],
        ])
        var answer = try read(await LanguageEndpoint.send(request, timeout: 120))
        answer.model = model
        return answer
    }

    /// The picture and its caption in Gemini's answer. A model that thinks also sends drafts, which are marked as thoughts.
    static func read(_ data: Data) throws -> Answer {
        struct Reply: Decodable {
            struct Candidate: Decodable {
                struct Content: Decodable {
                    struct Part: Decodable {
                        struct Inline: Decodable { let data: Data }

                        let text: String?
                        let inlineData: Inline?
                        let thought: Bool?
                    }

                    let parts: [Part]?
                }

                let content: Content?
                let finishReason: String?
            }

            struct Feedback: Decodable { let blockReason: String? }

            struct Usage: Decodable {
                let promptTokenCount: Int?
                let candidatesTokenCount: Int?
                let thoughtsTokenCount: Int?
            }

            let candidates: [Candidate]?
            let promptFeedback: Feedback?
            let usageMetadata: Usage?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw LanguageEndpoint.Failure.unreadable("not an answer of Gemini's") }
        let parts = (reply.candidates?.first?.content?.parts ?? []).filter { $0.thought != true }
        guard let picture = parts.last(where: { $0.inlineData != nil })?.inlineData?.data else {
            throw Failure.noPicture(reply.promptFeedback?.blockReason ?? reply.candidates?.first?.finishReason ?? "no reason given")
        }
        let caption = parts.compactMap(\.text).joined(separator: " ").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " *_\"“”")) }
            .last { !$0.isEmpty }
        let usage = reply.usageMetadata.map { "\($0.promptTokenCount ?? 0) in, \($0.candidatesTokenCount ?? 0) out, \($0.thoughtsTokenCount ?? 0) thinking" }
        return Answer(picture: picture, caption: caption.map { String($0.prefix(140)) }, usage: usage ?? "")
    }

    /// The newest model in Gemini's list that paints, without the expensive ones.
    private static func listed(key: String) async throws -> String? {
        var request = URLRequest(url: LanguageEndpoint.geminiAPI.appending(path: "models").appending(queryItems: [URLQueryItem(name: "pageSize", value: "200")]))
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let data = try await LanguageEndpoint.send(request, timeout: 15)
        guard let models = try? JSONDecoder().decode(LanguageEndpoint.GeminiModels.self, from: data).models else { return nil }
        return newest(models)
    }

    static func newest(_ models: [LanguageEndpoint.GeminiModels.Model]) -> String? {
        models.filter { $0.supportedGenerationMethods?.contains("generateContent") == true }
            .map { $0.name.hasPrefix("models/") ? String($0.name.dropFirst(7)) : $0.name }
            .filter { ($0.contains("banana") || $0.contains("image")) && !$0.contains("pro") && !$0.contains("preview") }
            .max { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
