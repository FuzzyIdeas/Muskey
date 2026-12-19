import Foundation

/// `muskey language-model`: shows or sets up the language model that cleans up titles and artists in the tag editor and
/// names downloaded videos. The key is read from standard input, so it never shows in the list of processes or in the
/// shell's history.
enum LanguageModelCommand {
    static let help = """
    Usage: muskey language-model [--provider NAME] [--server URL] [--model NAME] [--key-stdin] [--clear-key] [--check] [--json]

    Show or change the language model that cleans up titles and artists in the tag editor and names downloaded
    videos. Without options, it prints the provider, the server, the model and whether a key is saved.

    Options:
          --provider NAME      gemini or openai (any server with OpenAI's chat completions API)
          --server URL         Base URL of an OpenAI-compatible server, like https://api.openai.com/v1
          --model NAME         Model to ask, as the server lists it
          --key-stdin          Read the API key from standard input and save it in the Keychain
          --clear-key          Remove the saved API key of the provider
          --check              Ask the server for its models and print them
          --json               Print the result as JSON
      -h, --help               Print this help

    Examples:
      printf '%s' "$GEMINI_API_KEY" | muskey language-model --provider gemini --key-stdin --check
      muskey language-model --provider openai --server localhost:11434/v1 --model qwen3:8b
    """

    static func run(_ arguments: [String]) -> Never {
        var options = CLILanguageModel()
        var readsKey = false
        var index = 0
        /// The value of an option, after it or after its `=`.
        func value(_ argument: String) -> String {
            if let equals = argument.firstIndex(of: "=") { return String(argument[argument.index(after: equals)...]) }
            index += 1
            guard index < arguments.count else { fail("\(argument) needs a value. See muskey language-model --help", code: 2) }
            return arguments[index]
        }
        while index < arguments.count {
            let argument = arguments[index]
            let name = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
            switch name {
            case "-h", "--help":
                print(help)
                exit(0)
            case "--provider": options.provider = value(argument)
            case "--server", "--url": options.server = value(argument)
            case "--model": options.model = value(argument)
            case "--key-stdin": readsKey = true
            case "--clear-key": options.key = ""
            case "--check": options.check = true
            case "--json": options.json = true
            case "--key", "--api-key":
                fail("the key is read from standard input, with --key-stdin", code: 2)
            default:
                fail("unknown option \(argument). See muskey language-model --help", code: 2)
            }
            index += 1
        }
        if readsKey {
            let key = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { fail("standard input had no key") }
            options.key = key
        }
        var request = CLIRequest(command: .languageModel)
        request.languageModel = options

        var state = send(request)
        guard let job = state.job else { fail(state.error ?? "Muskey didn't answer") }
        let progress = Progress()
        progress.quiet = options.json
        // A check waits for the server's list of models, which a server that doesn't answer takes 15 seconds to give up on.
        let deadline = Date().addingTimeInterval(60)
        while !state.done {
            guard Date() < deadline else { fail("Muskey didn't finish in a minute") }
            progress.show(state.step, state.progress)
            Thread.sleep(forTimeInterval: 0.1)
            do {
                guard let next = try sendToMuskey(CLIRequest(command: .job, job: job)) else { fail("Muskey quit before it was done") }
                state = next
            } catch {
                fail(error.localizedDescription)
            }
        }
        progress.end()
        if let error = state.error { fail(error) }
        if let message = state.message, !message.isEmpty { print(message) }
        exit(0)
    }
}
