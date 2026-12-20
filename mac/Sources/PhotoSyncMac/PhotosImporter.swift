import Foundation
import Photos

/// Adds files to the Photos library. When iCloud Photos is turned on in Photos,
/// Photos uploads everything added here to iCloud by itself.
enum PhotosImporter {
    private final class Box: @unchecked Sendable { var id: String? }

    static func requestAccess(_ level: PHAccessLevel) async -> Bool {
        var status = PHPhotoLibrary.authorizationStatus(for: level)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: level)
        }
        // rawValue 4 = .limited (not exposed on every macOS SDK)
        return status == .authorized || status.rawValue == 4
    }

    /// Names of your own albums in Photos (these sync with iCloud Photos, so they're all
    /// listed even if the photos in them aren't downloaded). Shared albums are left out:
    /// apps aren't allowed to add to those.
    static func albumNames() -> [String] {
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var names = Set<String>()
        result.enumerateObjects { collection, _, _ in
            if let title = collection.localizedTitle, !title.isEmpty { names.insert(title) }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Finds the album with this name, creating it if needed.
    static func album(named name: String) async throws -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title == %@", name)
        if let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject {
            return existing
        }
        let box = Box()
        try await PHPhotoLibrary.shared().performChanges {
            box.id = PHAssetCollectionChangeRequest
                .creationRequestForAssetCollection(withTitle: name)
                .placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id = box.id else { return nil }
        return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
    }

    /// Copies the file into the Photos library. Returns the new asset's identifier.
    static func importFile(_ url: URL, isVideo: Bool, originalName: String,
                           date: Date?, album: PHAssetCollection?) async throws -> String? {
        let box = Box()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = originalName
            options.shouldMoveFile = false
            request.addResource(with: isVideo ? .video : .photo, fileURL: url, options: options)
            if let date { request.creationDate = date }
            if let placeholder = request.placeholderForCreatedAsset {
                box.id = placeholder.localIdentifier
                if let album, let change = PHAssetCollectionChangeRequest(for: album) {
                    change.addAssets([placeholder] as NSArray)
                }
            }
        }
        return box.id
    }
}
