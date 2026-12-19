import FilaProtocol
import Testing

@Suite("File node capabilities")
struct FileNodeTests {
    @Test
    func `A regular file is shareable`() {
        #expect(node(.regular).isShareable)
    }

    @Test
    func `A link to a regular file is shareable`() {
        #expect(node(.symbolicLink, link: SymbolicLink(target: "/etc/hosts", resolvedKind: .regular)).isShareable)
    }

    @Test(arguments: [FileKind.fifo, .socket, .blockDevice, .characterDevice, .unknown])
    func `Special files cannot be shared`(_ kind: FileKind) {
        #expect(!node(kind).isShareable)
    }

    @Test(arguments: [FileKind.directory, .fifo, .socket, .blockDevice, .characterDevice, .unknown])
    func `A link to anything but a regular file is not shareable`(_ kind: FileKind) {
        #expect(!node(.symbolicLink, link: SymbolicLink(target: "/somewhere", resolvedKind: kind)).isShareable)
    }

    @Test
    func `A dangling link is not shareable`() {
        #expect(!node(.symbolicLink, link: SymbolicLink(target: "/missing", resolvedKind: nil)).isShareable)
    }

    @Test(arguments: [nil as UInt32?, 0, 1])
    func `Directory occupancy retains all three states over XPC`(entryCount: UInt32?) {
        var folder = node(.directory)
        folder.directoryEntryCount = entryCount
        #expect(FileNode(decoding: folder.encoded()) == folder)
    }

    @Test
    func `A folder can be browsed and shared while a link to a folder can be browsed`() {
        let folder = node(.directory)
        #expect(folder.isNavigable)
        #expect(folder.isShareable)
        let link = node(.symbolicLink, link: SymbolicLink(target: "/tmp", resolvedKind: .directory))
        #expect(link.isNavigable)
        #expect(!link.isShareable)
    }

    private func node(_ kind: FileKind, link: SymbolicLink? = nil) -> FileNode {
        FileNode(
            name: "item",
            kind: kind,
            size: 0,
            allocatedSize: 0,
            modified: 0,
            created: 0,
            accessed: 0,
            mode: 0,
            ownerID: 501,
            groupID: 501,
            systemFlags: 0,
            linkCount: 1,
            inode: 42,
            link: link,
        )
    }
}
