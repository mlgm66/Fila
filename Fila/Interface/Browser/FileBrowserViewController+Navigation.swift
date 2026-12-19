import FilaProtocol
import UIKit

// MARK: - Navigation

extension FileBrowserViewController {
    func path(of node: FileNode) -> String {
        path(ofName: node.name)
    }

    /// How this browser names a child of the folder it is showing.
    func path(ofName name: String) -> String {
        directory == "/" ? "/" + name : directory + "/" + name
    }

    /// 已打开的祖先目录直接返回。进入子目录向前推入，跳到其他目录时重置标签页的根。
    func open(directory path: String) {
        guard let navigation = navigationController else { return }
        if let existing = navigation.viewControllers
            .last(where: { ($0 as? FileBrowserViewController)?.directory == path })
        {
            navigation.popToViewController(existing, animated: true)
            return
        }
        // A second tap inside the moment a push waits for its rows must not
        // push the folder twice.
        if let tabs = navigation as? TabNavigationController,
           tabs.pendingPushes.contains(where: { ($0 as? FileBrowserViewController)?.directory == path })
        {
            return
        }
        // A child of this folder is a descent. Anything else is a jump — and
        // the shell owns those, because re-rooting is a tab-wide operation.
        // Without a shell to ask (a browser outside the window), a push is
        // still better than going nowhere.
        if (path as NSString).deletingLastPathComponent != directory, let shell {
            shell.open(path)
            return
        }
        navigation.pushViewController(FileBrowserViewController(directory: path), animated: true)
    }

    func open(_ node: FileNode) {
        preview(node, allowsArchiveExtraction: true)
    }

    func preview(_ node: FileNode, allowsArchiveExtraction: Bool = false) {
        // A trashed item is not somewhere to go or something to read: it is
        // put back, or it is gone. Both are in its menu.
        guard !isTrash else { return }
        if node.isNavigable {
            open(directory: path(of: node))
            return
        }
        recordDirectoryUse()
        // The rows as shown, so a swipe in the image viewer follows the sort.
        let rows = visible
        let directory = directory
        Task {
            let gallery = await ImageGallery.collect(rows, in: directory, around: node.name)
            await openFile(
                at: path(of: node), session: session, gallery: gallery,
                allowsArchiveExtraction: allowsArchiveExtraction,
            )
        }
    }
}
