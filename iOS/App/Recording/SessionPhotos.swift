import MapKit
import Photos
import UIKit

/// The photos taken while a session was recorded, which go with its album: the Photo sleeve shows one of them, and the
/// place where they were taken goes on the back of the sleeve. That needs access to the photo library, which Muskey asks
/// for only when the Photo sleeve is picked: reading the library before that would make iOS ask as well.
enum SessionPhotos {
    enum Access { case notAsked, allowed, refused }

    static var access: Access {
        if let mock { return mock }
        return read(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    /// Asks for the access the first time, and gives the answer.
    static func ask() async -> Access {
        if let mock { return mock == .notAsked ? .allowed : mock }
        return await read(PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    private static func read(_ status: PHAuthorizationStatus) -> Access {
        switch status {
        case .authorized, .limited: .allowed
        case .notDetermined: .notAsked
        default: .refused
        }
    }

    /// With mocks there is no photo library: the access is there and no photos are. `--photos=ask` and `--photos=refused`
    /// start without it.
    private static let mock: Access? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--mock") else { return nil }
        return arguments.contains("--photos=ask") ? .notAsked : arguments.contains("--photos=refused") ? .refused : .allowed
    }()

    /// The photos taken from `start` to `end`, oldest first, as the photo library's ids. Empty without access.
    static func taken(from start: Date, to end: Date) -> [String] {
        guard mock == nil, access == .allowed else { return [] }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", start as NSDate, end as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var ids: [String] = []
        assets.enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
        return ids
    }

    /// A photo at about `side` points square, nil when it's gone from the library.
    static func image(_ id: String, side: CGFloat) async -> UIImage? {
        guard access == .allowed, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.resizeMode = .fast
        let pixels = side * 3
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels), contentMode: .aspectFill,
                                                  options: options) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    /// The town where the first of the photos with a place was taken, like "Riverton, Avalon". Nil without one.
    static func place(of ids: [String]) async -> String? {
        guard !ids.isEmpty, access == .allowed else { return nil }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var location: CLLocation?
        assets.enumerateObjects { asset, _, stop in
            if let found = asset.location {
                location = found
                stop.pointee = true
            }
        }
        guard let location, let request = MKReverseGeocodingRequest(location: location) else { return nil }
        let items = try? await request.mapItems
        return items?.first?.addressRepresentations?.cityWithContext(.short) ?? items?.first?.addressRepresentations?.cityName
    }
}
