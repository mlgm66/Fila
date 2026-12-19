import FilaBackendUI
import Then
import UIKit

extension UIViewController {
    func presentAsSheet(_ viewController: UIViewController, detents: [UISheetPresentationController.Detent] = [.large()]) {
        viewController.modalPresentationStyle = .formSheet
        let window = viewIfLoaded?.window?.traitCollection ?? traitCollection
        if window.horizontalSizeClass == .compact {
            // No content size here: a phone's sheet is the full width in
            // both orientations, and an edge-attached sheet would follow one.
            viewController.sheetPresentationController?.do {
                $0.detents = detents
                $0.prefersGrabberVisible = true
                $0.prefersScrollingExpandsWhenScrolledToEdge = true
                $0.prefersEdgeAttachedInCompactHeight = true
                $0.widthFollowsPreferredContentSizeWhenEdgeAttached = true
            }
        } else {
            viewController.preferredContentSize = FilaUI.formSheetSize
        }
        present(viewController, animated: true)
    }

    /// Only a presented root needs Close. Pushed screens keep the native Back.
    func installModalDoneButton() {
        navigationItem.backButtonDisplayMode = .minimal
        guard presentingViewController != nil else { return }
        guard navigationController == nil || navigationController?.viewControllers.first === self else { return }
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark"),
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) },
        )
        navigationItem.leftBarButtonItem?.accessibilityLabel = String(localized: "Close")
    }
}
