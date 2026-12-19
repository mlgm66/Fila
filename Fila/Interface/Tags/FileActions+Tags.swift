import FilaProtocol
import UIKit

extension FileActions {
    func tagsAction(_ paths: [String], confirm: @escaping (@escaping () -> Void) -> Void = { $0() }) -> UIAction {
        UIAction(title: String(localized: "File Tags"), image: UIImage(systemName: "tag")) { [self] _ in
            confirm { self.showTags(paths) }
        }
    }

    func selectionMenuElements(paths: [String], folders: Set<String>, canShare: Bool, canTag: Bool) -> [UIMenuElement] {
        guard let path = paths.first else { return [] }
        var elements: [UIMenuElement] = []
        if paths.count == 1 {
            elements = [
                Self.copyTextAction((path as NSString).lastPathComponent, title: String(localized: "Copy File Name"), symbol: "textformat"),
                Self.copyTextAction(path, title: String(localized: "Copy Path"), symbol: "text.quote"),
            ]
        }
        if canTag { elements.append(tagsAction(paths)) }
        elements.append(compressAction(paths: { paths }))
        elements.append(shareAction(openWith: folders.isEmpty, isEnabled: canShare) { self.share(paths, folders: folders) })
        return elements
    }

    private func showTags(_ paths: [String]) {
        guard let presenter, presenter.presentedViewController == nil else { return }
        Task { [weak presenter] in
            let store = FileTagStore.shared
            store.activate()
            do {
                var items: [IndexedTagItem] = []
                for path in paths { items.append(try await store.inspect(path)) }
                guard let presenter, presenter.viewIfLoaded?.window != nil,
                      presenter.presentedViewController == nil else { return }
                let picker = TagPickerViewController(items: items)
                presenter.present(UINavigationController(rootViewController: picker), animated: true)
            } catch {
                presenter?.presentMessage(String(localized: "Couldn’t Read File Tags"), message: FailureMessage.text(for: error))
            }
        }
    }
}
