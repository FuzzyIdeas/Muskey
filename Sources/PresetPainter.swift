import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "PresetPainter")

/// Asks Gemini to paint the picture of a preset's cover. The request says what an art director would tell an illustrator:
/// the name, how the music feels, one technique, the inks of the cover, and where the grooves and the name come later. It
/// leaves out the songs of the preset and their artists.
enum PresetPainter {
    /// How a picture is made. A technique with visible flaws keeps the picture from looking generated, and each one suits
    /// some music better, by its energy, its happiness and how acoustic it is, from 0 to 1.
    struct Technique: Sendable {
        let id: String
        let look: String
        let energy: Double
        let happiness: Double
        let acoustic: Double
    }

    static let techniques: [Technique] = [
        Technique(id: "risograph", look: "a three-colour risograph print: flat inks that overlap into new colours, coarse grain, the colours printed slightly out of register, uncoated paper showing through",
                  energy: 0.6, happiness: 0.7, acoustic: 0.4),
        Technique(id: "linocut", look: "a hand-carved linocut: bold shapes, visible gouge marks that follow the forms, uneven ink on rough paper",
                  energy: 0.6, happiness: 0.4, acoustic: 0.75),
        Technique(id: "cut paper", look: "a collage of cut and torn coloured paper: imperfect scissor edges, a few layers with small real shadows, plain paper texture",
                  energy: 0.6, happiness: 0.9, acoustic: 0.6),
        Technique(id: "gouache", look: "a gouache painting on board: flat matte paint, visible dry brush edges, simplified forms, few details",
                  energy: 0.35, happiness: 0.6, acoustic: 0.8),
        Technique(id: "screen print", look: "a screen-printed gig poster: hard flat shapes, large halftone dots, two inks overprinting, a little ink missing at the edges of the shapes",
                  energy: 0.9, happiness: 0.6, acoustic: 0.3),
        Technique(id: "ink wash", look: "an ink wash painting: diluted ink that bleeds into wet paper, a few dry brush strokes, large areas of bare toned paper",
                  energy: 0.15, happiness: 0.2, acoustic: 0.8),
        Technique(id: "chalk pastel", look: "soft chalk pastel on dark paper: smudged edges, powdery light, the grain of the paper visible everywhere",
                  energy: 0.05, happiness: 0.35, acoustic: 0.6),
        Technique(id: "cyanotype", look: "a cyanotype photogram: pale silhouettes left by objects on hand-coated paper, uneven brush marks in the coating, which reaches all four edges, stains",
                  energy: 0.2, happiness: 0.3, acoustic: 0.7),
        Technique(id: "airbrush", look: "a 1970s airbrush illustration: soft fades sprayed through hard-edged masks, fine paint speckle, rounded simplified forms",
                  energy: 0.45, happiness: 0.65, acoustic: 0.15),
        Technique(id: "geometric", look: "a mid-century geometric composition for a jazz label: circles, arcs and bars of flat paint that only just form the subject, slightly uneven edges",
                  energy: 0.5, happiness: 0.55, acoustic: 0.5),
        Technique(id: "woodblock", look: "a traditional woodblock print: flat areas with hand-wiped colour fades, fine carved outlines, the wood grain printed in the large areas",
                  energy: 0.2, happiness: 0.45, acoustic: 0.85),
        Technique(id: "photocopy", look: "a photocopied and torn collage: harsh black toner, stretched and dragged copies, tape marks, one flat colour printed over it",
                  energy: 0.92, happiness: 0.3, acoustic: 0.2),
        Technique(id: "textile", look: "a woven wool tapestry: the subject built from coarse threads, stepped edges, small knots and irregular rows",
                  energy: 0.25, happiness: 0.65, acoustic: 0.9),
        Technique(id: "stencil", look: "spray paint through hand-cut stencils on a worn wall: hard edges with overspray, a few drips, scratched layers underneath",
                  energy: 0.85, happiness: 0.5, acoustic: 0.15),
        Technique(id: "crayon", look: "a wax crayon and coloured pencil drawing: loose strokes that leave the paper open, layered colours, childlike simple forms",
                  energy: 0.45, happiness: 0.92, acoustic: 0.85),
        Technique(id: "monotype", look: "a monotype: ink rolled on glass, wiped away with a cloth and pressed once on paper, with smears, fingerprints and ghost shapes",
                  energy: 0.3, happiness: 0.15, acoustic: 0.4),
    ]

    /// How the picture is laid out, so that two covers of one preset also differ in more than their subject.
    static let layouts = [
        "One large object, seen close, cropped by the edge on one side.",
        "A very small subject in a wide empty place.",
        "The scene from straight above.",
        "A low horizon with most of the picture above it.",
        "One object alone, as in a still life, with a long shadow.",
        "A view through something in the foreground, such as a window, leaves or a doorway.",
        "The subject and its reflection or its shadow, which isn't quite the same as it.",
    ]

    /// What a preset says about its music. One of Muskey's that takes sad and happy songs alike says nothing about the mood.
    static func known(_ preset: SongPreset) -> Set<SongTrait> { Set(preset.examples.isEmpty ? Array(preset.ranges.keys) : SongTrait.allCases) }

    /// The technique for the music and the ones used before. Nearer ones are likelier, and the last three never come back at
    /// once.
    static func technique<R: RandomNumberGenerator>(for look: PresetCover.Look, known: Set<SongTrait>, after used: [String], using random: inout R) -> Technique {
        let open = techniques.filter { !used.prefix(3).contains($0.id) }
        let weights = open.map { technique in
            let energy = known.contains(.energy) ? technique.energy - look.energy : 0, happiness = known.contains(.happiness) ? technique.happiness - look.happiness : 0
            let acoustic = known.contains(.acoustic) ? technique.acoustic - look.acoustic : 0
            return exp(-(18 * energy * energy + 8 * happiness * happiness + 5 * acoustic * acoustic))
        }
        var target = Double.random(in: 0 ..< weights.reduce(0, +), using: &random)
        for (technique, weight) in zip(open, weights) {
            target -= weight
            if target < 0 { return technique }
        }
        return open.last ?? techniques[0]
    }

    // MARK: The request in words

    /// What the measures say about the music, as things that can be seen.
    static func feeling(_ look: PresetCover.Look, known: Set<SongTrait>, traits: [SongTrait: Double]) -> [String] {
        func pick(_ value: Double, _ steps: [(below: Double, text: String)]) -> String { steps.first { value < $0.below }?.text ?? steps[steps.count - 1].text }
        var lines: [String] = []
        if known.contains(.energy) {
            lines.append(pick(look.energy, [
                (0.15, "Energy: almost none. As quiet as a room at night. Nothing moves, the forms are soft, the contrast is very low, and large areas are empty."),
                (0.4, "Energy: low. One slow, small movement. Rounded forms, gentle contrast and a lot of empty space."),
                (0.62, "Energy: medium. An easy, steady sway. Clear forms and medium contrast."),
                (0.8, "Energy: high. Obvious movement, diagonals and strong contrast."),
                (2, "Energy: very high. The picture bursts: big gestures, sharp angles, hard contrast, shapes that collide."),
            ]))
        }
        if known.contains(.happiness) {
            lines.append(pick(look.happiness, [
                (0.2, "Mood: sad or heavy. Dusk or night, cold light, distance."),
                (0.42, "Mood: wistful. Late light, something that has just ended or is far away."),
                (0.62, "Mood: even and warm, neither sad nor cheerful."),
                (0.8, "Mood: bright and hopeful. Morning light, open air."),
                (2, "Mood: joyful and playful. Full sun and a sense of humour."),
            ]))
        }
        if known.contains(.pace) {
            lines.append(pick(look.pace, [
                (0.33, "Notes: few and far apart, so only three or four large shapes in the whole picture."),
                (0.62, "Notes: a regular pulse, so a few shapes that repeat with even gaps."),
                (2, "Notes: many and fast, so a rhythm of small repeated shapes against one large shape."),
            ]))
        }
        if known.contains(.acoustic), look.acoustic > 0.65 {
            lines.append("Sound: acoustic instruments. Materials such as wood, wool, clay, paper, leaves, stone and water.")
        } else if known.contains(.acoustic), look.acoustic < 0.35 {
            lines.append("Sound: electronic instruments. Things made by people, such as lamps, glass, plastic, machines and a city at night.")
        }
        if (traits[.danceability] ?? 0) > 0.66 { lines.append("People move their bodies to it, and the picture has that movement in it, with or without a person.") }
        if let vocals = traits[.vocals] {
            if vocals < 0.25 { lines.append("Nobody sings in it, so no person is the subject.") }
        }
        let instruments: [(SongTrait, String)] = [
            (.electricGuitar, "an electric guitar"), (.acousticGuitar, "an acoustic guitar"), (.piano, "a piano"), (.synthesizer, "synthesizers"),
            (.strings, "strings"), (.brass, "brass"), (.drums, "drums"),
        ]
        let heard = instruments.filter { (traits[$0.0] ?? 0) > 0.8 }.map(\.1)
        if !heard.isEmpty { lines.append("The sound that stands out is \(heard.prefix(2).joined(separator: " and ")). Suggest how it sounds instead of drawing the instrument, unless the name asks for it.") }
        return lines
    }

    static func prompt(name: String, feeling: [String], technique: Technique, layout: String, inks: PresetCover.Inks, ideas: [String]) -> String {
        // The name is somebody's text, and it stays one short line in quotes.
        let name = name.components(separatedBy: CharacterSet(charactersIn: "\"\u{201C}\u{201D}").union(.whitespacesAndNewlines)).filter { !$0.isEmpty }
            .joined(separator: " ").prefix(80)
        let past = ideas.isEmpty ? "" : """

        Earlier covers of this record showed the things below. Use a different subject, place and metaphor:
        \(ideas.prefix(5).map { "- \($0.prefix(120))" }.joined(separator: "\n"))
        """
        return """
        You are the art director and the illustrator of a small record label. Make the front artwork of a record called “\(name)”.

        THE IDEA
        First think about what the words “\(name)” mean to a person: when they play this music, where they are, what they do and what they feel. Then choose one concrete image that says it, such as an object, a place, an animal, weather or a small moment. The first idea that comes to mind is what every stock image shows, so skip it and take a more personal and slightly odd one, a visual metaphor that still makes sense at once next to the name. One idea and one clear subject, which can be recognised when the picture is as small as a stamp.
        No headphones, speakers, vinyl records, turntables, musical notes, sound waves or equalizers.\(past)

        HOW THE MUSIC FEELS
        The picture has the same energy as the music, and whatever isn't said here comes from the name:
        \(feeling.map { "- \($0)" }.joined(separator: "\n"))

        THE TECHNIQUE
        The whole picture is \(technique.look). It is made by hand in this one technique, and the marks and flaws of the technique stay visible at full size. Simplify the forms and leave things out, as an illustrator does. It must not look like a photo, a 3D render, a film still, fantasy concept art or a generated image: no glossy light, no glow around everything, no lens blur, no tiny perfect details.

        THE INKS
        A limited palette, as if each ink cost money: \(inks.dark) for the darks, \(inks.main) for the large areas, \(inks.light) for the lights, and a small amount of \(inks.accent) in one place only. Mixes of these are fine. Other colours are not.

        THE LAYOUT
        Square. \(layout) The subject, or the light in the picture, is near a point in the middle and a little above the centre, because thin rings like the grooves of a record get printed around that point later. Do not draw these rings. The lowest third is calm and dark, without details, since the name is printed there later.
        The artwork fills the square to all four edges: no border, no frame, no sleeve, no mock-up. No letters, words, numbers, signatures, stamps or logos anywhere.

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

    /// Paints a picture for the preset and keeps it on this device. `library` says how its songs sound next to the others.
    static func paint(_ preset: SongPreset, in library: SoundLibrary?) async throws -> SongPreset.Art {
        guard let key else { throw Failure.endpoint(.notSetUp) }
        var random = SystemRandomNumberGenerator()
        let look = PresetCover.Look(preset), known = known(preset), used = preset.art
        let technique = technique(for: look, known: known, after: used?.styles ?? [], using: &random)
        let ranges = library.map { PresetMixer.ranges(of: preset, in: $0) } ?? preset.ranges
        // A trait that the songs differ in says nothing about the preset.
        let traits = ranges.filter { $0.value.spread < 0.27 }.mapValues(\.middle)
        let text = prompt(name: preset.name, feeling: feeling(look, known: known, traits: traits), technique: technique, layout: layouts.randomElement(using: &random)!,
                          inks: PresetCover.inks(look), ideas: used?.ideas ?? [])
        let started = Date()
        let answer = try await ask(text, key: key)
        guard let jpeg = PresetArt.jpeg(answer.picture), let id = PresetArt.keep(jpeg) else { throw Failure.noPicture("it can't be read") }
        log.info("painted a cover in \(String(format: "%.0f", Date().timeIntervalSince(started)), privacy: .public) s, \(technique.id, privacy: .public), \(jpeg.count / 1000) KB")
        return SongPreset.Art(id: id, styles: Array(([technique.id] + (used?.styles ?? [])).prefix(4)),
                              ideas: Array(((answer.caption.map { [$0] } ?? []) + (used?.ideas ?? [])).prefix(5)))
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
