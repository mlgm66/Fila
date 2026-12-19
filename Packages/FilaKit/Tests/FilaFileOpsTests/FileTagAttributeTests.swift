import Darwin
@testable import FilaFileOps
import FilaProtocol
import Foundation
import Testing

@Suite("File tag attribute")
struct FileTagAttributeTests {
    @Test func checksBothIdentityAndMetadataBeforeWriting() throws {
        let scratch = Scratch()
        let path = scratch.file("a.txt", contents: "contents")
        let operations = FileOperations(bootstrapRoot: "")
        let details = try operations.details(of: path)
        let volume = try operations.volumeInfo(for: path)
        let original = FileTagWriteExpectation(device: volume.deviceIdentifier, inode: details.node.inode,
                                               creation: details.node.created, data: nil)
        var tags = try LocalFileTags(data: nil)
        tags.insert(FileTagValue(name: "Blue", color: .blue))
        let encoded = try tags.encoded()
        let blue = try #require(encoded)
        func write(_ data: Data?, expecting expectation: FileTagWriteExpectation) throws {
            let change = AttributeChange(extendedAttribute: (LocalFileTags.attribute, data), tagExpectation: expectation)
            #expect(AttributeChange(decoding: change.encoded()) == change)
            try operations.setAttributes(change, at: path)
        }

        try write(blue, expecting: original)
        let conflict = #expect(throws: FilaFailure.self) { try write(nil, expecting: original) }
        #expect(conflict?.systemError == EBUSY)
        let other = FileTagWriteExpectation(device: original.device, inode: original.inode + 1,
                                            creation: original.creation, data: blue)
        let replaced = #expect(throws: FilaFailure.self) { try write(nil, expecting: other) }
        #expect(replaced?.systemError == ESTALE)
        #expect(try operations.extendedAttribute(LocalFileTags.attribute, at: path) == blue)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "contents")
    }
}
