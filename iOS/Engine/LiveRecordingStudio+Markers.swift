import Foundation
import os

/// Markers: the points that Mark drops while the recording runs or plays. They are kept in project.json and written at
/// once, so that a crash keeps them as it keeps the clips, and Discard takes them back with the rest of the changes.
extension LiveRecordingStudio {
    /// Two presses closer than this make one marker.
    static let markerSpacing: TimeInterval = 0.25

    @discardableResult
    func addMarker(at time: TimeInterval) -> StudioMarker? {
        guard var file = project, time.isFinite, time >= 0 else { return nil }
        // While the recording runs, its length on screen can lag the playhead by a moment.
        let end = max(duration, position) + Self.markerSpacing
        guard time <= end else { return nil }
        var markers = file.state.markers ?? []
        if markers.contains(where: { abs($0.time - time) < Self.markerSpacing }) { return nil }
        let marker = ProjectMarker(id: UUID(), time: time)
        markers.append(marker)
        markers.sort { $0.time < $1.time }
        file.state.markers = markers
        file.unsaved = true
        project = file
        persist(force: true)
        publish()
        Logger.recording.info("Marker \(markers.count) at \(String(format: "%.2f", time), privacy: .public) s")
        return StudioMarker(id: marker.id, time: marker.time)
    }

    func removeMarker(_ id: UUID) {
        guard var file = project, var markers = file.state.markers, let index = markers.firstIndex(where: { $0.id == id }) else { return }
        markers.remove(at: index)
        file.state.markers = markers.isEmpty ? nil : markers
        file.unsaved = true
        project = file
        persist(force: true)
        publish()
        Logger.recording.info("Marker \(index + 1) removed")
    }

    func nameMarker(_ id: UUID, _ name: String) {
        guard var file = project, var markers = file.state.markers, let index = markers.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let new = trimmed.isEmpty ? nil : trimmed
        guard markers[index].name != new else { return }
        markers[index].name = new
        file.state.markers = markers
        file.unsaved = true
        project = file
        persist(force: true)
        publish()
    }

    /// The markers of a project as the screen shows them, sorted by time.
    static func shownMarkers(_ state: ProjectState) -> [StudioMarker] {
        (state.markers ?? []).sorted { $0.time < $1.time }.map { StudioMarker(id: $0.id, time: $0.time, name: $0.name) }
    }
}
