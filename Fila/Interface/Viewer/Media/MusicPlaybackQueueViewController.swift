import Then
import UIKit

final class MusicPlaybackQueueViewController: UITableViewController {
    private var paths: [String]
    private var current: String
    private let onSelect: (String) -> Void

    init(paths: [String], current: String, onSelect: @escaping (String) -> Void) {
        self.paths = paths
        self.current = current
        self.onSelect = onSelect
        super.init(style: .insetGrouped)
        title = String(localized: "Playback Queue")
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "Done"),
            primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) },
        )
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func update(paths: [String], current: String) {
        self.paths = paths
        self.current = current
        if isViewLoaded { tableView.reloadData() }
    }

    func showListFailure(_ message: String) {
        tableView.tableFooterView = UILabel().then {
            $0.text = message
            $0.textAlignment = .center
            $0.textColor = .secondaryLabel
            $0.font = .preferredFont(forTextStyle: .footnote)
            $0.numberOfLines = 0
            $0.sizeToFit()
        }
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        paths.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "track") ?? UITableViewCell(style: .default, reuseIdentifier: "track")
        let path = paths[indexPath.row]
        let selected = path == current
        cell.contentConfiguration = cell.defaultContentConfiguration().with {
            $0.text = (path as NSString).lastPathComponent
            $0.image = UIImage(systemName: selected ? "play.fill" : "music.note")
            $0.imageProperties.tintColor = selected ? .systemBlue : .secondaryLabel
        }
        cell.accessibilityTraits = selected ? [.button, .selected] : .button
        return cell
    }

    override func tableView(_: UITableView, didSelectRowAt indexPath: IndexPath) {
        let path = paths[indexPath.row]
        dismiss(animated: true) { [onSelect] in onSelect(path) }
    }
}
