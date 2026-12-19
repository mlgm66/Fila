import CoreGraphics
import FilaFormats
import FilaMedia
import FilaProtocol
import Foundation

/// The images beside the one being viewed, in the order the folder shows them,
/// so a swipe lands on the image the next row would have opened.
///
/// Membership is by name, which is all a listing knows without opening every
/// file. A file that claims to be an image and is not shows its own refusal
/// on its own page, the way it would have if it had been tapped.
struct ImageGallery: Sendable {
    let directory: String
    let entries: [FileNode]
    /// The image on screen. The viewer container keeps it current, so reopening
    /// as Image after trying another format starts where the user was.
    var index: Int

    func path(at index: Int) -> String {
        let name = entries[index].name
        return directory == "/" ? "/" + name : directory + "/" + name
    }

    @MainActor
    func thumbnail(at index: Int) async -> CGImage? {
        let node = entries[index]
        guard node.kind == .regular else { return nil }
        let path = path(at: index)
        let session = FileSession.shared
        return await ThumbnailService.shared.thumbnail(
            path: path, modified: node.modified, byteCount: node.size, maxPixelSize: ImageOverview.thumbnailSize,
        ) {
            try await session.perform(retryOnDisconnect: true) {
                try await $0.open(path, flags: O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
            }
        }
    }

    /// Nil unless there is somewhere to swipe to. Every file tap waits for
    /// this, so anything that is not an image by name returns at once. The
    /// filter runs off the main thread: a folder can show tens of thousands of
    /// rows, and an extension the format table does not name costs a `UTType`
    /// lookup.
    @MainActor
    static func collect(_ nodes: [FileNode], in directory: String, around name: String) async -> ImageGallery? {
        guard FileFormat.detect(name: name) == .image else { return nil }
        let overrides = AppPreferences.shared.associatedFormats
        return await Task.detached(priority: .userInitiated) {
            let entries = nodes.filter { node in
                let kind = node.kind == .symbolicLink ? node.link?.resolvedKind : node.kind
                guard kind == .regular, FileFormat.detect(name: node.name) == .image else { return false }
                if node.name != name, let association = FileAssociation.matching(node.name),
                   let format = overrides[association.suffix], format != .image, association.formats.contains(format)
                {
                    return false
                }
                return true
            }
            guard entries.count > 1, let index = entries.firstIndex(where: { $0.name == name }) else { return nil }
            return ImageGallery(directory: directory, entries: entries, index: index)
        }.value
    }
}
