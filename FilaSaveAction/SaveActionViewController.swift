import FilaFileOps
import SnapKit
import Then
import UIKit

private enum SaveActionError: LocalizedError {
    case missingAppGroup
    case noItems
    case tooManyItems(Int)
    case unsupportedItem

    var errorDescription: String? {
        switch self {
        case .missingAppGroup:
            String(localized: "Fila’s shared Inbox is unavailable. Make sure Fila and Save to Fila are signed with the same App Group.")
        case .noItems:
            String(localized: "No files were provided to save.")
        case let .tooManyItems(limit):
            String(localized: "Unable to save more than \(limit) files at once.")
        case .unsupportedItem:
            String(localized: "This item cannot be saved to Fila.")
        }
    }
}

final class SaveActionViewController: UIViewController {
    private static let maximumItems = 100

    private var started = false
    private let status = UILabel()
    private let done = UIButton(type: .system)
    private let activity = UIActivityIndicatorView(style: .medium)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.do {
            $0.text = String(localized: "Saving to Fila…")
            $0.font = .preferredFont(forTextStyle: .body)
            $0.adjustsFontForContentSizeCategory = true
            $0.numberOfLines = 0
            $0.textAlignment = .center
        }
        done.do {
            $0.setTitle(String(localized: "Done"), for: .normal)
            $0.addTarget(self, action: #selector(finish), for: .touchUpInside)
            $0.isHidden = true
        }
        let title = UILabel().then {
            $0.text = String(localized: "Save to Fila")
            $0.font = .preferredFont(forTextStyle: .title2)
            $0.adjustsFontForContentSizeCategory = true
            $0.textAlignment = .center
        }
        // The status line below it already says the work is running.
        activity.isAccessibilityElement = false
        activity.startAnimating()
        let stack = UIStackView(arrangedSubviews: [title, activity, status, done]).then {
            $0.axis = .vertical
            $0.spacing = 20
        }
        view.addSubview(stack)
        stack.snp.makeConstraints {
            $0.leading.trailing.equalTo(view.layoutMarginsGuide)
            $0.centerY.equalToSuperview()
        }
        done.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        Task { [weak self] in
            var saved = 0
            do {
                guard !providers.isEmpty else { throw SaveActionError.noItems }
                guard providers.count <= Self.maximumItems else { throw SaveActionError.tooManyItems(Self.maximumItems) }
                guard let group = SharedInbox.containerURL() else { throw SaveActionError.missingAppGroup }
                let inbox = try SharedInbox.directory(in: group)
                let result = await SharedInbox.saveProviders(providers, in: inbox) { index in
                    if providers.count > 1 {
                        self?.status.text = String(localized: "Saving \(index) of \(providers.count) files to Fila…")
                    }
                }
                saved = result.saved
                if let error = result.firstError {
                    if (error as? POSIXError)?.code == .ENOTSUP { throw SaveActionError.unsupportedItem }
                    throw error
                }
                self?.status.text = String(localized: "Saved to Fila’s Inbox. Open Fila to view or move the files.")
            } catch {
                if saved == 0 {
                    self?.status.text = error.localizedDescription
                } else {
                    self?.status.text = String(localized: "Unable to save all files. Open Fila to view any that were saved.") + "\n"
                        + String(localized: "Saved \(saved) of \(providers.count) files to Fila’s Inbox.")
                        + "\n\n" + error.localizedDescription
                }
            }
            self?.activity.stopAnimating()
            self?.done.isHidden = false
        }
    }

    @objc private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}
