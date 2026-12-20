import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVStems")

/// The instruments of the song that plays on the TV. The TV has no model to separate them, so the Mac that has the song
/// separates it, as it does for an iPhone that streams the song (`POST /api/separate`), and sends the stems packed as
/// AAC, which the TV unpacks into the stems cache format that the engine plays.
enum TVStemsFetch {
    private struct Job: Decodable {
        var error: String?
        var job: String?
        var progress: Double?
        var done: Bool
        var file: String?
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The part of the progress that the separation takes. The download and the unpacking take the rest.
    private static let separationShare = 0.85
    /// A separation that doesn't move for this long is given up.
    private static let stall: TimeInterval = 90

    /// The stems of the song, separated by the Mac at `base`, in a stems file at `target`. `progress` gets the part
    /// done, from 0 to 1.
    static func stems(of entry: String, base: URL, key: String, to target: URL,
                      progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        var job: Job = try await decode(call(base, "/api/separate", method: "POST", body: ["song": entry], key: key))
        guard let id = job.job else { throw Failure(message: job.error ?? "The Mac didn't start the separation") }
        log.info("the Mac separates \(entry, privacy: .public) as job \(id, privacy: .public)")
        var last = -1.0, moved = Date()
        do {
            while !job.done {
                if let error = job.error { throw Failure(message: error) }
                try await Task.sleep(for: .milliseconds(700))
                job = try await decode(call(base, "/api/job/\(id)", key: key))
                let value = job.progress ?? 0
                if value > last + 0.0001 {
                    last = value
                    moved = Date()
                } else if Date().timeIntervalSince(moved) > stall {
                    throw Failure(message: "The separation stopped moving")
                }
                await progress(max(0, min(1, value)) * separationShare)
            }
        } catch {
            // The Mac stops a job that nobody waits for anymore. The request goes out from a detached task, since
            // URLSession refuses to start one in a task that was cancelled.
            Task.detached { _ = try? await call(base, "/api/cancel/\(id)", method: "POST", key: key) }
            throw error
        }
        if let error = job.error { throw Failure(message: error) }
        guard let path = job.file, var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw Failure(message: "The Mac has no stems for the song")
        }
        components.path = path
        components.queryItems = [URLQueryItem(name: "packed", value: "aac")]
        guard let url = components.url else { throw Failure(message: "The Mac has no stems for the song") }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: MacReach.keyHeader)
        request.timeoutInterval = 60
        let downloaded = try await TVDownload.file(for: request) { value in
            progress(separationShare + (1 - separationShare) * 0.8 * value)
        }
        defer { try? FileManager.default.removeItem(at: downloaded) }
        try await Task.detached(priority: .userInitiated) { () throws -> Void in
            let fm = FileManager.default
            try? fm.removeItem(at: target)
            // A Mac that can't pack the stems sends the stems file itself.
            if StemsPack.isPacked(downloaded) {
                try StemsPack.unpack(downloaded, to: target)
            } else {
                try fm.moveItem(at: downloaded, to: target)
            }
        }.value
        await progress(1)
        return target
    }

    private static func call(_ base: URL, _ path: String, method: String = "GET", body: [String: String]? = nil, key: String) async throws -> Data {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        components.path = path
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: MacReach.keyHeader)
        request.timeoutInterval = 15
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200 ..< 300).contains(status) else {
            // The Mac answers a refusal with its reason as text, such as "Send the song" for a song that it doesn't have.
            throw Failure(message: String(data: data, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 } ?? "The Mac answered \(status)")
        }
        return data
    }

    private static func decode(_ data: Data) throws -> Job {
        try JSONDecoder().decode(Job.self, from: data)
    }
}
