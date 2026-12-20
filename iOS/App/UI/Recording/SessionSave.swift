import SwiftUI

/// Save of a long recording: the recording written into Recordings under a name, then the tracks that are on as its
/// album. The Save sheet runs it with what the sheet shows, and Save changes runs it again with the settings of the
/// last Save, in the session view and under the album.
@MainActor
enum SessionSave {
    enum Step: Equatable {
        case recording
        case tracks(done: Int, total: Int)
    }

    enum Result {
        case failed
        /// The recording was written, with no album since no track was on.
        case recording
        case album(SessionAlbum)
    }

    /// Writes the recording with `saveRecording`, then the album of `request`, which is nil when no track is on.
    static func run(_ studio: RecordingStudio, name: String, saveRecording: (String) async -> Bool,
                    request: () async -> SessionExportRequest?, step: @escaping @MainActor (Step) -> Void) async -> Result {
        step(.recording)
        guard await saveRecording(name) else { return .failed }
        guard let request = await request() else { return .recording }
        let total = request.rows.count(where: \.on)
        guard total > 0 else { return .recording }
        step(.tracks(done: 0, total: total))
        do {
            return try .album(await studio.exportAlbum(request) { done, total in step(.tracks(done: done, total: total)) })
        } catch {
            return .failed
        }
    }

    /// Save changes: the recording and its album written again with the album's name, sleeve, place, photos and format,
    /// and the tracks that overlap its tracks, as the Save sheet would open on them. `name` names a recording that has
    /// no album, and `format` is used for an album made before its format was kept.
    static func changes(_ studio: RecordingStudio, name: String, format: SessionFormat, saveRecording: (String) async -> Bool,
                        step: @escaping @MainActor (Step) -> Void = { _ in }) async -> Result {
        let album = studio.sessionAlbum
        return await run(studio, name: album?.name ?? name, saveRecording: saveRecording, request: {
            guard let album else { return nil }
            return await request(studio, again: album, format: format)
        }, step: step)
    }

    private static func request(_ studio: RecordingStudio, again album: SessionAlbum, format: SessionFormat) async -> SessionExportRequest {
        let sleeve = album.sleeve.style == .photo ? album.sleeve : SessionSleeve(style: album.sleeve.style, seed: album.sleeve.seed, photo: nil)
        var photo: UIImage?
        if sleeve.style == .photo, let id = sleeve.photo { photo = await SessionPhotos.image(id, side: 400) }
        let cover = SessionSleeveArt.cover(source: studio.sleeveSource(), sleeve: sleeve, name: album.name, photo: photo)
        return SessionExportRequest(name: album.name, rows: studio.exportRows(), sleeve: sleeve, cover: cover, place: album.place,
                                    photos: album.photos ?? [], format: album.format ?? format)
    }
}

extension SessionSleeveArt {
    /// The sleeve as a square JPEG for the tracks' cover, nil when it can't be drawn.
    @MainActor
    static func cover(source: SessionSleeveSource, sleeve: SessionSleeve, name: String, photo: UIImage?) -> Data? {
        let renderer = ImageRenderer(content: SessionSleeveArt(source: source, sleeve: sleeve, name: name, photo: photo).frame(width: 400, height: 400))
        renderer.scale = 3
        renderer.isOpaque = true
        guard let image = renderer.uiImage, let jpeg = image.jpegData(compressionQuality: 0.9) else { return nil }
        return TagEdit.cover(from: jpeg)
    }
}
