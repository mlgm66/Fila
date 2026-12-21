import Darwin
@testable import FilaFileOps
@testable import FilaProtocol
import Foundation
import Testing

@Suite("Atomic replace")
struct AtomicReplaceTests {
    let scratch = Scratch()
    let operations = FileOperations(bootstrapRoot: "")

    @Test
    func sandboxCreationAndBackup() throws {
        let defaults = AttributeChange.newItemDefaults
        #expect(defaults.mode == 0o777)
        if geteuid() == 0 {
            #expect(defaults.ownerID == 501 && defaults.groupID == 501)
        } else {
            #expect(defaults.ownerID == nil && defaults.groupID == nil)
        }

        let folder = scratch.path("new")
        try operations.create(.directory, at: folder)
        let target = scratch.path("new/note.txt")
        try operations.create(.emptyFile, at: target)
        let link = scratch.path("new/link")
        try operations.create(.symbolicLink(target: "note.txt"), at: link)
        let original = try #require(metadata(of: target))
        let temporary = scratch.file("new/staged", contents: "saved")
        let replaced = try #require(try operations.replaceItem(
            at: target, withTemporary: temporary, keepingBackupOf: FileVersion(original),
        ))
        #expect(replaced.systemError == 0)
        #expect(metadata(of: replaced.preservedPath)?.st_ino == original.st_ino)
        #expect(try String(contentsOfFile: link, encoding: .utf8) == "saved")
        #expect(metadata(of: target)?.st_uid == original.st_uid)
        #expect(metadata(of: target)?.st_gid == original.st_gid)
        #expect(metadata(of: target)?.st_mode == original.st_mode)
    }

    @Test
    func sandboxSaveRefusesSharedTemporary() throws {
        let original = scratch.file("old", contents: "original", mode: 0o640)
        let other = scratch.file("other", contents: "keep", mode: 0o600)
        let temporary = scratch.path(".staged")
        try #require(link(other, temporary) == 0)
        #expect(throws: FilaFailure.self) {
            try operations.replaceItem(at: original, withTemporary: temporary)
        }
        #expect(permissions(of: other) == 0o600)
        #expect(try String(contentsOfFile: original, encoding: .utf8) == "original")
        #expect(exists(temporary))
    }

    @Test
    func `A checked replacement keeps the exact displaced file and preserves earlier backups`() throws {
        let target = scratch.file("file.bin", contents: "original", mode: 0o640)
        let alreadyBackedUp = scratch.file("file.bin.bak", contents: "earlier")
        let temporary = scratch.file(".fila-tmp-save", contents: "edited")
        let original = try #require(metadata(of: target))
        let version = FileVersion(original)
        #expect(FileVersion(decoding: version.encoded()) == version)
        let saved = try #require(try operations.replaceItem(
            at: target, withTemporary: temporary, keepingBackupOf: version,
        ))
        #expect(saved.systemError == 0)
        #expect((saved.preservedPath as NSString).lastPathComponent == "file.bin.2.bak")
        let backupStatus = try #require(metadata(of: saved.preservedPath))
        #expect(backupStatus.st_ino == original.st_ino)
        #expect(try String(contentsOfFile: saved.preservedPath, encoding: .utf8) == "original")
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "edited")
        #expect(permissions(of: target) == 0o640)
        #expect(try String(contentsOfFile: alreadyBackedUp, encoding: .utf8) == "earlier")
        #expect(!exists(temporary))
    }

    @Test
    func `A checked replacement refuses a newer version written in place`() throws {
        let target = scratch.file("file.bin", contents: "old")
        let version = FileVersion(try #require(metadata(of: target)))
        try Data("new".utf8).write(to: URL(fileURLWithPath: target))
        let temporary = scratch.file(".fila-tmp-save", contents: "edited")
        let failure = #expect(throws: FilaFailure.self) {
            try operations.replaceItem(at: target, withTemporary: temporary, keepingBackupOf: version)
        }
        #expect(failure?.systemError == ESTALE)
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "new")
        #expect(try String(contentsOfFile: temporary, encoding: .utf8) == "edited")
        #expect(!exists(scratch.path("file.bin.bak")))
    }

    @Test
    func `The original's metadata survives the swap`() throws {
        let target = scratch.file("config.plist", contents: "old", mode: 0o640)
        setExtendedAttribute("wiki.qaq.fila.test", to: "kept", at: target)
        var times = [timeval(tv_sec: 1_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000, tv_usec: 0)]
        #expect(lutimes(target, &times) == 0)
        #expect(lchflags(target, UInt32(UF_HIDDEN)) == 0)
        let original = try #require(metadata(of: target))

        let temporary = scratch.file("config.plist.new", contents: "new bytes", mode: 0o600)
        try operations.replaceItem(at: target, withTemporary: temporary)

        let replaced = try #require(metadata(of: target))
        #expect(replaced.st_mode & 0o7777 == 0o640)
        #expect(replaced.st_uid == original.st_uid)
        #expect(replaced.st_gid == original.st_gid)
        #expect(replaced.st_flags & UInt32(UF_HIDDEN) != 0)
        #expect(extendedAttribute("wiki.qaq.fila.test", at: target) == "kept")
        #expect(replaced.st_size == 9)
        #expect(!exists(temporary))
    }

    @Test
    func `A save is modified when it was written and created when the original was`() throws {
        let target = scratch.file("notes.txt", contents: "old")
        var old = [timeval(tv_sec: 1_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000, tv_usec: 0)]
        #expect(lutimes(target, &old) == 0)
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var created = timespec(tv_sec: 500_000, tv_nsec: 0)
        #expect(setattrlist(target, &request, &created, MemoryLayout<timespec>.size, 0) == 0)

        let temporary = scratch.file("notes.txt.new", contents: "new bytes")
        let staged = try #require(metadata(of: temporary))
        try operations.replaceItem(at: target, withTemporary: temporary)

        let replaced = try #require(metadata(of: target))
        #expect(replaced.st_mtimespec.tv_sec == staged.st_mtimespec.tv_sec)
        #expect(replaced.st_mtimespec.tv_sec > 1_000_000)
        #expect(replaced.st_birthtimespec.tv_sec == 500_000)
    }

    @Test
    func `A temporary in another directory is refused, not copied`() {
        let target = scratch.file("config.plist", contents: "old")
        scratch.directory("elsewhere")
        let temporary = scratch.file("elsewhere/config.plist.new", contents: "new")

        let failure = #expect(throws: FilaFailure.self) {
            try operations.replaceItem(at: target, withTemporary: temporary)
        }
        #expect(failure?.code == .invalidRequest)
        #expect(exists(temporary))
        #expect(metadata(of: target)?.st_size == 3)
    }

    @Test
    func `Saving a new file applies defaults before publishing it`() throws {
        let temporary = scratch.file("brand-new.txt.tmp", contents: "hello")
        try operations.replaceItem(at: scratch.path("brand-new.txt"), withTemporary: temporary)
        #expect(metadata(of: scratch.path("brand-new.txt"))?.st_size == 5)
        #expect(metadata(of: scratch.path("brand-new.txt")).map { $0.st_mode & 0o7777 } == 0o777)
        #expect(metadata(of: scratch.path("brand-new.txt"))?.st_uid == (geteuid() == 0 ? 501 : getuid()))
        #expect(!exists(temporary))
    }

    @Test
    func `Saving preserves the original access control list`() throws {
        let target = scratch.file("restricted.txt", contents: "old")
        var acl = acl_init(1)
        defer {
            if let acl {
                acl_free(UnsafeMutableRawPointer(acl))
            }
        }
        var entry: acl_entry_t?
        try #require(acl_create_entry(&acl, &entry) == 0)
        let access = try #require(entry)
        var identity = try #require(UUID(uuidString: "FFFFEEEE-DDDD-CCCC-BBBB-AAAA00000000")?.uuid)
        try #require(acl_set_tag_type(access, ACL_EXTENDED_ALLOW) == 0)
        try #require(acl_set_qualifier(access, &identity) == 0)
        try #require(acl_set_permset_mask_np(access, UInt64(ACL_READ_DATA.rawValue)) == 0)
        try #require(acl_set_file(target, ACL_TYPE_EXTENDED, acl) == 0)
        let original = try aclText(at: target)

        let temporary = scratch.file("restricted.txt.tmp", contents: "new")
        try operations.replaceItem(at: target, withTemporary: temporary)

        #expect(try aclText(at: target) == original)
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "new")
    }

    @Test
    func `Archive replacement applies its mode while retaining destination metadata`() throws {
        let target = scratch.file("script", contents: "old", mode: 0o600)
        setExtendedAttribute("wiki.qaq.fila.test", to: "kept", at: target)
        let temporary = scratch.file("script.tmp", contents: "new", mode: 0o600)
        try operations.replaceItem(at: target, withTemporary: temporary, permissions: 0o755)
        #expect((metadata(of: target)?.st_mode ?? 0) & 0o777 == 0o755)
        #expect(extendedAttribute("wiki.qaq.fila.test", at: target) == "kept")
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "new")
    }

    @Test
    func `A save refuses a non-regular staging node and preserves the destination`() throws {
        let target = scratch.file("config", contents: "original")
        let temporary = scratch.path("config.tmp")
        try #require(mkfifo(temporary, 0o600) == 0)
        #expect(throws: FilaFailure.self) { try operations.replaceItem(at: target, withTemporary: temporary) }
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "original")
        #expect((metadata(of: temporary)?.st_mode ?? 0) & S_IFMT == S_IFIFO)
    }

    @Test
    func `A directory at the name is refused as EISDIR, and keeps its entries and the temporary`() throws {
        let target = scratch.directory("config")
        let inside = scratch.file("config/kept", contents: "entry")
        let temporary = scratch.file("config.tmp", contents: "new bytes")

        // EISDIR is what the rename would have reported, and what the client
        // turns into `notEmpty`. Reaching `copyfile(3)` instead reports EINVAL.
        #expect(throws: FilaFailure(errno: EISDIR, path: target)) {
            try operations.replaceItem(at: target, withTemporary: temporary)
        }
        #expect((metadata(of: target)?.st_mode ?? 0) & S_IFMT == S_IFDIR)
        #expect(try String(contentsOfFile: inside, encoding: .utf8) == "entry")
        #expect(try String(contentsOfFile: temporary, encoding: .utf8) == "new bytes")
    }

    private func aclText(at path: String) throws -> String {
        let acl = try #require(acl_get_file(path, ACL_TYPE_EXTENDED))
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        let text = try #require(acl_to_text(acl, nil))
        defer { acl_free(text) }
        return String(cString: text)
    }
}
