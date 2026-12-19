import FilaBackendUI
import FilaClient
import FilaProtocol
import UIKit

final class SQLiteViewerViewController: TabContentTableViewController, PreviewPreparing {
    private let details: FileDetails
    private let file: DescriptorFile
    private let link: any LocalFileAccess
    private let isSourceCopy: Bool
    private var snapshot: SQLiteSnapshot?
    private var names: [String] = []
    let opening = PreviewOpening()
    private var loading: Task<Void, Never>?

    init(details: FileDetails, file: DescriptorFile, link: any LocalFileAccess, isSourceCopy: Bool) {
        self.details = details
        self.file = file
        self.link = link
        self.isSourceCopy = isSourceCopy
        super.init(style: .insetGrouped)
        title = details.node.name
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { loading?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Table")
        tableView.backgroundView = opening.indicator
        loading = Task { [weak self, details, file, link, isSourceCopy] in
            defer { file.close() }
            do {
                let snapshot = try await SQLiteSnapshot.open(file: file, path: details.path, link: link, isSourceCopy: isSourceCopy)
                let names = try await snapshot.database.tables()
                guard let self, !Task.isCancelled else { return }
                self.snapshot = snapshot
                self.names = names
                if names.isEmpty {
                    tableView.backgroundView = StatusView(content: .message(
                        symbol: "tablecells", title: String(localized: "No Items"), detail: snapshot.copyNotice,
                    ))
                } else {
                    tableView.backgroundView = nil
                }
                tableView.reloadData()
                opening.finish()
            } catch {
                guard let self, !Task.isCancelled else { return }
                tableView.backgroundView = StatusView(content: .message(
                    symbol: "exclamationmark.triangle",
                    title: String(localized: "Unable to Read This File"),
                    detail: FailureMessage.text(for: error),
                ))
                opening.finish()
            }
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { names.count }

    func tableView(_: UITableView, titleForHeaderInSection _: Int) -> String? {
        names.isEmpty ? nil : snapshot?.copyNotice
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Table", for: indexPath)
        var content = UIListContentConfiguration.cell()
        content.text = names[indexPath.row]
        content.image = UIImage(systemName: "tablecells")
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let snapshot else { return }
        let page = SQLiteTableViewController(table: names[indexPath.row], snapshot: snapshot)
        navigationController?.pushViewController(page, animated: true)
    }
}
