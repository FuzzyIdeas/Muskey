import AppIntents
import SwiftUI
import WidgetKit

/// Record in Control Center, on the Lock Screen and on the Action button: starts a new recording, with the recording's
/// Live Activity, without opening the app when iOS allows it (`NewRecordingIntent`).
struct RecordControl: ControlWidget {
    static let kind = "com.lowtechguys.Muskey.Record"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: NewRecordingIntent()) {
                Label("Record", systemImage: "record.circle")
            }
        }
        .displayName("Record")
    }
}
