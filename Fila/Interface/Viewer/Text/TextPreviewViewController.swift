import FilaBackendUI
import FilaFormats
import SnapKit
import UIKit

final class TextPreviewViewController: TabContentViewController, PreviewPreparing {
    enum Source {
        case text(String)
        case file(DescriptorFile)

        func read() throws -> String {
            switch self {
            case let .text(text):
                return text
            case let .file(file):
                defer { file.close() }
                let data = try file.readAll(limit: TextPreview.maximumSourceBytes)
                return TextEncoding.decode(data, allowingTruncation: false).text
            }
        }
    }

    private let source: Source
    private let format: TextPreview
    private let preview = StaticPreviewViewController()
    var opening: PreviewOpening { preview.opening }
    private var loading: Task<Void, Never>?

    init(title: String, source: Source, format: TextPreview) {
        self.source = source
        self.format = format
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { loading?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let notice = UILabel()
        notice.text = String(localized: "Preview truncated")
        notice.textColor = .secondaryLabel
        notice.font = .preferredFont(forTextStyle: .footnote)
        notice.adjustsFontForContentSizeCategory = true
        notice.numberOfLines = 0
        notice.textAlignment = .center
        notice.isHidden = true
        addChild(preview)
        let stack = UIStackView(arrangedSubviews: [notice, preview.view])
        stack.axis = .vertical
        stack.spacing = FilaUI.Spacing.compact
        view.addSubview(stack)
        stack.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide) }
        preview.didMove(toParent: self)

        loading = Task { [weak self, source, format] in
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try format.render(source.read())
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard let self, !Task.isCancelled else { return }
                notice.isHidden = !result.truncated
                preview.show(result.html)
            } catch {
                if !Task.isCancelled { self?.preview.showFailure(error) }
            }
        }
    }
}
