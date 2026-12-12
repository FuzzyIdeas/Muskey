import Foundation

/// `muskey downloads`: lists the link downloads that wait in the library's Downloads tab, and keeps or removes them.
enum DownloadsCommand {
    static let help = """
    Usage: muskey downloads [--json]
           muskey downloads keep ID... | --all
           muskey downloads remove ID...

    List the downloads that wait for Keep, keep them in the library or remove them. The link hotkey and Add Album on
    the Mac download into this list. Keep writes the tags that were typed in the list, then moves each song into the
    library: a song alone to the top of the library folder, a song of an album into its album's folder.

    Options:
          --all                Keep every download
          --json               Print the list as JSON
      -h, --help               Print this help

    Examples:
      muskey downloads
      muskey downloads keep 3fa2c1d0
      muskey downloads keep --all
      muskey downloads remove 3fa2c1d0 77b0e9aa
    """

    static func run(_ arguments: [String]) -> Never {
        var options = CLIDownloads()
        var rest = arguments
        if let first = rest.first, ["keep", "remove", "list"].contains(first) {
            options.action = first
            rest.removeFirst()
        }
        for argument in rest {
            switch argument {
            case "-h", "--help":
                print(help)
                exit(0)
            case "--all": options.all = true
            case "--json": options.json = true
            default:
                if argument.hasPrefix("-") { fail("unknown option \(argument). See muskey downloads --help", code: 2) }
                options.ids.append(argument)
            }
        }
        switch options.action {
        case "keep":
            if options.ids.isEmpty, !options.all { fail("keep needs the ID of a download, or --all", code: 2) }
        case "remove":
            if options.ids.isEmpty { fail("remove needs the ID of a download", code: 2) }
            if options.all { fail("remove takes IDs, not --all", code: 2) }
        default:
            if !options.ids.isEmpty || options.all { fail("the list takes no IDs. See muskey downloads --help", code: 2) }
        }
        var request = CLIRequest(command: .downloads)
        request.downloads = options

        var state = send(request)
        guard let job = state.job else { fail(state.error ?? "Muskey didn't answer") }
        // Keeping an album moves a dozen files; the bound only stops a wait on an app that stopped answering.
        let deadline = Date().addingTimeInterval(300)
        while !state.done {
            guard Date() < deadline else { fail("Muskey didn't finish in 5 minutes") }
            Thread.sleep(forTimeInterval: 0.1)
            do {
                guard let next = try sendToMuskey(CLIRequest(command: .job, job: job)) else { fail("Muskey quit before it was done") }
                state = next
            } catch {
                fail(error.localizedDescription)
            }
        }
        if let message = state.message, !message.isEmpty { print(message) }
        if let error = state.error { fail(error) }
        exit(0)
    }
}
