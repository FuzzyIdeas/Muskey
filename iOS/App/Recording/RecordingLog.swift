import os

extension Logger {
    /// What keeps a recording going, or stops it, while nobody looks at the recording screen: the quick ways to start
    /// one, interruptions, route changes, write failures, the Live Activity's lifetime, and markers.
    static let recording = Logger(subsystem: "com.lowtechguys.Muskey", category: "Recording")
}
