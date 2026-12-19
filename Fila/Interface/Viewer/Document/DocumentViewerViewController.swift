import FilaBackendUI
import FilaClient
import FilaFormats
import FilaProtocol
import SnapKit
import UIKit

final class DocumentViewerViewController: TabContentViewController, PreviewPreparing {
    let opening = PreviewOpening()
    private let file: DescriptorFile
    private let name: String
    private let host = UIView()
    private var preview: SystemFilePreview?
    private var loading: Task<Void, Never>?

    init(details: FileDetails, file: DescriptorFile) {
        name = (details.path as NSString).lastPathComponent
        self.file = file
        super.init(nibName: nil, bundle: nil)
        title = name
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { loading?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.addSubview(host)
        view.addSubview(opening.indicator)
        host.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide) }
        opening.indicator.snp.makeConstraints { $0.center.equalTo(view.safeAreaLayoutGuide) }
        loading = Task { [weak self, file, name] in
            defer { file.close() }
            do {
                let directory = try await FileSession.shared.makeTemporaryDirectory()
                let snapshot = StagedViewerFile(file: directory.appendingPathComponent(name))
                let descriptor = try file.duplicate()
                try await DescriptorIO.blocking { isCancelled in
                    try DescriptorIO.copyAndClose(
                        descriptor, to: snapshot.file, limit: PreviewLimits.fileByteCount, isCancelled: isCancelled,
                    )
                }
                guard let self, !Task.isCancelled else { return }
                guard let preview = SystemFilePreview(snapshot: snapshot, opensLinks: true) else {
                    showFailure(String(localized: "iOS could not display this document. Choose another format from the More menu to see its contents."))
                    return
                }
                self.preview = preview
                preview.attach(to: self, in: host)
                opening.finish()
            } catch {
                guard let self, !Task.isCancelled else { return }
                showFailure(FailureMessage.text(for: error))
            }
        }
    }

    private func showFailure(_ message: String) {
        let status = StatusView(content: .message(
            symbol: "exclamationmark.triangle",
            title: String(localized: "Unable to Display This Document"),
            detail: message,
        ))
        view.addSubview(status)
        status.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide) }
        opening.finish()
    }
}
