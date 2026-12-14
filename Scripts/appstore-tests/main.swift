import Foundation

// Checks AppStoreLookup on made-up answers of the App Store's lookup, with a throwaway defaults suite and no network.
// Run with `make appstore-test`.

var failures = 0
func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAIL line \(line): \(what)")
    }
}

func answer(_ results: String) -> AppStoreLookup.Answer? {
    AppStoreLookup.parse(Data(#"{"resultCount": 1, "results": [\#(results)]}"#.utf8))
}

func listing(_ answer: AppStoreLookup.Answer?) -> AppStoreLookup.Listing? {
    if case let .found(listing) = answer { return listing }
    return nil
}

let iPhone = #"{"kind": "software", "wrapperType": "software", "trackId": 6700000001, "bundleId": "com.lowtechguys.Muskey", "trackViewUrl": "https://apps.apple.com/us/app/muskey/id6700000001?uo=4"}"#
let mac = #"{"kind": "mac-software", "trackId": 6700000002, "bundleId": "com.lowtechguys.Muskey", "trackViewUrl": "https://apps.apple.com/us/app/muskey/id6700000002?mt=12"}"#
let other = #"{"kind": "software", "trackId": 6700000003, "bundleId": "com.example.Other", "trackViewUrl": "https://apps.apple.com/us/app/other/id6700000003"}"#

// MARK: Answers

let found = listing(answer(iPhone))
check(found?.id == "6700000001", "the iPhone app's ID, got \(found?.id ?? "nil")")
check(found?.page.absoluteString == "https://apps.apple.com/us/app/muskey/id6700000001", "the page without its query, got \(found?.page.absoluteString ?? "nil")")

check(listing(answer("\(mac), \(iPhone)"))?.id == "6700000001", "a Mac app with the same bundle ID is skipped")
check(answer(mac) == .notListed, "only a Mac app is not a listing")
check(answer(other) == .notListed, "another bundle ID is not a listing")
check(AppStoreLookup.parse(Data(#"{"resultCount": 0, "results": []}"#.utf8)) == .notListed, "no results is not listed")

check(AppStoreLookup.parse(Data("<html>Service Unavailable</html>".utf8)) == nil, "an HTML page can't be read")
check(AppStoreLookup.parse(Data(#"{"errorMessage": "Invalid value"}"#.utf8)) == nil, "an answer without results can't be read")
check(AppStoreLookup.parse(Data()) == nil, "an empty answer can't be read")

let textID = listing(answer(#"{"kind": "software", "trackId": "6700000004", "bundleId": "com.lowtechguys.Muskey"}"#))
check(textID?.id == "6700000004", "an ID written as text")
check(textID?.page.absoluteString == "https://apps.apple.com/app/id6700000004", "a page built from the ID when the answer has none")
check(answer(#"{"kind": "software", "trackId": "67<script>", "bundleId": "com.lowtechguys.Muskey"}"#) == .notListed, "an ID with other characters is skipped")
check(answer(#"{"kind": "software", "bundleId": "com.lowtechguys.Muskey"}"#) == .notListed, "a result without an ID is skipped")

// MARK: Pages

let built = "https://apps.apple.com/app/id42"
for link in [
    "http://apps.apple.com/us/app/muskey/id42",
    "https://apps.apple.com.example.com/app/id42",
    "https://apps.apple.com@example.com/app/id42",
    "https://user:pass@apps.apple.com/app/id42",
    "https://apps.apple.com:8443/app/id42",
    "https://example.com/?apps.apple.com",
    "javascript:alert(1)",
    "",
] {
    check(AppStoreLookup.page(link, id: "42").absoluteString == built, "\(link) gives the page built from the ID")
}
check(AppStoreLookup.page(nil, id: "42").absoluteString == built, "no link gives the page built from the ID")
check(AppStoreLookup.page("https://apps.apple.com/ro/app/muskey/id42#reviews", id: "42").absoluteString == "https://apps.apple.com/ro/app/muskey/id42", "a link of another storefront is kept, without its fragment")

// MARK: When to ask

let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
check(AppStoreLookup.isDue(lastAttempt: nil, now: now), "the first lookup is due")
check(!AppStoreLookup.isDue(lastAttempt: now, now: now), "not due right after a lookup")
check(!AppStoreLookup.isDue(lastAttempt: now - 23 * 3600, now: now), "not due after 23 hours")
check(AppStoreLookup.isDue(lastAttempt: now - 24 * 3600, now: now), "due after 24 hours")
check(!AppStoreLookup.isDue(lastAttempt: now + 3600, now: now), "not due when the clock moved back an hour")
check(AppStoreLookup.isDue(lastAttempt: now + 25 * 3600, now: now), "due when the clock moved back a day")

// MARK: Kept answers

let suite = "appstore-tests-\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!

check(AppStoreLookup.load(defaults) == nil, "nothing kept at first")
AppStoreLookup.save(.found(found!), to: defaults)
check(AppStoreLookup.load(defaults) == found, "a found listing is kept")

// An answer that can't be read saves nothing, so the kept listing stays.
if let unread = AppStoreLookup.parse(Data("<html>".utf8)) { AppStoreLookup.save(unread, to: defaults) }
check(AppStoreLookup.load(defaults) == found, "an unreadable answer leaves the kept listing")

AppStoreLookup.save(.notListed, to: defaults)
check(AppStoreLookup.load(defaults) == nil, "not listed forgets the kept listing")
check(defaults.object(forKey: AppStoreLookup.idKey) == nil && defaults.object(forKey: AppStoreLookup.pageKey) == nil, "not listed removes both keys")

defaults.set("12\"><script>", forKey: AppStoreLookup.idKey)
check(AppStoreLookup.load(defaults) == nil, "a kept ID with other characters is ignored")
defaults.set("42", forKey: AppStoreLookup.idKey)
defaults.set("https://example.com/app/id42", forKey: AppStoreLookup.pageKey)
check(AppStoreLookup.load(defaults)?.page.absoluteString == built, "a kept page on another site gives the page built from the ID")

defaults.removePersistentDomain(forName: suite)

if failures == 0 {
    print("appstore tests passed")
} else {
    print("\(failures) appstore tests failed")
    exit(1)
}
