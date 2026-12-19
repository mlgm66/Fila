import FilaBackendUI
import FilaFormats
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

extension FileActions {
    private enum PhotoSource: Hashable {
        case file(String)
        case catalog(String, Int)
    }

    private static var savingToPhotos: Set<PhotoSource> = []

    func saveToPhotosAction(
        for path: String,
        format: FileFormat? = nil,
        snapshot: StagedViewerFile? = nil,
    ) -> UIAction? {
        let type: PHAssetResourceType
        let suffix = (path as NSString).pathExtension.lowercased()
        switch format ?? FileFormat.detect(name: path) {
        case .image where ["jpg", "jpeg", "jpe", "png", "heic", "heif", "gif", "tif", "tiff", "dng"].contains(suffix):
            type = .photo
        case .video where ["mov", "mp4", "m4v"].contains(suffix):
            type = .video
        default: return nil
        }
        return saveToPhotosAction(source: .file(path), type: type) { [session] in
            if let snapshot { return snapshot }
            return StagedViewerFile(file: try await session.stage(path))
        }
    }

    func saveCatalogImageToPhotosAction(_ image: CGImage, name: String, at index: Int, in path: String) -> UIAction {
        saveToPhotosAction(source: .catalog(path, index), type: .photo) { [self] in
            try await stageCatalogImage(image, name: name)
        }
    }

    func shareCatalogImage(_ image: CGImage, name: String) {
        Task {
            do {
                share(try await stageCatalogImage(image, name: name))
            } catch {
                report(error)
            }
        }
    }

    private func stageCatalogImage(_ image: CGImage, name: String) async throws -> StagedViewerFile {
        let stem = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        let filename = Self.isItemName(stem) ? stem + ".png" : "Image.png"
        let directory = try await session.makeTemporaryDirectory()
        let staged = StagedViewerFile(file: directory.appendingPathComponent(filename))
        let file = staged.file
        try await Task.detached(priority: .userInitiated) {
            guard let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw ViewerFailure.writeFailed(EIO) }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw ViewerFailure.writeFailed(EIO) }
        }.value
        return staged
    }

    private func saveToPhotosAction(
        source: PhotoSource, type: PHAssetResourceType, stage: @escaping () async throws -> StagedViewerFile,
    ) -> UIAction {
        UIAction(
            title: String(localized: "Save to Photos"),
            image: UIImage(systemName: "square.and.arrow.down"),
        ) { [self] _ in
            saveToPhotos(source, type: type, stage: stage)
        }
    }

    private func saveToPhotos(
        _ source: PhotoSource, type: PHAssetResourceType, stage: @escaping () async throws -> StagedViewerFile,
    ) {
        guard Self.savingToPhotos.insert(source).inserted else { return }
        Task {
            defer { Self.savingToPhotos.remove(source) }
            var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if status == .notDetermined {
                status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            }
            guard status == .authorized || status == .limited else {
                let title = String(localized: "Save to Photos")
                let message = String(localized: "Allow Fila to add photos in Settings to save photos and videos.")
                if let presenter = activePresenter {
                    presenter.presentMessage(title, message: message)
                } else {
                    FeedbackAlert.show(title, message: message)
                }
                return
            }
            do {
                let staged = try await stage()
                defer { withExtendedLifetime(staged) {} }
                let file = staged.file
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: type, fileURL: file, options: nil)
                }
                Toast.show(String(localized: "Saved to Photos"))
            } catch {
                report(error)
            }
        }
    }
}
