import Foundation
import Observation
import os
import Security

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "LanguageEndpoint")

/// A language model that Muskey asks over the network, the same on the Mac and on the iPhone: Google's Gemini, or any
/// server that speaks OpenAI's chat completions API (OpenAI itself, or a model that runs on a Mac of the network). It
/// knows nothing about what it is asked for, so every feature that needs a language model asks it the same way:
///
///     let text = try await endpoint.respond(system: instructions, prompt: question, schema: schema, timeout: 15)
///
/// Gemini is asked through its OpenAI-compatible endpoint too, since that takes the same JSON schemas, and only its
/// list of models comes from its own API, which says which models generate text. The provider, the server and the
/// model are kept in the app's settings, and the key in the Keychain of each device (`LanguageEndpointStore`).
struct LanguageEndpoint: Sendable, Equatable {
    enum Provider: String, CaseIterable, Codable, Sendable, Identifiable {
        case gemini
        case openAI = "openai"

        var id: String { rawValue }

        var name: String {
            switch self {
            case .gemini: "Gemini"
            case .openAI: "OpenAI-compatible"
            }
        }

        /// The model that a new setup asks. An OpenAI-compatible server has no model that every server knows.
        var defaultModel: String {
            switch self {
            case .gemini: "gemini-3.5-flash"
            case .openAI: ""
            }
        }

        /// Gemini always needs a key, and a server of the local network often doesn't.
        var needsKey: Bool { self == .gemini }

        /// A provider as the command line tool and the import file write it: `gemini`, `openai` or `openai-compatible`.
        init?(name: String) {
            switch name.lowercased().trimmingCharacters(in: .whitespaces) {
            case "gemini", "google": self = .gemini
            case "openai", "openai-compatible", "openai_compatible", "compatible": self = .openAI
            default: return nil
            }
        }
    }

    /// How long a reasoning model thinks before it answers. Short tasks ask for `low`, which answers sooner.
    enum Effort: String, Sendable {
        case low, medium, high
    }

    /// The JSON schema that an answer follows, by its name.
    struct Schema: Sendable {
        let name: String
        /// The schema as JSON.
        let data: Data

        init(name: String, _ object: [String: Any]) {
            self.name = name
            data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        }

        var object: Any { (try? JSONSerialization.jsonObject(with: data)) ?? [String: Any]() }
        var text: String { String(data: data, encoding: .utf8) ?? "{}" }
    }

    /// Why a request didn't get an answer. `text` is what Settings shows on the Model row.
    enum Failure: Error, Equatable, Sendable {
        /// No provider is set up: Gemini without a key, or an OpenAI-compatible server without a URL or a model.
        case notSetUp
        /// The server refused the key.
        case refused
        case unreachable(String)
        case timedOut
        /// The server asked for fewer requests.
        case busy
        /// The server has no such path or model: a wrong server URL, or a model that it doesn't serve.
        case notFound(String)
        case status(Int, String)
        /// The answer had no text, or no JSON where JSON was asked for.
        case unreadable(String)

        var text: String {
            switch self {
            case .notSetUp: "Not set up"
            case .refused: "Key refused"
            case .unreachable, .timedOut: "Not reachable"
            case .busy: "Rate limited"
            case .notFound: "Not found"
            case let .status(code, _): "Error \(code)"
            case .unreadable: "Unreadable answer"
            }
        }

        /// The failure for the log, which never holds the key.
        var detail: String {
            switch self {
            case let .unreachable(reason): "not reachable: \(reason)"
            case let .notFound(message): "not found: \(message)"
            case let .status(code, message): "HTTP \(code): \(message)"
            case let .unreadable(reason): "unreadable answer: \(reason)"
            default: text
            }
        }
    }

    var provider: Provider
    /// The base URL of an OpenAI-compatible server, like `https://api.openai.com/v1`. Gemini's is fixed.
    var server: String
    var model: String
    var key: String

    static let geminiAPI = URL(string: "https://generativelanguage.googleapis.com/v1beta")!
    /// Where a Gemini key is made.
    static let geminiKeys = URL(string: "https://aistudio.google.com/apikey")!

    /// The URL that `chat/completions` and `models` are under.
    var base: URL? {
        switch provider {
        case .gemini: Self.geminiAPI.appending(path: "openai")
        case .openAI: Self.normalized(server)
        }
    }

    /// The endpoint can be asked: it has a server, a model, and a key where the provider needs one.
    var ready: Bool {
        base != nil && !model.isEmpty && (!provider.needsKey || !key.isEmpty)
    }

    /// What tells two setups apart without holding the key, for answers kept by endpoint and for pauses after a refusal.
    var identity: String {
        "\(provider.rawValue)|\(base?.absoluteString ?? "")|\(model)|\(key.hashValue)"
    }

    /// The setup for the log and the self-test: the provider, the model and the server's host, never the key.
    var summary: String {
        let host = provider == .openAI ? base?.host().map { " at \($0)" } ?? "" : ""
        return "\(provider.name) · \(model.isEmpty ? "no model" : model)\(host)"
    }

    /// A server URL as it is typed, made into a base URL: `localhost:11434/v1` is `http://localhost:11434/v1`, a name
    /// without a scheme gets `https://`, and the slashes at its end go.
    static func normalized(_ server: String) -> URL? {
        var text = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = (local(text) ? "http://" : "https://") + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host()?.isEmpty == false else { return nil }
        return url
    }

    /// An OpenAI-compatible server on this Mac, the local network or a tailnet, which often runs a small model with a
    /// short context, unlike Gemini and the models of a cloud service.
    var smallServer: Bool {
        guard provider == .openAI, let base else { return false }
        let host = base.host()?.lowercased() ?? ""
        return base.scheme == "http" || Self.local(host) || host.hasSuffix(".ts.net") || host.hasPrefix("100.")
    }

    /// A server of this Mac or of the local network, which usually serves plain HTTP.
    static func local(_ text: String) -> Bool {
        let host = text.split(separator: "/").first.map { String($0.split(separator: ":").first ?? "") }?.lowercased() ?? ""
        return host == "localhost" || host.hasPrefix("127.") || host.hasPrefix("192.168.") || host.hasPrefix("10.") || host.hasSuffix(".local")
            || host == "[::1]"
    }

    // MARK: Models

    /// The models that the server lists for generating text, in the server's order for Gemini and by name for an
    /// OpenAI-compatible server, without the ones that make speech, images or embeddings.
    func models(timeout: TimeInterval = 15) async throws -> [String] {
        switch provider {
        case .gemini:
            guard !key.isEmpty else { throw Failure.notSetUp }
            var names: [String] = []
            var page: String?
            // Gemini lists every model on one page of 200, and a few pages more are read in case that changes.
            for _ in 0 ..< 5 {
                var components = URLComponents(url: Self.geminiAPI.appending(path: "models"), resolvingAgainstBaseURL: false)
                components?.queryItems = [URLQueryItem(name: "pageSize", value: "200"), URLQueryItem(name: "key", value: key)]
                    + (page.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
                guard let url = components?.url else { throw Failure.notSetUp }
                let data = try await send(URLRequest(url: url), timeout: timeout)
                let listed = try decode(GeminiModels.self, from: data)
                names += Self.geminiChatModels(listed.models ?? [])
                page = listed.nextPageToken
                if page?.isEmpty != false { break }
            }
            return names
        case .openAI:
            guard let base else { throw Failure.notSetUp }
            let data = try await send(authorized(URLRequest(url: base.appending(path: "models"))), timeout: timeout)
            let listed = try decode(OpenAIModels.self, from: data)
            return Self.chatModels(listed.data.map(\.id))
        }
    }

    struct GeminiModels: Decodable {
        struct Model: Decodable {
            let name: String
            let supportedGenerationMethods: [String]?
        }

        let models: [Model]?
        let nextPageToken: String?
    }

    struct OpenAIModels: Decodable {
        struct Model: Decodable {
            let id: String
        }

        let data: [Model]
    }

    /// Words in a model's name that say it speaks, draws, embeds, transcribes or acts as an agent instead of writing
    /// text.
    static let otherModelWords = ["tts", "image", "embedding", "transcribe", "audio", "lyria", "banana", "robotics", "computer-use", "veo",
                                  "imagen", "antigravity", "deep-research", "dall-e", "whisper", "moderation", "realtime", "sora", "search"]

    /// The Gemini models that generate text, without the `models/` that their names start with.
    static func geminiChatModels(_ models: [GeminiModels.Model]) -> [String] {
        models.filter { $0.supportedGenerationMethods?.contains("generateContent") == true }
            .map { $0.name.hasPrefix("models/") ? String($0.name.dropFirst(7)) : $0.name }
            .filter { name in !otherModelWords.contains { name.lowercased().contains($0) } }
    }

    /// The models of an OpenAI-compatible server that write text, by name.
    static func chatModels(_ names: [String]) -> [String] {
        Array(Set(names.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }))
            .filter { name in !otherModelWords.contains { name.lowercased().contains($0) } }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: Asking

    /// The text of the model's answer to a system prompt and a user prompt. With a schema, the text is a JSON object
    /// that follows it. A server that refuses an option is asked again once without it: without `effort`, then with
    /// the schema written into the prompt instead of `response_format`, and the first JSON object of its answer is
    /// taken. What a server refused is remembered while the app runs.
    func respond(system: String, prompt: String, schema: Schema? = nil, effort: Effort? = nil, timeout: TimeInterval = 30) async throws -> String {
        guard ready, let base else { throw Failure.notSetUp }
        var useEffort = effort != nil && !Self.refuses(.effort, self)
        var useSchema = schema != nil && !Self.refuses(.schema, self)
        let deadline = Date().addingTimeInterval(timeout)
        for _ in 0 ..< 3 {
            var system = system
            if let schema, !useSchema {
                system += "\n\nAnswer with one JSON object and nothing else. The object follows this JSON schema:\n\(schema.text)"
            }
            var body: [String: Any] = [
                "model": model,
                "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]],
            ]
            if useEffort, let effort { body["reasoning_effort"] = effort.rawValue }
            if useSchema, let schema {
                body["response_format"] = ["type": "json_schema", "json_schema": ["name": schema.name, "strict": true, "schema": schema.object]]
            }
            var request = authorized(URLRequest(url: base.appending(path: "chat/completions")))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            do {
                let data = try await send(request, timeout: max(1, deadline.timeIntervalSinceNow))
                let text = try Self.answerText(data)
                return schema == nil ? text : try Self.json(in: text)
            } catch Failure.status(400, let message) {
                // A request that the server can't take with an option it doesn't know, like a thinking level for a
                // model that doesn't think, or a JSON schema for a server without structured answers.
                if useEffort {
                    useEffort = false
                    Self.remember(.effort, self)
                } else if useSchema {
                    useSchema = false
                    Self.remember(.schema, self)
                } else {
                    throw Failure.status(400, message)
                }
                log.info("\(summary, privacy: .public) refused an option, asking again without it: \(message, privacy: .public)")
            }
        }
        throw Failure.unreadable("the server refused every form of the request")
    }

    /// `respond` with the answer decoded from its JSON.
    func respond<Answer: Decodable>(_: Answer.Type, system: String, prompt: String, schema: Schema, effort: Effort? = nil,
                                    timeout: TimeInterval = 30) async throws -> Answer {
        let text = try await respond(system: system, prompt: prompt, schema: schema, effort: effort, timeout: timeout)
        return try decode(Answer.self, from: Data(text.utf8))
    }

    /// The text of a chat completion's first choice.
    static func answerText(_ data: Data) throws -> String {
        struct Completion: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                    let refusal: String?
                }

                let message: Message?
                let finishReason: String?

                enum CodingKeys: String, CodingKey {
                    case message
                    case finishReason = "finish_reason"
                }
            }

            let choices: [Choice]?
        }
        guard let completion = try? JSONDecoder().decode(Completion.self, from: data) else {
            throw Failure.unreadable("not a chat completion")
        }
        guard let choice = completion.choices?.first else { throw Failure.unreadable("no choices") }
        if let refusal = choice.message?.refusal, !refusal.isEmpty { throw Failure.unreadable("refused: \(refusal)") }
        guard let content = choice.message?.content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.unreadable("no text, finish reason \(choice.finishReason ?? "none")")
        }
        return content
    }

    /// The first JSON object in a model's text: after the thinking that some local models write between `<think>`
    /// tags, and inside a fenced code block.
    static func json(in text: String) throws -> String {
        var text = text
        while let start = text.range(of: "<think>"), let end = text.range(of: "</think>", range: start.upperBound ..< text.endIndex) {
            text.removeSubrange(start.lowerBound ..< end.upperBound)
        }
        guard let open = text.firstIndex(of: "{") else { throw Failure.unreadable("no JSON object") }
        var depth = 0
        var quoted = false
        var escaped = false
        var index = open
        while index < text.endIndex {
            let character = text[index]
            if quoted {
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { quoted = false }
            } else if character == "\"" {
                quoted = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return String(text[open ... index]) }
            }
            index = text.index(after: index)
        }
        throw Failure.unreadable("an unfinished JSON object")
    }

    // MARK: HTTP

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = false
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        configuration.httpAdditionalHeaders = ["User-Agent": "Muskey/\(version)"]
        return URLSession(configuration: configuration)
    }()

    private func authorized(_ request: URLRequest) -> URLRequest {
        var request = request
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// The body of a 200, or the failure of any other answer. The URL of a Gemini model list holds the key, so it is
    /// never logged.
    private func send(_ request: URLRequest, timeout: TimeInterval) async throws -> Data { try await Self.send(request, timeout: timeout) }

    static func send(_ request: URLRequest, timeout: TimeInterval) async throws -> Data {
        var request = request
        request.timeoutInterval = max(1, timeout)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw Failure.timedOut
            case .cancelled: throw CancellationError()
            default: throw Failure.unreachable(error.localizedDescription)
            }
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 200 else { return data }
        throw failure(status: status, body: data)
    }

    /// The failure of an HTTP answer other than 200. Gemini answers a wrong key with a 400 that says so.
    static func failure(status: Int, body: Data) -> Failure {
        let message = errorMessage(body)
        let lower = message.lowercased()
        switch status {
        case 401, 403: return .refused
        case 400 where lower.contains("api key") || lower.contains("api_key"): return .refused
        case 404: return .notFound(message)
        case 429: return .busy
        default: return .status(status, message)
        }
    }

    /// The message of an error answer: `{"error": {"message"}}`, the same in a list as Gemini's OpenAI endpoint writes
    /// it, or the start of the body.
    static func errorMessage(_ body: Data) -> String {
        struct Wrapped: Decodable {
            struct Inner: Decodable {
                let message: String?
            }

            let error: Inner?
        }
        if let one = try? JSONDecoder().decode(Wrapped.self, from: body), let message = one.error?.message { return message }
        if let list = try? JSONDecoder().decode([Wrapped].self, from: body), let message = list.first?.error?.message { return message }
        return String(String(decoding: body.prefix(200), as: UTF8.self).prefix(200))
    }

    private func decode<T: Decodable>(_: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw Failure.unreadable(String(describing: error).prefix(200).description)
        }
    }

    // MARK: Options a server refused

    private enum Option: String {
        case effort, schema
    }

    private static let refused = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    private static func refuses(_ option: Option, _ endpoint: LanguageEndpoint) -> Bool {
        refused.withLock { $0.contains("\(option.rawValue)|\(endpoint.identity)") }
    }

    private static func remember(_ option: Option, _ endpoint: LanguageEndpoint) {
        _ = refused.withLock { $0.insert("\(option.rawValue)|\(endpoint.identity)") }
    }
}

// MARK: Settings

/// What the language model does in Muskey, for the details under its settings.
enum LanguageFeature: CaseIterable, Identifiable {
    /// `TagSuggest.cleaned`: the wands of the tag editor.
    case tags
    /// `TitleModel.names`: the names of downloaded videos and of the songs of an added playlist.
    case downloads
    /// `PresetPainter`: the pictures on the covers of presets, by Gemini only.
    case covers
    /// `NameMatcher`: which songs fit a blend by their names, by Gemini only.
    case matching

    var id: Self { self }

    /// The features that a provider has. Only Gemini paints and ranks songs.
    static func all(_ provider: LanguageEndpoint.Provider, matchesBlends: Bool) -> [LanguageFeature] {
        allCases.filter { $0 == .covers ? provider == .gemini : $0 == .matching ? provider == .gemini && matchesBlends : true }
    }

    /// What the requests carry.
    static func sent(_ provider: LanguageEndpoint.Provider, matchesBlends: Bool) -> String {
        "Song title · Artist · Video channel" + (provider == .gemini ? " · Blend name" + (matchesBlends ? " · Likes and exclusions" : "") : "")
    }

    var name: String {
        switch self {
        case .tags: "Tag cleanup"
        case .downloads: "Download names"
        case .covers: "Blend covers"
        case .matching: "Blend matching"
        }
    }

    var symbol: String {
        switch self {
        case .tags: "wand.and.sparkles"
        case .downloads: "arrow.down.circle"
        case .covers: "paintbrush"
        case .matching: "text.magnifyingglass"
        }
    }

    var help: String {
        switch self {
        case .tags: "Clean up titles and artists in the tag editor"
        case .downloads: "Name the artist and the title of downloaded videos"
        case .covers: "Paint the covers of blends"
        case .matching: "Rank the songs of blends by title and artist"
        }
    }
}

/// Where the setup is kept: the provider, the server and each provider's model in the app's settings
/// (`UserDefaults.standard`, as both apps keep theirs), and each provider's key in the Keychain.
enum LanguageEndpointStore {
    static let providerKey = "languageProvider"
    static let serverKey = "languageServer"
    static let matchesBlendsKey = "languageMatchesBlends"
    static func modelKey(_ provider: LanguageEndpoint.Provider) -> String { "languageModel.\(provider.rawValue)" }

    private static var defaults: UserDefaults { .standard }

    static var provider: LanguageEndpoint.Provider {
        get { defaults.string(forKey: providerKey).flatMap(LanguageEndpoint.Provider.init(rawValue:)) ?? .gemini }
        set { defaults.set(newValue.rawValue, forKey: providerKey) }
    }

    static var server: String {
        get { defaults.string(forKey: serverKey) ?? "" }
        set { defaults.set(newValue, forKey: serverKey) }
    }

    static func model(_ provider: LanguageEndpoint.Provider) -> String {
        let stored = defaults.string(forKey: modelKey(provider)) ?? ""
        return stored.isEmpty ? provider.defaultModel : stored
    }

    /// Gemini ranks the songs of blends by their names (`NameMatcher`). On until it is turned off.
    static var matchesBlends: Bool {
        get { defaults.object(forKey: matchesBlendsKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: matchesBlendsKey) }
    }

    static func setModel(_ model: String, for provider: LanguageEndpoint.Provider) {
        defaults.set(model, forKey: modelKey(provider))
    }

    /// The endpoint as it is set up now, or nil when it can't be asked. Read from any thread.
    static func current() -> LanguageEndpoint? {
        let provider = provider
        let endpoint = LanguageEndpoint(provider: provider, server: server, model: model(provider), key: LanguageKeychain.key(provider) ?? "")
        return endpoint.ready ? endpoint : nil
    }
}

extension LanguageEndpoint {
    /// The endpoint as Settings sets it up, nil while it can't be asked.
    static var current: LanguageEndpoint? { LanguageEndpointStore.current() }
}

/// The API keys of the providers, one for each, in the Keychain. On the iPhone they are readable after the first unlock,
/// so downloads that finish in the background are named too, and they stay on the device.
enum LanguageKeychain {
    private static let service = "com.lowtechguys.Muskey.language-model"
    /// Each key once read, so a question doesn't go to the Keychain each time. Nil for a key that wasn't read yet, and
    /// empty for none.
    private static let cache = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    static func key(_ provider: LanguageEndpoint.Provider) -> String? {
        if let kept = cache.withLock({ $0[provider.rawValue] }) { return kept.isEmpty ? nil : kept }
        var query = base(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        let key = status == errSecSuccess ? (result as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? "" : ""
        if status != errSecSuccess, status != errSecItemNotFound { log.error("keychain: reading the key failed with \(status)") }
        cache.withLock { $0[provider.rawValue] = key }
        return key.isEmpty ? nil : key
    }

    /// Saves a key, or removes it for an empty one.
    static func set(_ key: String, for provider: LanguageEndpoint.Provider) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { cache.withLock { $0[provider.rawValue] = key } }
        guard !key.isEmpty else {
            SecItemDelete(base(provider) as CFDictionary)
            return
        }
        var attributes: [String: Any] = [kSecValueData as String: Data(key.utf8)]
        #if os(iOS)
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        var status = SecItemUpdate(base(provider) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = base(provider).merging(attributes) { $1 }
            item[kSecAttrLabel as String] = "Muskey \(provider.name) API key"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status != errSecSuccess { log.error("keychain: saving the key failed with \(status)") }
    }

    private static func base(_ provider: LanguageEndpoint.Provider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: provider.rawValue]
    }
}

/// The setup that Settings shows and edits, on the Mac and on the iPhone: the provider, the server, the key and the
/// model, with the models that the server lists and whether it answered. A change is saved at once, and a new key or
/// server URL is checked once typing pauses. The model stays picked while the list can't be read.
@MainActor @Observable
final class LanguageSettings {
    static let shared = LanguageSettings()

    enum Status: Equatable {
        /// Nothing to check: no key, or no server.
        case idle
        case checking
        case connected
        case failed(LanguageEndpoint.Failure)
    }

    private(set) var provider: LanguageEndpoint.Provider
    var server: String {
        didSet {
            guard server != oldValue, !loading else { return }
            LanguageEndpointStore.server = server
            scheduleCheck()
        }
    }

    var model: String {
        didSet {
            guard model != oldValue, !loading else { return }
            LanguageEndpointStore.setModel(model, for: provider)
        }
    }

    /// The key as the field shows it, saved in the Keychain with each change.
    var key: String {
        didSet {
            guard key != oldValue, !loading else { return }
            LanguageKeychain.set(key, for: provider)
            scheduleCheck()
        }
    }

    var matchesBlends = LanguageEndpointStore.matchesBlends {
        didSet {
            guard matchesBlends != oldValue else { return }
            LanguageEndpointStore.matchesBlends = matchesBlends
            NameMatcher.shared.changed(after: 2)
        }
    }

    /// The models that the server listed in the last check, empty before one answered.
    private(set) var models: [String] = []
    private(set) var status: Status = .idle
    @ObservationIgnored private var checking: Task<Void, Never>?
    @ObservationIgnored private var checked: String?

    private init() {
        provider = LanguageEndpointStore.provider
        server = LanguageEndpointStore.server
        model = LanguageEndpointStore.model(LanguageEndpointStore.provider)
        key = LanguageKeychain.key(LanguageEndpointStore.provider) ?? ""
    }

    /// The models for the Model menu: the listed ones, with the picked model first when the server didn't list it.
    var choices: [String] {
        guard !model.isEmpty, !models.contains(model) else { return models }
        return [model] + models
    }

    var endpoint: LanguageEndpoint { LanguageEndpoint(provider: provider, server: server, model: model, key: key) }

    /// Another provider, with its own key and model.
    func setProvider(_ provider: LanguageEndpoint.Provider) {
        guard provider != self.provider else { return }
        self.provider = provider
        LanguageEndpointStore.provider = provider
        models = []
        checked = nil
        // The fields of the other provider, without saving them again.
        withoutSaving {
            model = LanguageEndpointStore.model(provider)
            key = LanguageKeychain.key(provider) ?? ""
        }
        check()
    }

    @ObservationIgnored private var loading = false

    private func withoutSaving(_ change: () -> Void) {
        loading = true
        change()
        loading = false
    }

    /// Checks the setup once each time Settings shows it, and again when it changed since.
    func appear() {
        if checked != checkKey { check() }
    }

    private var checkKey: String { endpoint.identity + "|" + server }

    /// Asks the server for its models after typing pauses.
    private func scheduleCheck() {
        guard !loading else { return }
        checking?.cancel()
        checking = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    /// Asks the server for its models now, for a new provider and for Retry.
    func check() {
        checking?.cancel()
        checking = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        let endpoint = endpoint
        let asked = checkKey
        guard endpoint.base != nil, !endpoint.provider.needsKey || !endpoint.key.isEmpty else {
            status = .idle
            models = []
            checked = asked
            return
        }
        status = .checking
        do {
            let listed = try await endpoint.models()
            guard !Task.isCancelled, asked == checkKey else { return }
            models = listed
            status = .connected
            NameMatcher.shared.connected()
            // A server with one model, or an empty pick, takes the first model that it lists.
            if model.isEmpty, let first = listed.first { model = first }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, asked == checkKey else { return }
            let failure = error as? LanguageEndpoint.Failure ?? .unreachable(error.localizedDescription)
            log.notice("settings: \(endpoint.summary, privacy: .public) \(failure.detail, privacy: .public)")
            status = .failed(failure)
        }
        checked = asked
    }

    /// A setup from the command line tool or the import file. Nil fields stay as they are, and an empty key removes
    /// the provider's key.
    func apply(provider: LanguageEndpoint.Provider?, server: String?, model: String?, key: String?) {
        if let provider { setProvider(provider) }
        if let server { self.server = server }
        if let model, !model.isEmpty { self.model = model }
        if let key { self.key = key.trimmingCharacters(in: .whitespacesAndNewlines) }
        check()
    }

    /// The setup for the command line tool, without the key.
    var described: String {
        var parts = ["Provider \(provider.name)"]
        if provider == .openAI { parts.append(server.isEmpty ? "no server" : "server \(server)") }
        parts.append(model.isEmpty ? "no model" : "model \(model)")
        parts.append(key.isEmpty ? "no key" : "key saved")
        return parts.joined(separator: ", ")
    }

    #if os(iOS)
        /// The file that sets up the endpoint without Settings, copied into the app's container from a Mac:
        /// `{"provider": "gemini", "url": "", "model": "gemini-3.5-flash", "key": "…"}`. Read at launch and each time
        /// the app comes to the front, then deleted.
        static var importFile: URL {
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "language-endpoint-import.json")
        }

        struct Import: Decodable {
            var provider: String?
            var url: String?
            var server: String?
            var model: String?
            var key: String?
        }

        func importIfThere() {
            let file = Self.importFile
            guard let data = try? Data(contentsOf: file) else { return }
            try? FileManager.default.removeItem(at: file)
            guard let found = try? JSONDecoder().decode(Import.self, from: data) else {
                return log.error("import: the setup file can't be read")
            }
            let provider = found.provider.flatMap(LanguageEndpoint.Provider.init(name:))
            if found.provider != nil, provider == nil { log.error("import: unknown provider") }
            apply(provider: provider, server: found.url ?? found.server, model: found.model, key: found.key)
            log.info("import: \(self.described, privacy: .public)")
        }
    #endif
}
