import AlertController
import FilaClient
import FilaFileOps
import FilaProtocol
import UIKit

extension RootSplitViewController {
    func openFilesInPlace(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let sources = urls.map(FileImportQueue.Source.init)
        Task {
            let session = FileSession.shared
            await session.ready()
            content.showInstalledTab()
            for source in sources {
                await openFile(at: source.url.path, session: session, externalSource: source)
            }
        }
    }

    func importFiles(_ urls: [URL]) {
        fileImports.enqueue(urls) { [weak self] sources in
            guard let self else { return }
            let session = FileSession.shared
            await session.ready()
            await saveIncoming(sources, to: AppPreferences.shared.customImportDirectory ?? session.local.documentsPath)
        }
    }

    private func saveIncoming(_ sources: [FileImportQueue.Source], to preferred: String) async {
        let session = FileSession.shared
        var choice = (path: preferred, updateDefault: false)
        var index = 0
        var failures: [String] = []
        defer {
            if !failures.isEmpty {
                let message = failures.joined(separator: "\n\n")
                TopPresenter.whenReady(from: self) { $0.presentMessage(String(localized: "Import Failed"), message: message) }
            }
        }
        while index < sources.count {
            let destination: String
            do {
                destination = try await session.importDirectory(choice.path)
            } catch {
                guard let next = await recoverImport(failedDirectory: choice.path, error: error) else { return }
                choice = next
                continue
            }
            if choice.updateDefault { AppPreferences.shared.customImportDirectory = choice.path }

            var lastName: String?
            while index < sources.count {
                let source = sources[index].url
                do {
                    lastName = FilaPath.name(of: try await saveIncomingFile(source, to: destination, session: session))
                } catch let failure as FilaFailure where Self.isImportDestinationFailure(failure, directory: destination) {
                    guard let next = await recoverImport(failedDirectory: choice.path, error: failure) else { return }
                    choice = next
                    break
                } catch {
                    if error is CancellationError || (error as? FilaFailure)?.code == .cancelled { return }
                    failures.append(source.lastPathComponent + "\n" + FailureMessage.text(for: error, whileWriting: true))
                }
                index += 1
            }
            if index == sources.count, lastName != nil {
                open(destination, select: sources.count == 1 ? lastName : nil)
            }
        }
    }

    private func saveIncomingFile(_ source: URL, to directory: String, session: FileSession) async throws -> String {
        let path = try FilaPath.canonical(source.path)
        let parent = FilaPath.directory(of: path)
        if parent == directory {
            _ = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: path) }
            return path
        }
        let inboxes = [NSHomeDirectory() + "/Documents/Inbox", session.local.environment.inboxDirectory].compactMap { $0 }
        if inboxes.contains(where: { (try? FilaPath.canonical($0)) == parent }) {
            return try await FileDelivery.receive(path, into: directory, mode: .move, from: self)
        }

        let folder = try await session.makeTemporaryDirectory()
        let workspace = try DropWorkspace { folder }
        defer { workspace.discard() }
        let staged = try await FileImport.document(source, into: workspace)
        return try await FileDelivery.receive(staged.path, into: directory, mode: .move, from: self)
    }

    private static func isImportDestinationFailure(_ failure: FilaFailure, directory: String) -> Bool {
        guard let path = failure.path, path == directory || FilaPath.directory(of: path) == directory else { return false }
        return [EACCES, EPERM, ENOENT, ENOTDIR, EROFS].contains(failure.systemError)
    }

    private enum Recovery { case documents, change, cancel }

    private func recoverImport(failedDirectory: String, error: Error) async -> (path: String, updateDefault: Bool)? {
        let session = FileSession.shared
        let documents = session.local.documentsPath
        let message = failedDirectory + "\n\n" + FailureMessage.text(for: error, whileWriting: true)
        let presenter = await withCheckedContinuation { continuation in
            TopPresenter.whenReady(from: self) { continuation.resume(returning: $0) }
        }
        let choice = await CardQuestion.ask(whenGone: Recovery.cancel, from: presenter) { reply in
            FilaAlertViewController(title: String.LocalizationValue("Import Location Unavailable"), message: .init(message)) { context in
                if failedDirectory != documents {
                    context.addAction(title: String.LocalizationValue("Use Documents"), role: .normal) { reply(context, .documents) }
                }
                context.addAction(title: String.LocalizationValue("Change Location…"), role: .normal) { reply(context, .change) }
                context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { reply(context, .cancel) }
            }
        }
        switch choice {
        case .cancel: return nil
        case .documents: return (documents, false)
        case .change:
            let folder: URL? = await withCheckedContinuation { continuation in
                let answer = CardQuestion.Answer(continuation, whenGone: nil)
                let picker = SaveDestinationViewController(
                    directory: URL(fileURLWithPath: documents, isDirectory: true),
                    choosesFolder: true,
                    link: session.link,
                ) { folder in answer.resume(folder) }
                presenter.presentAsSheet(UINavigationController(rootViewController: picker))
            }
            return folder.map { ($0.path, true) }
        }
    }
}
