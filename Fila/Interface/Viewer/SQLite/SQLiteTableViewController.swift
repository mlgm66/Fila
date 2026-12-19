import FilaBackendUI
import FilaFormats
import SnapKit
import UIKit

final class SQLiteTableViewController: TabContentViewController, PreviewPreparing {
    private let name: String
    private let snapshot: SQLiteSnapshot
    private let preview = StaticPreviewViewController()
    var opening: PreviewOpening { preview.opening }
    private var columns: [SQLiteDatabase.Column] = []
    private var currentPage = 0
    private var hasNext = false
    private var loading: Task<Void, Never>?

    private lazy var menuItem = Self.actionsItem(menu: UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] done in done(self?.menuElements() ?? []) },
    ]))

    init(table: String, snapshot: SQLiteSnapshot) {
        name = table
        self.snapshot = snapshot
        super.init(nibName: nil, bundle: nil)
        title = table
        trailingNavigationItems = [menuItem]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { loading?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        addChild(preview)
        view.addSubview(preview.view)
        preview.view.snp.makeConstraints { $0.edges.equalTo(view.safeAreaLayoutGuide) }
        preview.didMove(toParent: self)
        load(page: 0)
    }

    private func menuElements() -> [UIMenuElement] {
        let columnInfo = UIAction(
            title: String(localized: "Columns"),
            image: UIImage(systemName: "list.bullet"),
            attributes: columns.isEmpty ? .disabled : [],
        ) { [weak self] _ in self?.showColumns() }
        return FilaMenu.groups([columnInfo], [
            pageAction(String(localized: "Previous Page"), symbol: "chevron.left", advance: -1, available: currentPage > 0),
            pageAction(String(localized: "Next Page"), symbol: "chevron.right", advance: 1, available: hasNext),
        ])
    }

    private func pageAction(_ title: String, symbol: String, advance: Int, available: Bool) -> UIAction {
        UIAction(
            title: title,
            image: UIImage(systemName: symbol),
            attributes: loading == nil && available ? [] : .disabled,
        ) { [weak self] _ in
            guard let self else { return }
            load(page: currentPage + advance)
        }
    }

    private func load(page: Int) {
        guard loading == nil, page >= 0 else { return }
        let knownColumns = columns
        loading = Task { [weak self, snapshot, name] in
            defer { self?.loading = nil }
            do {
                let columns = knownColumns.isEmpty ? try await snapshot.database.columns(in: name) : knownColumns
                guard !columns.isEmpty else { throw FormatFailure.notRecognised }
                let pageSize = max(1, min(50, 2000 / columns.count))
                let offset = page.multipliedReportingOverflow(by: pageSize)
                guard !offset.overflow else { throw FormatFailure.system(errno: EINVAL) }
                let result = try await snapshot.database.page(
                    in: name, columns: columns, offset: offset.partialValue, limit: pageSize,
                )
                guard let self, !Task.isCancelled else { return }
                self.columns = columns
                currentPage = page
                hasNext = result.hasNext
                let caption = String(format: String(localized: "Page %lld"), Int64(page) + 1)
                let notice = snapshot.copyNotice.map { "<p>\(PreviewHTML.escape($0))</p>" } ?? ""
                let body = notice + "<p>\(PreviewHTML.escape(caption))</p>" + PreviewHTML.table(
                    headers: columns.map(\.name),
                    rows: result.rows.map { $0.map(Self.display) },
                )
                preview.show(PreviewHTML.document(body: body))
            } catch {
                guard let self, !Task.isCancelled else { return }
                if columns.isEmpty {
                    preview.showFailure(error)
                } else {
                    presentMessage(String(localized: "Unable to Read This File"), message: FailureMessage.text(for: error))
                }
            }
        }
    }

    private static func display(_ value: SQLiteDatabase.Value) -> String {
        switch value {
        case .null: "NULL"
        case let .text(text): text
        case let .blob(bytes): "BLOB (\(FilePresentation.byteLabel(Int64(bytes))))"
        }
    }

    private func showColumns() {
        let rows = columns.map { column in
            let type = column.declaredType.isEmpty ? "—" : column.declaredType
            let detail = column.primaryKey ? "\(type) · \(String(localized: "Primary Key"))" : type
            return (column.name, detail)
        }
        let page = KeyValueListViewController(title: String(localized: "Columns"), rows: rows)
        navigationController?.pushViewController(page, animated: true)
    }
}
