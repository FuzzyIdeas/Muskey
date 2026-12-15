import AppIntents
import SwiftUI
import WidgetKit

/// Record among the Lock Screen widgets under the clock: a round record button that starts a new recording, the same
/// way as the Record control does (`NewRecordingIntent`). iOS lists controls apart from widgets, so the control alone
/// never showed in the widget gallery.
struct RecordWidget: Widget {
    static let kind = "com.lowtechguys.Muskey.RecordWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: RecordWidgetTimeline()) { _ in
            RecordWidgetView()
        }
        .configurationDisplayName("Record")
        .supportedFamilies([.accessoryCircular])
    }
}

/// One entry that never changes: the button looks the same at any time.
struct RecordWidgetTimeline: TimelineProvider {
    struct Entry: TimelineEntry {
        let date: Date
    }

    func placeholder(in context: Context) -> Entry { Entry(date: .now) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

/// A ring with a dot inside, like the record button of the recording screen. The Lock Screen draws it in its own tint,
/// and the dot takes the accent when the Lock Screen is tinted.
struct RecordWidgetView: View {
    var body: some View {
        Button(intent: NewRecordingIntent()) {
            GeometryReader { space in
                let side = min(space.size.width, space.size.height)
                ZStack {
                    Circle()
                        .strokeBorder(lineWidth: side * 0.05)
                        .padding(side * 0.14)
                    Circle()
                        .frame(width: side * 0.36, height: side * 0.36)
                        .widgetAccentable()
                }
                .frame(width: space.size.width, height: space.size.height)
            }
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Record")
        .containerBackground(for: .widget) { AccessoryWidgetBackground() }
    }
}
