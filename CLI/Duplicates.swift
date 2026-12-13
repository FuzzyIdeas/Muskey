import Foundation

/// `muskey duplicates`: scans the music folders for songs that they hold more than once, and lists them.
enum DuplicatesCommand {
    static let help = """
    Usage: muskey duplicates [--json]

    List the songs that the music folders of Settings > Library hold more than once: the same file twice, or the same
    recording in two files, like an AAC and an MP3 of one song. Songs that differ only slightly, like another intro, a
    live take or a remaster of another length, are not listed. The first copy of each song is the one to keep: lossless,
    then the highest bitrate, then the copy in an album. The list moves nothing. Settings > Library > Duplicates moves
    the other copies to the Trash.

    Options:
          --json               Print the list as JSON
      -h, --help               Print this help
    """

    static func run(_ arguments: [String]) -> Never {
        var options = CLIDuplicates()
        for argument in arguments {
            switch argument {
            case "-h", "--help":
                print(help)
                exit(0)
            case "--json": options.json = true
            default: fail("unknown option \(argument). See muskey duplicates --help", code: 2)
            }
        }
        var request = CLIRequest(command: .duplicates)
        request.duplicates = options

        var state = send(request)
        guard let job = state.job else { fail(state.error ?? "Muskey didn't answer") }
        let progress = Progress()
        progress.quiet = options.json
        // The first scan of a large library decodes every song that has another of nearly the same length, which takes
        // minutes. The bound only stops a wait on an app that stopped answering.
        let deadline = Date().addingTimeInterval(3600)
        while !state.done {
            guard Date() < deadline else { fail("Muskey didn't finish in an hour") }
            progress.show(state.step, state.progress)
            Thread.sleep(forTimeInterval: 0.25)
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
