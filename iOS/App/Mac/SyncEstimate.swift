import Foundation

/// What a sync of a Mac's folder would copy here, for the questions that confirm a sync: the Mac's files against the
/// files of the Muskey folder, the storage free on this device, and how long the copy takes at a measured speed.
enum SyncEstimate {
    /// The size of each file of the Muskey folder by its path, as the sync names it, without the folders that the sync
    /// leaves alone. Nothing is hashed, so it takes a moment even for a large folder.
    static func localSizes(_ root: URL) -> [String: Int64] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        // The folders of a path with their links followed, as LocalFolder.scan names them.
        let prefix = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [:] }
        var sizes: [String: Int64] = [:]
        for case let url as URL in walker {
            let full = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
            guard full.hasPrefix(prefix + "/") else { continue }
            let path = String(full.dropFirst(prefix.count + 1))
            if path == "Inbox" || path == LocalFolder.backupsName {
                walker.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            sizes[path] = Int64(values.fileSize ?? 0)
        }
        return sizes
    }

    /// The files of the Mac that the Muskey folder doesn't have at the same path with the same size.
    static func missing(_ files: [MacWire.SyncSize.File], local: [String: Int64]) -> (bytes: Int64, count: Int) {
        var bytes: Int64 = 0, count = 0
        for file in files where local[file.path] != file.size {
            bytes += file.size
            count += 1
        }
        return (bytes, count)
    }

    /// Seconds that a copy of `files` files of `bytes` in all takes at `speed`. Each file is a request of its own, which
    /// waits for its first byte as long as the measurement did.
    static func seconds(bytes: Int64, files: Int, speed: SyncSpeed) -> Double {
        Double(max(0, bytes)) / max(1, speed.bytesPerSecond) + Double(max(0, files)) * speed.firstByte
    }

    /// The storage free on this iPhone or iPad for files that someone asked for, as iOS counts it.
    static func freeBytes() -> Int64? {
        (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }
}

/// A download of a few seconds that only counts its bytes, timed from the Mac's answer until `seconds` passed or
/// `limit` bytes arrived, whichever comes first. Its own session, so the bytes don't wait behind other requests.
final class SyncSpeedProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let seconds = 3.0
    static let limit = 24 << 20
    /// Fewer bytes than this measure the round trip more than the speed.
    static let least = 256 * 1024

    private let lock = NSLock()
    private var continuation: CheckedContinuation<SyncSpeed, Error>?
    private var sent = Date()
    private var answered: Date?
    private var bytes = 0

    static func run(_ request: URLRequest) async throws -> SyncSpeed {
        let probe = SyncSpeedProbe()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration, delegate: probe, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                probe.lock.withLock {
                    probe.continuation = continuation
                    probe.sent = Date()
                }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func finish(_ result: Result<SyncSpeed, Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<SyncSpeed, Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }

    /// The speed from the bytes so far, or a failure when too few arrived to tell.
    private func measured() -> Result<SyncSpeed, Error> {
        lock.withLock {
            guard let answered, bytes >= Self.least else { return .failure(URLError(.timedOut)) }
            let seconds = max(0.001, Date().timeIntervalSince(answered))
            return .success(SyncSpeed(bytesPerSecond: Double(bytes) / seconds, firstByte: answered.timeIntervalSince(sent)))
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        // A Mac without the measurement answers 404.
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            finish(.failure(URLError(.badServerResponse)))
            return completionHandler(.cancel)
        }
        lock.withLock { answered = Date() }
        // The bytes may stop coming, so the time is up whether or not more arrive.
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.seconds) { [weak self, weak dataTask] in
            guard let self else { return }
            finish(measured())
            dataTask?.cancel()
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let full = lock.withLock {
            bytes += data.count
            return bytes >= Self.limit
        }
        guard full else { return }
        finish(measured())
        dataTask.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // A measurement that was cut short already finished, and the Mac sends fewer bytes than asked for at most.
        finish(error.map { .failure($0) } ?? measured())
    }
}

extension MacLink {
    func syncSize(of mac: MacInfo, folder: String?, compare: Bool) async throws -> SyncSize {
        var query: [URLQueryItem] = []
        if let folder { query.append(URLQueryItem(name: "path", value: folder)) }
        if compare { query.append(URLQueryItem(name: "files", value: "1")) }
        // Someone waits for the answer on a sheet that asks whether to sync, so a Mac that didn't answer lately is asked.
        let answer: MacWire.SyncSize = try await get("/api/sync/size", query: query, mac: mac, timeout: 25, asks: true)
        var size = SyncSize(bytes: answer.bytes, files: answer.count)
        if compare, let files = answer.files {
            let root = Library.folder
            let missing = await Task.detached(priority: .userInitiated) { SyncEstimate.missing(files, local: SyncEstimate.localSizes(root)) }.value
            size.missingBytes = missing.bytes
            size.missingFiles = missing.count
        }
        return size
    }

    func measureSpeed(of mac: MacInfo) async throws -> SyncSpeed {
        let route = try await route(for: mac, asks: true)
        let request = makeRequest("/api/sync/speed", query: [URLQueryItem(name: "bytes", value: String(SyncSpeedProbe.limit))], mac: mac, route: route)
        return try await SyncSpeedProbe.run(request)
    }
}
