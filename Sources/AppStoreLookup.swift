import Foundation

/// The App Store's listing of Muskey for iPhone and iPad: a lookup by the app's bundle ID, the answer kept in the
/// defaults, and when to ask again. Settings > Remote and the web remote show the link only while a listing is kept.
enum AppStoreLookup {
    /// What the App Store answered: the app's ID and page, or that the bundle ID has no listing.
    enum Answer: Equatable {
        case found(Listing)
        case notListed
    }

    struct Listing: Equatable {
        /// The numeric ID that `apps.apple.com/app/id<id>` and Safari's `apple-itunes-app` meta tag take.
        let id: String
        let page: URL
    }

    static let bundleID = "com.lowtechguys.Muskey"
    static let endpoint = URL(string: "https://itunes.apple.com/lookup?bundleId=\(bundleID)")!
    static let idKey = "appStoreID"
    static let pageKey = "appStorePage"
    /// A day between lookups.
    static let interval: TimeInterval = 24 * 3600

    /// The answer of the lookup, or nil when it can't be read. A Mac app with the same bundle ID is left out.
    static func parse(_ data: Data) -> Answer? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = object["results"] as? [[String: Any]]
        else { return nil }
        for result in results {
            guard result["bundleId"] as? String == bundleID, result["kind"] as? String != "mac-software" else { continue }
            let id: String? = switch result["trackId"] {
            case let number as NSNumber: number.stringValue
            case let text as String: text
            default: nil
            }
            guard let id, isID(id) else { continue }
            return .found(Listing(id: id, page: page(result["trackViewUrl"] as? String, id: id)))
        }
        return .notListed
    }

    /// The page from the answer when it is an https link on apps.apple.com, without its query, or else the page built
    /// from the ID.
    static func page(_ link: String?, id: String) -> URL {
        if let link, var parts = URLComponents(string: link), parts.scheme == "https", parts.host == "apps.apple.com",
           parts.user == nil, parts.password == nil, parts.port == nil
        {
            parts.query = nil
            parts.fragment = nil
            if let url = parts.url { return url }
        }
        return URL(string: "https://apps.apple.com/app/id\(id)")!
    }

    /// True for an ID of digits only, the only kind that goes into the web remote's HTML.
    static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 20 && text.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// True when no lookup was made yet, or when a day or more passed since the last one, also when the clock moved back.
    static func isDue(lastAttempt: Date?, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        return abs(now.timeIntervalSince(lastAttempt)) >= interval
    }

    /// The listing that the last answer found, or nil.
    static func load(_ defaults: UserDefaults) -> Listing? {
        guard let id = defaults.string(forKey: idKey), isID(id) else { return nil }
        return Listing(id: id, page: page(defaults.string(forKey: pageKey), id: id))
    }

    /// Keeps a found listing, and forgets the kept one when the App Store has none.
    static func save(_ answer: Answer, to defaults: UserDefaults) {
        switch answer {
        case let .found(listing):
            defaults.set(listing.id, forKey: idKey)
            defaults.set(listing.page.absoluteString, forKey: pageKey)
        case .notListed:
            defaults.removeObject(forKey: idKey)
            defaults.removeObject(forKey: pageKey)
        }
    }

    /// Asks the App Store, without cookies, a cache or anything about the person. Nil when the request fails or the
    /// answer can't be read.
    static func fetch() async -> Answer? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        // Fixed values, so the request doesn't carry the Mac's languages either.
        configuration.httpAdditionalHeaders = ["User-Agent": "Muskey", "Accept": "application/json", "Accept-Language": "en"]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: endpoint),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return parse(data)
    }
}
