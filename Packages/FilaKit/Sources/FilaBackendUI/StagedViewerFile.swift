import Foundation

/// 最后一个读取者释放后，删除预览文件的独立临时目录。
public final class StagedViewerFile: Sendable {
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    deinit {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }
}
