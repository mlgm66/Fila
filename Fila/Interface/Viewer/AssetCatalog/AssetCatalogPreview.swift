#if FILA_FULL
import CFilaAssetCatalog
import CoreGraphics
import FilaBackendUI
import FilaClient
import FilaFormats
import Foundation

actor AssetCatalogPreview {
    struct Entry: Sendable {
        let index: Int
        let name: String
        let size: CGSize
    }

    nonisolated let entries: [Entry]
    private let staged: StagedViewerFile
    private let catalog: FilaCoreAssetCatalog
    private let thumbnails = NSCache<NSNumber, CGImage>()

    private init?(staged: StagedViewerFile) {
        guard let catalog = FilaCoreAssetCatalog(url: staged.file, maximumEntries: 50_000) else { return nil }
        self.staged = staged
        self.catalog = catalog
        thumbnails.totalCostLimit = 16 * 1024 * 1024
        thumbnails.countLimit = 96
        entries = catalog.images.enumerated().map { index, image in
            Entry(index: index, name: image.name, size: image.size)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @MainActor
    static func open(_ file: DescriptorFile) async throws -> AssetCatalogPreview {
        defer { file.close() }
        let directory = try await FileSession.shared.makeTemporaryDirectory()
        let staged = StagedViewerFile(file: directory.appendingPathComponent("Assets.car"))
        let descriptor = try file.duplicate()
        return try await DescriptorIO.blocking { isCancelled in
            try DescriptorIO.copyAndClose(
                descriptor, to: staged.file, limit: PreviewLimits.fileByteCount, isCancelled: isCancelled,
            )
            guard !isCancelled() else { throw CancellationError() }
            guard let catalog = AssetCatalogPreview(staged: staged) else { throw ViewerFailure.readFailed(EINVAL) }
            return catalog
        }
    }

    func firstImage() throws -> (index: Int, image: CGImage) {
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            if let image = image(entry) { return (index, image) }
        }
        throw ViewerFailure.unsupportedContent(String(localized: "No Items"))
    }

    func image(_ entry: Entry) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return catalog.copyImage(
            at: entry.index,
            maximumSize: PreviewLimits.imagePixelSize,
            maximumSourceSize: PreviewLimits.imagePixelSize,
        )
    }

    func thumbnail(_ entry: Entry) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let key = NSNumber(value: entry.index)
        if let image = thumbnails.object(forKey: key) {
            return image
        }
        guard let image = catalog.copyImage(
            at: entry.index, maximumSize: ImageOverview.thumbnailSize, maximumSourceSize: PreviewLimits.imagePixelSize,
        ), !Task.isCancelled else { return nil }
        thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }
}
#endif
