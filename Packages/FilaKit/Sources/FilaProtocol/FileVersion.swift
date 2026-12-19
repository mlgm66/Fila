import Darwin
import XPC

public struct FileVersion: Equatable, Sendable {
    private let device: Int64
    private let inode: UInt64
    private let size: Int64
    private let modifiedSeconds: Int64
    private let modifiedNanoseconds: Int64
    private let changedSeconds: Int64
    private let changedNanoseconds: Int64

    public init(_ status: stat) {
        device = Int64(status.st_dev)
        inode = status.st_ino
        size = status.st_size
        modifiedSeconds = Int64(status.st_mtimespec.tv_sec)
        modifiedNanoseconds = Int64(status.st_mtimespec.tv_nsec)
        changedSeconds = Int64(status.st_ctimespec.tv_sec)
        changedNanoseconds = Int64(status.st_ctimespec.tv_nsec)
    }

    /// 交换文件名会改变 ctime，交换后检查文件身份、长度及原始修改时间。
    public func matchesAfterRename(_ status: stat, kind: FileKind = .regular) -> Bool {
        FileKind(modeBits: status.st_mode) == kind && device == Int64(status.st_dev)
            && inode == status.st_ino && size == status.st_size
            && modifiedSeconds == Int64(status.st_mtimespec.tv_sec)
            && modifiedNanoseconds == Int64(status.st_mtimespec.tv_nsec)
    }

    public func encoded() -> xpc_object_t {
        let value = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_int64(value, "dev", device)
        xpc_dictionary_set_uint64(value, "ino", inode)
        xpc_dictionary_set_int64(value, "size", size)
        xpc_dictionary_set_int64(value, "sec", modifiedSeconds)
        xpc_dictionary_set_int64(value, "nsec", modifiedNanoseconds)
        xpc_dictionary_set_int64(value, "csec", changedSeconds)
        xpc_dictionary_set_int64(value, "cnsec", changedNanoseconds)
        return value
    }

    public init?(decoding value: xpc_object_t) {
        guard xpc_get_type(value) == FilaXPC.typeDictionary,
              ["dev", "ino", "size", "sec", "nsec", "csec", "cnsec"].allSatisfy({
                  $0.withCString { xpc_dictionary_get_value(value, $0) != nil }
              }) else { return nil }
        device = xpc_dictionary_get_int64(value, "dev")
        inode = xpc_dictionary_get_uint64(value, "ino")
        size = xpc_dictionary_get_int64(value, "size")
        modifiedSeconds = xpc_dictionary_get_int64(value, "sec")
        modifiedNanoseconds = xpc_dictionary_get_int64(value, "nsec")
        changedSeconds = xpc_dictionary_get_int64(value, "csec")
        changedNanoseconds = xpc_dictionary_get_int64(value, "cnsec")
    }
}

public struct FileReplacement: Sendable {
    public let preservedPath: String
    public let systemError: Int32

    public init(preservedPath: String, systemError: Int32) {
        self.preservedPath = preservedPath
        self.systemError = systemError
    }
}
