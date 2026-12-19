import FilaBackendUI
import QuickLook
import UIKit

final class SystemFilePreview: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    private let snapshot: StagedViewerFile
    private let opensLinks: Bool
    private let controller = QLPreviewController()

    init?(snapshot: StagedViewerFile, opensLinks: Bool) {
        guard QLPreviewController.canPreview(snapshot.file as NSURL) else { return nil }
        self.snapshot = snapshot
        self.opensLinks = opensLinks
        super.init()
        controller.dataSource = self
        controller.delegate = self
    }

    func attach(to parent: UIViewController, in host: UIView) {
        parent.embedViewerChild(controller, in: host)
    }

    func detach() {
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
    }

    func numberOfPreviewItems(in _: QLPreviewController) -> Int { 1 }

    func previewController(_: QLPreviewController, previewItemAt _: Int) -> any QLPreviewItem {
        snapshot.file as NSURL
    }

    func previewController(_: QLPreviewController, shouldOpen url: URL, for _: any QLPreviewItem) -> Bool {
        if opensLinks, let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
            UIApplication.shared.open(url)
        }
        return false
    }
}
