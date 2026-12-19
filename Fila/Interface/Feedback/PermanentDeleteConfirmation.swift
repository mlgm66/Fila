import AlertController
import UIKit

@MainActor
enum PermanentDeleteConfirmation {
    static func present(
        from presenter: UIViewController,
        title: String,
        message: String,
        confirmTitle: String = String(localized: "Delete Permanently"),
        confirm: @escaping () -> Void,
    ) {
        let alert = FilaAlertViewController(title: .init(title), message: .init(message)) { context in
            context.allowSimpleDispose()
            context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { context.dispose() }
            context.addAction(title: .init(confirmTitle), role: .destructive) {
                context.dispose { confirm() }
            }
        }
        presenter.present(alert, animated: true)
    }
}
