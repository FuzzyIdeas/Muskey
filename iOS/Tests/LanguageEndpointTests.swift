@testable import Muskey
import XCTest

/// The language model endpoint that the tag editor's cleanup and the names of downloads ask: server URLs as they are
/// typed, the lists of models, the answers and the failures, without a network.
final class LanguageEndpointTests: XCTestCase {
    func testServerURLsAsTyped() {
        XCTAssertEqual(LanguageEndpoint.normalized("localhost:11434/v1")?.absoluteString, "http://localhost:11434/v1")
        XCTAssertEqual(LanguageEndpoint.normalized("192.168.1.20:1234/v1/")?.absoluteString, "http://192.168.1.20:1234/v1")
        XCTAssertEqual(LanguageEndpoint.normalized(" api.openai.com/v1/ ")?.absoluteString, "https://api.openai.com/v1")
        XCTAssertEqual(LanguageEndpoint.normalized("https://example.com/v1")?.absoluteString, "https://example.com/v1")
        XCTAssertNil(LanguageEndpoint.normalized(""))
        XCTAssertNil(LanguageEndpoint.normalized("ftp://example.com"))
    }

    func testAnEndpointIsReadyWithAModelAndTheKeyItNeeds() {
        XCTAssertFalse(LanguageEndpoint(provider: .gemini, server: "", model: "gemini-helium", key: "").ready, "Gemini needs a key")
        XCTAssertTrue(LanguageEndpoint(provider: .gemini, server: "", model: "gemini-helium", key: "k").ready)
        XCTAssertTrue(LanguageEndpoint(provider: .openAI, server: "localhost:11434/v1", model: "qwen3", key: "").ready, "a local server needs no key")
        XCTAssertFalse(LanguageEndpoint(provider: .openAI, server: "", model: "qwen3", key: "k").ready, "no server")
        XCTAssertFalse(LanguageEndpoint(provider: .openAI, server: "localhost:11434/v1", model: "", key: "").ready, "no model")
    }

    func testProvidersByTheNamesThatTheToolTakes() {
        XCTAssertEqual(LanguageEndpoint.Provider(name: "gemini"), .gemini)
        XCTAssertEqual(LanguageEndpoint.Provider(name: "OpenAI"), .openAI)
        XCTAssertEqual(LanguageEndpoint.Provider(name: "openai-compatible"), .openAI)
        XCTAssertNil(LanguageEndpoint.Provider(name: "claude"))
    }

    func testGeminiListsOnlyTheModelsThatWriteText() {
        let models: [LanguageEndpoint.GeminiModels.Model] = [
            .init(name: "models/gemini-3.5-flash", supportedGenerationMethods: ["generateContent", "countTokens"]),
            .init(name: "models/gemini-helium", supportedGenerationMethods: ["generateContent", "countTokens"]),
            .init(name: "models/gemini-2.5-flash-preview-tts", supportedGenerationMethods: ["generateContent"]),
            .init(name: "models/gemini-embedding-001", supportedGenerationMethods: ["embedContent"]),
            .init(name: "models/imagen-4.0-generate-001", supportedGenerationMethods: ["predict"]),
            .init(name: "models/gemma-4-31b-it", supportedGenerationMethods: ["generateContent"]),
        ]
        XCTAssertEqual(LanguageEndpoint.geminiChatModels(models), ["gemini-3.5-flash", "gemini-helium", "gemma-4-31b-it"])
        XCTAssertTrue(LanguageEndpoint.geminiChatModels(models).contains(LanguageEndpoint.Provider.gemini.defaultModel))
    }

    func testOpenAICompatibleModelsAreSortedWithoutSpeechAndImages() {
        XCTAssertEqual(LanguageEndpoint.chatModels(["gpt-5", "whisper-1", "dall-e-3", "gpt-4.1-mini", "text-embedding-3-small", "gpt-5"]),
                       ["gpt-4.1-mini", "gpt-5"])
    }

    func testTheJSONOfAnAnswerAfterThinkingAndCodeFences() throws {
        XCTAssertEqual(try LanguageEndpoint.json(in: "<think>the {braces} here</think>```json\n{\"a\": \"b}\", \"c\": {\"d\": 1}}\n```"),
                       "{\"a\": \"b}\", \"c\": {\"d\": 1}}")
        XCTAssertEqual(try LanguageEndpoint.json(in: "{\"quote\": \"a \\\" {\"}"), "{\"quote\": \"a \\\" {\"}")
        XCTAssertThrowsError(try LanguageEndpoint.json(in: "no object"))
        XCTAssertThrowsError(try LanguageEndpoint.json(in: "{\"open\": 1"))
    }

    func testTheTextOfAChatCompletion() throws {
        let answer = Data(#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"{\"songs\": []}"}}]}"#.utf8)
        XCTAssertEqual(try LanguageEndpoint.answerText(answer), #"{"songs": []}"#)
        let refused = Data(#"{"choices":[{"message":{"content":null,"refusal":"no"}}]}"#.utf8)
        XCTAssertThrowsError(try LanguageEndpoint.answerText(refused))
        let empty = Data(#"{"choices":[{"finish_reason":"length","message":{"content":""}}]}"#.utf8)
        XCTAssertThrowsError(try LanguageEndpoint.answerText(empty))
    }

    func testFailuresOfTheServer() {
        let wrongKey = Data(#"[{"error": {"code": 400, "message": "API key not valid. Please pass a valid API key.", "status": "INVALID_ARGUMENT"}}]"#.utf8)
        XCTAssertEqual(LanguageEndpoint.failure(status: 400, body: wrongKey), .refused, "Gemini answers a wrong key with a 400")
        XCTAssertEqual(LanguageEndpoint.failure(status: 401, body: Data()), .refused)
        XCTAssertEqual(LanguageEndpoint.failure(status: 429, body: Data()), .busy)
        XCTAssertEqual(LanguageEndpoint.failure(status: 404, body: Data(#"{"error": {"message": "no such model"}}"#.utf8)), .notFound("no such model"))
        XCTAssertEqual(LanguageEndpoint.failure(status: 503, body: Data("overloaded".utf8)), .status(503, "overloaded"))
        XCTAssertEqual(LanguageEndpoint.Failure.refused.text, "Key refused")
        XCTAssertEqual(LanguageEndpoint.Failure.status(503, "").text, "Error 503")
    }

    func testAFailureStopsAnAlbumOrSplitsTheCall() {
        let refused = TitleModel.Models.failure(LanguageEndpoint.Failure.refused, model: "m")
        XCTAssertTrue(refused.outcome.unavailable, "an album stops asking after a refused key")
        XCTAssertEqual(refused.pause, 600)
        XCTAssertFalse(refused.split)
        let unreadable = TitleModel.Models.failure(LanguageEndpoint.Failure.unreadable("x"), model: "m")
        XCTAssertTrue(unreadable.split, "an answer that can't be read is asked again in halves")
        XCTAssertTrue(TitleModel.Models.failure(LanguageEndpoint.Failure.timedOut, model: "m").outcome.timedOut)
    }

    func testTheSchemasAreStrict() throws {
        let schema = try XCTUnwrap(TitleModel.Models.songSchema.object as? [String: Any])
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        let songs = try XCTUnwrap(properties["songs"] as? [String: Any])
        let item = try XCTUnwrap(songs["items"] as? [String: Any])
        XCTAssertEqual(item["required"] as? [String], ["artist", "title", "video"])
        XCTAssertEqual(item["additionalProperties"] as? Bool, false)
    }

    func testAnAnswerIsCheckedAgainstTheWordsOfTheTitle() {
        let video = TitleModel.Video(title: "LOW TIDE | Mira Vale | Harbour Sessions", channel: "Northside TV")
        let good = TitleModel.Models.judge(TitleModel.Guess(artist: "Mira Vale", title: "Low Tide", song: true), video, model: "m", picking: false)
        XCTAssertEqual(good.names?.artist, "Mira Vale")
        XCTAssertEqual(good.names?.model, "m")
        let invented = TitleModel.Models.judge(TitleModel.Guess(artist: "Ada Brook", title: "Low Tide", song: true), video, model: "m", picking: false)
        XCTAssertNil(invented.names, "a name that the title doesn't have is rejected")
    }
}
