import AlertController
import FilaFileOps
import FilaProtocol
import UIKit

extension RootSplitViewController {
    func openFilesInPlace(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let sources = urls.map(FileImport.Source.init)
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
        guard !urls.isEmpty else { return }
        let sources = urls.map(FileImport.Source.init)
        Task {
            let session = FileSession.shared
            await session.ready()
            await saveIncoming(sources[...], to: AppPreferences.shared.customImportDirectory ?? session.local.documentsPath)
        }
    }

    private func saveIncoming(_ sources: ArraySlice<FileImport.Source>, to preferred: String, updateDefault: Bool = false) async {
        let session = FileSession.shared
        let destination: String
        do {
            destination = try await session.importDirectory(preferred)
        } catch {
            recoverImport(sources, failedDirectory: preferred, error: error)
            return
        }
        if updateDefault {
            AppPreferences.shared.customImportDirectory = preferred
        }

        var lastName: String?
        for index in sources.indices {
            let source = sources[index].url
            do {
                lastName = FilaPath.name(of: try await saveIncomingFile(source, to: destination, session: session))
            } catch let failure as FilaFailure where Self.isImportDestinationFailure(failure, directory: destination) {
                recoverImport(sources[index...], failedDirectory: preferred, error: failure)
                return
            } catch let failure as FilaFailure where failure.code == .cancelled {
                return
            } catch {
                let message = source.lastPathComponent + "\n\n" + FailureMessage.text(for: error, whileWriting: true)
                TopPresenter.whenReady(from: self) { $0.presentMessage(String(localized: "Import Failed"), message: message) }
                return
            }
        }
        open(destination, select: sources.count == 1 ? lastName : nil)
    }

    private func saveIncomingFile(_ source: URL, to directory: String, session: FileSession) async throws -> String {
        if let path = try? FilaPath.canonical(source.path) {
            let parent = FilaPath.directory(of: path)
            if parent == directory {
                _ = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: path) }
                return path
            }
            let inboxes = [NSHomeDirectory() + "/Documents/Inbox", session.local.environment.inboxDirectory].compactMap { $0 }
            if inboxes.contains(where: { (try? FilaPath.resolve($0)) == parent }) {
                return try await FileDelivery.receive(path, into: directory, mode: .move, from: self)
            }
        }

        if (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return try await FileDelivery.receive(source.path, into: directory, mode: .copy, from: self)
        }
        let workspace = try await session.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let staged = try await FileImport.document(source, into: workspace)
        return try await FileDelivery.receive(staged.path, into: directory, mode: .move, from: self)
    }

    private static func isImportDestinationFailure(_ failure: FilaFailure, directory: String) -> Bool {
        guard let path = failure.path, path == directory || FilaPath.directory(of: path) == directory else { return false }
        return [EACCES, EPERM, ENOENT, ENOTDIR, EROFS].contains(failure.systemError)
    }

    private func recoverImport(_ sources: ArraySlice<FileImport.Source>, failedDirectory: String, error: Error) {
        let session = FileSession.shared
        let documents = session.local.documentsPath
        let message = failedDirectory + "\n\n" + FailureMessage.text(for: error, whileWriting: true)
        TopPresenter.whenReady(from: self) { [weak self] presenter in
            let alert = FilaAlertViewController(title: String.LocalizationValue("Import Location Unavailable"), message: .init(message)) { context in
                if failedDirectory != documents {
                    context.addAction(title: String.LocalizationValue("Use Documents"), role: .normal) {
                        context.dispose { Task { await self?.saveIncoming(sources, to: documents) } }
                    }
                }
                context.addAction(title: String.LocalizationValue("Change Location…"), role: .normal) {
                    context.dispose { [weak self] in
                        guard let self else { return }
                        TopPresenter.whenReady(from: self) { top in
                            let picker = SaveDestinationViewController(
                                directory: URL(fileURLWithPath: documents, isDirectory: true),
                                choosesFolder: true,
                                link: session.link,
                            ) { [weak self] folder in
                                Task { await self?.saveIncoming(sources, to: folder.path, updateDefault: true) }
                            }
                            top.presentAsSheet(UINavigationController(rootViewController: picker))
                        }
                    }
                }
                context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { context.dispose() }
            }
            presenter.present(alert, animated: true)
        }
    }
}
