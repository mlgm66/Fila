import FilaBackendUI
import FilaFormats
import ImageIO
import SnapKit
import UIKit

final class StaticPreviewViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private enum Row {
        case text(String, PreviewHTML.Block.Style)
        case disclosure(UUID, String, Bool)
        case table([String], headers: [String], heading: Bool)
        case image(Data, String)
    }

    let opening = PreviewOpening()
    private let table = UITableView(frame: .zero, style: .plain)
    private var blocks: [PreviewHTML.Block] = []
    private var rows: [Row] = []
    private var disclosures: [UUID: Bool] = [:]
    private var worker: Task<Void, Never>?
    private var failureView: StatusView?

    deinit { worker?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        table.dataSource = self
        table.delegate = self
        table.separatorStyle = .none
        table.rowHeight = UITableView.automaticDimension
        table.register(UITableViewCell.self, forCellReuseIdentifier: "PreviewText")
        table.register(StaticTableCell.self, forCellReuseIdentifier: "PreviewColumns")
        view.addSubview(table)
        view.addSubview(opening.indicator)
        table.snp.makeConstraints { $0.edges.equalToSuperview() }
        opening.indicator.snp.makeConstraints { $0.center.equalToSuperview() }
    }

    func show(_ html: String) {
        loadViewIfNeeded()
        worker?.cancel()
        opening.indicator.startAnimating()
        worker = Task { [weak self] in
            let parsing = Task.detached(priority: .userInitiated) { try PreviewHTML.blocks(in: html) }
            do {
                let blocks = try await withTaskCancellationHandler {
                    try await parsing.value
                } onCancel: { parsing.cancel() }
                guard let self, !Task.isCancelled else { return }
                self.blocks = blocks
                disclosures.removeAll()
                failureView?.removeFromSuperview()
                failureView = nil
                table.isHidden = false
                reload()
                table.setContentOffset(.zero, animated: false)
                opening.finish()
            } catch {
                guard !Task.isCancelled else { return }
                self?.showFailure(error)
            }
        }
    }

    func showFailure(_ error: Error) {
        loadViewIfNeeded()
        worker?.cancel()
        opening.finish()
        table.isHidden = true
        failureView?.removeFromSuperview()
        let status = StatusView(content: .message(
            symbol: "exclamationmark.triangle",
            title: String(localized: "Unable to Read This File"),
            detail: FailureMessage.text(for: error),
        ))
        view.addSubview(status)
        status.snp.makeConstraints { $0.edges.equalToSuperview() }
        failureView = status
    }

    private func reload() {
        rows.removeAll(keepingCapacity: true)
        append(blocks)
        table.reloadData()
    }

    private func append(_ blocks: [PreviewHTML.Block]) {
        for block in blocks {
            switch block {
            case let .text(text, style):
                rows.append(.text(text, style))
            case let .disclosure(id, title, expanded, children):
                let open = disclosures[id] ?? expanded
                rows.append(.disclosure(id, title.isEmpty ? String(localized: "Details") : title, open))
                if open { append(children) }
            case let .table(headers, values):
                if !headers.isEmpty {
                    rows.append(.table(headers, headers: headers, heading: true))
                }
                rows += values.map { .table($0, headers: headers, heading: false) }
            case let .image(data, alternate):
                rows.append(.image(data, alternate))
            }
        }
    }

    func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = rows[indexPath.row]
        if case let .table(values, headers, heading) = row,
           let cell = tableView.dequeueReusableCell(withIdentifier: "PreviewColumns", for: indexPath) as? StaticTableCell {
            cell.configure(values, headers: headers, heading: heading)
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: "PreviewText", for: indexPath)
        var configuration = UIListContentConfiguration.cell()
        configuration.textProperties.numberOfLines = 0
        cell.selectionStyle = .none
        cell.accessoryView = nil
        cell.accessibilityTraits = .staticText

        switch row {
        case let .text(text, style):
            configuration.text = text
            switch style {
            case .body:
                break
            case .heading:
                configuration.textProperties.font = .preferredFont(forTextStyle: .title2)
                cell.accessibilityTraits.insert(.header)
            case .quote, .caption:
                configuration.textProperties.color = .secondaryLabel
            case .code:
                let font = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
                configuration.textProperties.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
            }
        case let .disclosure(_, title, expanded):
            configuration.text = title
            configuration.textProperties.font = .preferredFont(forTextStyle: .headline)
            let arrow = UIImageView(image: UIImage(systemName: expanded ? "chevron.down" : "chevron.right"))
            arrow.tintColor = .secondaryLabel
            cell.accessoryView = arrow
            cell.selectionStyle = .default
            cell.accessibilityTraits = .button
        case let .image(data, alternate):
            configuration.text = alternate
            configuration.imageProperties.maximumSize = CGSize(width: 280, height: 180)
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceCreateThumbnailWithTransform: true,
                   kCGImageSourceThumbnailMaxPixelSize: 560,
               ] as CFDictionary) {
                configuration.image = UIImage(cgImage: thumbnail)
            }
        case .table:
            break
        }
        cell.contentConfiguration = configuration
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard case let .disclosure(id, _, open) = rows[indexPath.row] else { return }
        tableView.deselectRow(at: indexPath, animated: false)
        disclosures[id] = !open
        reload()
    }
}

private final class StaticTableCell: UITableViewCell {
    static let maximumColumns = 4
    private let columns = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        columns.alignment = .top
        columns.spacing = 16
        contentView.addSubview(columns)
        columns.snp.makeConstraints { $0.edges.equalTo(contentView.layoutMarginsGuide) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(_ values: [String], headers: [String], heading: Bool) {
        columns.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let width = max(values.count, headers.count)
        let vertical = width > Self.maximumColumns || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        columns.axis = vertical ? .vertical : .horizontal
        columns.distribution = vertical ? .fill : .fillEqually
        columns.alignment = vertical ? .fill : .top
        columns.spacing = vertical ? 4 : 16
        if vertical {
            let text = values.enumerated().map { index, value in
                index < headers.count && !heading ? headers[index] + ": " + value : value
            }.joined(separator: "\n")
            addLabel(text, heading: heading)
        } else {
            for index in 0 ..< width { addLabel(index < values.count ? values[index] : "", heading: heading) }
        }
        backgroundColor = heading ? .secondarySystemBackground : .systemBackground
        accessibilityTraits = heading ? [.staticText, .header] : .staticText
    }

    private func addLabel(_ text: String, heading: Bool) {
        let label = UILabel()
        label.text = text
        label.adjustsFontForContentSizeCategory = true
        label.font = .preferredFont(forTextStyle: heading ? .headline : .body)
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        columns.addArrangedSubview(label)
    }
}
