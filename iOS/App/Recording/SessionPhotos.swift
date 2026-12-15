import MapKit
import Photos
import UIKit

/// The photos taken while a session was recorded, which go with its album: the Photo sleeve shows one of them, and the
/// place where they were taken goes on the back of the sleeve. Photos needs access to the photo library, which is asked
/// for the first time that the Export sheet opens.
enum SessionPhotos {
    /// The photos taken from `start` to `end`, oldest first, as the photo library's ids. Empty without access.
    static func taken(from start: Date, to end: Date) async -> [String] {
        guard !ProcessInfo.processInfo.arguments.contains("--mock") else { return [] }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { return [] }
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
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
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

    /// The town where the first of the photos with a place was taken, like "Cluj-Napoca, Romania". Nil without one.
    static func place(of ids: [String]) async -> String? {
        guard !ids.isEmpty else { return nil }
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
