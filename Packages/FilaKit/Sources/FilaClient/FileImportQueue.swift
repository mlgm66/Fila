import Foundation

@MainActor
public final class FileImportQueue {
    public final class Source {
        public let url: URL
        private let scoped: Bool

        public init(_ url: URL) {
            self.url = url
            scoped = url.startAccessingSecurityScopedResource()
        }

        deinit {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
    }

    private var pending: [Source] = []
    private var paths = Set<String>()
    private var receiver: (@MainActor ([Source]) async -> Void)?
    public var isActive = false {
        didSet { if isActive { schedule() } }
    }
    private(set) var task: Task<Void, Never>?

    public init() {}

    /// 同一窗口分批收到的地址串行处理，等待期间保持文件访问权。
    public func enqueue(_ urls: [URL], receive: @escaping @MainActor ([Source]) async -> Void) {
        for url in urls where url.isFileURL && paths.insert(url.standardizedFileURL.path).inserted {
            pending.append(Source(url))
        }
        guard !pending.isEmpty else { return }
        receiver = receive
        schedule()
    }

    private func schedule() {
        guard isActive, task == nil, !pending.isEmpty else { return }
        task = Task {
            while isActive, !pending.isEmpty {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard isActive, let receive = receiver else { break }
                receiver = nil
                let batch = pending
                pending.removeAll()
                await receive(batch)
                for source in batch { paths.remove(source.url.standardizedFileURL.path) }
            }
            task = nil
        }
    }
}
