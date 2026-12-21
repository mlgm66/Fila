import Darwin
@testable import FilaFileOps
import FilaProtocol
import Foundation
import Testing

@Suite("Shared Inbox")
struct SharedInboxTests {
    @Test
    func `Imports preserve existing names and source bytes`() throws {
        let scratch = Scratch()
        let group = URL(fileURLWithPath: scratch.directory("group"))
        let source = URL(fileURLWithPath: scratch.path("example.txt"))
        try Data("first".utf8).write(to: source)
        let inbox = try SharedInbox.directory(in: group)
        try SharedInbox.save(source, suggestedName: "example.txt", in: inbox)
        try Data("second".utf8).write(to: source)
        try SharedInbox.save(source, suggestedName: "example.txt", in: inbox)
        #expect(try String(contentsOf: inbox.appendingPathComponent("example.txt"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: inbox.appendingPathComponent("example(1).txt"), encoding: .utf8) == "second")
        #expect(try String(contentsOf: source, encoding: .utf8) == "second")
        #expect(throws: (any Error).self) { try SharedInbox.save(source, suggestedName: "../escape", in: inbox) }
    }

    @Test
    func `An Inbox symlink is not a writable destination`() throws {
        let scratch = Scratch()
        let group = URL(fileURLWithPath: scratch.directory("group"))
        let outside = scratch.directory("outside")
        #expect(symlink(outside, group.appendingPathComponent("Inbox").path) == 0)
        #expect(throws: (any Error).self) { try SharedInbox.directory(in: group) }
    }

    @Test
    func `Provisioning profile parser extracts App Group identifiers`() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Entitlements</key>
            <dict>
                <key>com.apple.security.application-groups</key>
                <array>
                    <string>group.team.fila</string>
                    <string>$(UNRESOLVED)</string>
                    <string></string>
                    <string>group.wiki.qaq.fila</string>
                </array>
            </dict>
        </dict>
        </plist>
        """
        var cms = Data([0x30, 0x82, 0x01, 0x00, 0x06, 0x09])
        cms.append(Data(plist.utf8))
        cms.append(Data([0x31, 0x00, 0xFF]))
        #expect(SharedInbox.provisioningGroupIdentifiers(from: cms) == ["group.team.fila", "group.wiki.qaq.fila"])
        #expect(SharedInbox.provisioningGroupIdentifiers(from: Data("not a profile".utf8)).isEmpty)
    }

    @Test
    func `Sanitized names handle slashes, blanks, and traversal`() {
        #expect(SharedInbox.sanitizedName("AC/DC - Back in Black", fallback: "track.m4a") == "AC-DC - Back in Black")
        #expect(SharedInbox.sanitizedName("   ", fallback: "track.m4a") == "track.m4a")
        #expect(SharedInbox.sanitizedName("..", fallback: "track.m4a") == "track.m4a")
        #expect(SharedInbox.sanitizedName(nil, fallback: "../") == "..-")
        #expect(SharedInbox.sanitizedName("a\0b", fallback: "track.m4a") == "a-b")
        #expect(SharedInbox.sanitizedName("", fallback: "..") == "Untitled")
    }

    @Test
    func `Saves directories and appends preferred extension when source has none`() throws {
        let scratch = Scratch()
        let inbox = try SharedInbox.directory(in: URL(fileURLWithPath: scratch.directory("group")))
        let raw = URL(fileURLWithPath: scratch.path("payload"))
        try Data("audio".utf8).write(to: raw)
        let savedFile = try SharedInbox.save(raw, suggestedName: "Track", in: inbox, preferredExtension: "m4a")
        #expect(savedFile.lastPathComponent == "Track.m4a")

        let folder = URL(fileURLWithPath: scratch.directory("album"))
        try Data("one".utf8).write(to: folder.appendingPathComponent("One.m4a"))
        let savedFolder = try SharedInbox.save(folder, suggestedName: "Album", in: inbox)
        #expect(savedFolder.lastPathComponent == "Album")
        #expect(try String(contentsOf: savedFolder.appendingPathComponent("One.m4a"), encoding: .utf8) == "one")
    }

    @Test
    func `Drain moves files and folders with collision safety and skips staging temporaries`() throws {
        let scratch = Scratch()
        let shared = try SharedInbox.directory(in: URL(fileURLWithPath: scratch.directory("group")))
        let local = URL(fileURLWithPath: scratch.directory("local-inbox"))
        try Data("existing".utf8).write(to: local.appendingPathComponent("song.m4a"))
        try Data("incoming".utf8).write(to: shared.appendingPathComponent("song.m4a"))
        try Data("other".utf8).write(to: shared.appendingPathComponent("track2.m4a"))
        try Data("temp".utf8).write(to: shared.appendingPathComponent(".fila-provider-00000000-0000-4000-8000-000000000000"))
        let subdir = shared.appendingPathComponent("Album", isDirectory: true)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        try Data("nested".utf8).write(to: subdir.appendingPathComponent("01.m4a"))

        let moved = try SharedInbox.drain(from: shared, into: local)
        #expect(moved == 3)
        #expect(try String(contentsOf: local.appendingPathComponent("song.m4a"), encoding: .utf8) == "existing")
        #expect(try String(contentsOf: local.appendingPathComponent("song(1).m4a"), encoding: .utf8) == "incoming")
        #expect(try String(contentsOf: local.appendingPathComponent("track2.m4a"), encoding: .utf8) == "other")
        #expect(try String(contentsOf: local.appendingPathComponent("Album/01.m4a"), encoding: .utf8) == "nested")
        #expect(FileManager.default.fileExists(atPath: shared.appendingPathComponent(".fila-provider-00000000-0000-4000-8000-000000000000").path))
        #expect(!FileManager.default.fileExists(atPath: shared.appendingPathComponent("song.m4a").path))
        #expect(try SharedInbox.drain(from: local, into: local) == 0)
    }

    @Test
    func `Local inbox uses a writable Documents subfolder and refuses symlinks`() throws {
        let scratch = Scratch()
        let documents = URL(fileURLWithPath: scratch.directory("Documents"))
        let local = try SharedInbox.localDirectory(in: documents)
        #expect(local.lastPathComponent == SharedInbox.localDirectoryName)
        #expect(local.lastPathComponent != "Inbox")
        #expect(FileManager.default.fileExists(atPath: local.path))

        let shared = try SharedInbox.directory(in: URL(fileURLWithPath: scratch.directory("group")))
        try Data("hello".utf8).write(to: shared.appendingPathComponent("note.txt"))
        #expect(try SharedInbox.drain(from: shared, into: local) == 1)
        #expect(try String(contentsOf: local.appendingPathComponent("note.txt"), encoding: .utf8) == "hello")

        let tainted = URL(fileURLWithPath: scratch.directory("tainted-documents"))
        let outside = scratch.directory("outside")
        #expect(symlink(outside, tainted.appendingPathComponent(SharedInbox.localDirectoryName).path) == 0)
        #expect(throws: (any Error).self) { try SharedInbox.localDirectory(in: tainted) }
    }

    @Test
    func `Drain reports ENOENT for missing directories and EINVAL for non-directories`() throws {
        let scratch = Scratch()
        let existing = try SharedInbox.directory(in: URL(fileURLWithPath: scratch.directory("group")))
        let missing = URL(fileURLWithPath: scratch.path("does-not-exist"))
        let missingError = #expect(throws: FilaFailure.self) {
            try SharedInbox.drain(from: existing, into: missing)
        }
        #expect(missingError?.systemError == ENOENT)
        #expect(missingError?.path == missing.path)

        let regularFile = URL(fileURLWithPath: scratch.file("not-a-dir", contents: "x"))
        let nonDirError = #expect(throws: FilaFailure.self) {
            try SharedInbox.drain(from: existing, into: regularFile)
        }
        #expect(nonDirError?.systemError == EINVAL)
        #expect(nonDirError?.path == regularFile.path)
    }

    @Test
    func `Only a unique replacement group is eligible after re-signing`() {
        #expect(SharedInbox.replacementGroup(["group.alt", "group.alt"]) == "group.alt")
        #expect(SharedInbox.replacementGroup(["group.a", "group.b"]) == nil)
        #expect(SharedInbox.replacementGroup(["group.*", "$(UNRESOLVED)", "wrong"]) == nil)
    }

    @Test @MainActor
    func `A failed item does not prevent later providers from saving under unique names`() async throws {
        let scratch = Scratch()
        let inbox = try SharedInbox.directory(in: URL(fileURLWithPath: scratch.directory("group")))
        func provider(_ value: String) -> NSItemProvider {
            let provider = NSItemProvider()
            provider.suggestedName = "AC/DC.txt"
            provider.registerDataRepresentation(forTypeIdentifier: "public.plain-text", visibility: .all) { finish in
                finish(Data(value.utf8), nil)
                return nil
            }
            return provider
        }
        let items = [provider("first"), NSItemProvider(), provider("last")]
        var progress: [Int] = []
        let result = await SharedInbox.saveProviders(items, in: inbox) { progress.append($0) }
        #expect(progress == [1, 2, 3])
        #expect(result.saved == 2)
        #expect(result.firstError != nil)
        #expect(try String(contentsOf: inbox.appendingPathComponent("AC-DC.txt"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: inbox.appendingPathComponent("AC-DC(1).txt"), encoding: .utf8) == "last")
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).count == 2)
    }

    @Test
    func `File URLs accept encoded bytes and text but never a website`() {
        let url = URL(fileURLWithPath: "/tmp/A 目录/test.txt")
        #expect(SharedInbox.fileURL(from: url as NSURL) == url)
        #expect(SharedInbox.fileURL(from: url.dataRepresentation as NSData) == url)
        #expect(SharedInbox.fileURL(from: url.absoluteString as NSString) == url)
        #expect(SharedInbox.fileURL(from: url.path as NSString) == url)
        #expect(SharedInbox.fileURL(from: "https://example.com/test" as NSString) == nil)
        #expect(SharedInbox.fileURL(from: "file://untrusted/test" as NSString) == nil)
        #expect(SharedInbox.fileURL(from: "../outside" as NSString) == nil)
    }

    @Test
    func `An alias or nested destination cannot redirect a save or move`() throws {
        let scratch = Scratch()
        let inbox = URL(fileURLWithPath: scratch.directory("in"))
        let file = URL(fileURLWithPath: scratch.file("in/a.txt"))
        let link = URL(fileURLWithPath: scratch.path("in/alias"))
        #expect(symlink(file.path, link.path) == 0)
        let other = URL(fileURLWithPath: scratch.directory("out"))
        let redirect = URL(fileURLWithPath: scratch.path("redirect"))
        #expect(symlink(other.path, redirect.path) == 0)
        #expect(throws: FilaFailure.self) { try SharedInbox.save(link, suggestedName: nil, in: other) }
        #expect(throws: FilaFailure.self) { try SharedInbox.save(inbox, suggestedName: nil, in: inbox) }
        #expect(throws: FilaFailure.self) { try SharedInbox.drain(from: inbox, into: redirect) }
        #expect(try SharedInbox.drain(from: inbox, into: other) == 1)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path)
        #expect(try SharedInbox.drain(from: inbox, into: other) == 0)
    }

    @Test
    func `A blocked transfer retains its source while the rest still arrives`() throws {
        let scratch = Scratch()
        let source = URL(fileURLWithPath: scratch.directory("in"))
        let target = URL(fileURLWithPath: scratch.directory("out"))
        let locked = scratch.file("in/blocked")
        #expect(chflags(locked, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(locked, 0) }
        scratch.file("in/.keep")
        let count = try SharedInbox.drain(from: source, into: target)
        #expect(count == 1)
        #expect(access(locked, F_OK) == 0)
        #expect(access(scratch.path("out/.keep"), F_OK) == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == [".keep"])
    }

    @Test
    func `Cross-volume draining publishes the whole tree once and leaves existing content intact`() throws {
        guard let root = ProcessInfo.processInfo.environment["FILA_CROSS_VOLUME_TEST_ROOT"] else { return }
        let source = Scratch()
        let target = Scratch(parent: root)
        let shared = URL(fileURLWithPath: source.directory("shared"))
        let local = URL(fileURLWithPath: target.directory("local"))
        source.directory("shared/archive.pkg")
        source.file("shared/archive.pkg/note", contents: "new")
        source.file("shared/a.txt")
        target.file("local/a.txt", contents: "old")
        #expect(try SharedInbox.drain(from: shared, into: local) == 2)
        #expect(try SharedInbox.drain(from: shared, into: local) == 0)
        #expect(try String(contentsOfFile: target.path("local/a.txt"), encoding: .utf8) == "old")
        #expect(try String(contentsOfFile: target.path("local/a(1).txt"), encoding: .utf8) == "fila")
        #expect(try String(contentsOfFile: target.path("local/archive.pkg/note"), encoding: .utf8) == "new")
    }

    @Test @MainActor
    func `Failed representations can fall back to a local URL without saving the URL itself`() async throws {
        let scratch = Scratch()
        let inbox = try SharedInbox.directory(in: URL(fileURLWithPath: scratch.directory("group")))
        let file = URL(fileURLWithPath: scratch.file("origin.txt", contents: "selected"))
        let provider = NSItemProvider()
        provider.suggestedName = "copy"
        provider.registerFileRepresentation(forTypeIdentifier: "public.plain-text", fileOptions: [], visibility: .all) { finish in
            finish(nil, false, POSIXError(.ENOENT))
            return nil
        }
        provider.registerItem(forTypeIdentifier: "public.file-url") { completion, _, _ in
            completion?(file as NSURL, nil)
        }
        let result = await SharedInbox.saveProviders([provider], in: inbox) { _ in }
        #expect(result.saved == 1)
        #expect(result.firstError == nil)
        #expect(try String(contentsOf: inbox.appendingPathComponent("copy.txt"), encoding: .utf8) == "selected")
        #expect(try String(contentsOf: file, encoding: .utf8) == "selected")
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).count == 1)
    }

    @Test
    func `Long names and ordinary hidden files survive clashes without being mistaken for staging`() throws {
        let scratch = Scratch()
        let inbox = URL(fileURLWithPath: scratch.directory("in"))
        let local = URL(fileURLWithPath: scratch.directory("out"))
        let file = URL(fileURLWithPath: scratch.file("input.txt"))
        let name = String(repeating: "文", count: 81) + "12345678.txt"
        try SharedInbox.save(file, suggestedName: ".fila-provider-original.txt", in: inbox)
        try SharedInbox.save(file, suggestedName: name, in: inbox)
        let second = try SharedInbox.save(file, suggestedName: name, in: inbox)
        #expect(second.lastPathComponent.hasSuffix("(1).txt"))
        #expect(second.lastPathComponent.utf8.count <= Int(NAME_MAX))
        #expect(try SharedInbox.drain(from: inbox, into: local) == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path).isEmpty)
    }
}
