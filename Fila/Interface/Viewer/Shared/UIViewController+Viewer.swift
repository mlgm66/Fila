import SnapKit
import Then
import UIKit

extension UIViewController {
    func embedViewerChild(_ controller: UIViewController, in host: UIView) {
        addChild(controller)
        host.addSubview(controller.view)
        controller.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        controller.didMove(toParent: self)
    }

    func showCenteredFailure(_ error: Error) {
        let label = UILabel().then {
            $0.text = FailureMessage.text(for: error)
            $0.numberOfLines = 0
            $0.textAlignment = .center
            $0.textColor = .secondaryLabel
        }
        view.addSubview(label)
        label.snp.makeConstraints { make in
            make.centerY.equalToSuperview()
            make.leading.trailing.equalTo(view.readableContentGuide)
        }
    }

    func copyContextMenu(_ value: String) -> UIContextMenuConfiguration {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = value
                },
            ])
        }
    }
}
