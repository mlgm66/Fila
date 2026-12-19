import AlertController
import FilaBackendUI
import FilaClient
import FilaFormats
import FilaProtocol
import SnapKit
import Then
import UIKit

final class HexViewerViewController: TabContentViewController {
    private static let pageByteCount = 64 * 1024
    private static let cachedPageCount = 32

    private let path: String
    private let link: any LocalFileAccess
    private let canWrite: Bool
    private var file: DescriptorFile
    private var grid: HexGridLayout?
    private var headerHeight: Constraint?
    private var selectedOffset: Int64?
    private var edits: [Int64: UInt8] = [:]
    private var isSaving = false
    private var pages: [Int64: Data] = [:]
    private var pageOrder: [Int64] = []

    private let header = HexGridView()
    private let table = UITableView(frame: .zero, style: .plain)
    private let position = UILabel().then {
        $0.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .medium))
        $0.textColor = .secondaryLabel
        $0.adjustsFontForContentSizeCategory = true
        $0.adjustsFontSizeToFitWidth = true
        $0.minimumScaleFactor = 0.8
    }

    private lazy var previousButton = stepButton(-1, symbol: "chevron.left", title: String(localized: "Previous Byte"))
    private lazy var nextButton = stepButton(1, symbol: "chevron.right", title: String(localized: "Next Byte"))
    private lazy var editButton = cursorButton(String(localized: "Edit")) { [weak self] in
        self?.editByte()
    }
    private lazy var offsetButton = cursorButton(String(localized: "Go To")) { [weak self] in
        self?.goToOffset()
    }.then {
        $0.accessibilityLabel = String(localized: "Go to Offset")
    }
    private lazy var cancelItem = NavigationBackButton.makeItem(isCancel: true) { [weak self] in
        self?.discardEdits()
    }
    private lazy var saveItem = UIBarButtonItem(
        image: UIImage(systemName: "checkmark"), style: .plain, target: self, action: #selector(askToSave),
    ).then {
        $0.title = String(localized: "Save")
        $0.accessibilityLabel = $0.title
    }

    init(details: FileDetails, file: DescriptorFile, link: any LocalFileAccess, canWrite: Bool) {
        path = details.path
        self.file = file
        self.link = link
        self.canWrite = canWrite
        selectedOffset = file.byteCount > 0 ? 0 : nil
        super.init(nibName: nil, bundle: nil)
        title = (path as NSString).lastPathComponent
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        table.do {
            $0.backgroundColor = .systemBackground
            $0.contentInsetAdjustmentBehavior = .never
            $0.dataSource = self
            $0.separatorStyle = .none
            $0.rowHeight = 30
            $0.estimatedRowHeight = 0
            $0.allowsSelection = false
            $0.register(HexRowCell.self, forCellReuseIdentifier: HexRowCell.identifier)
        }

        editButton.isHidden = !canWrite
        let spacer = UIView()
        let cursor = UIStackView(arrangedSubviews: [position, spacer, previousButton, nextButton, editButton, offsetButton]).then {
            $0.alignment = .center
            $0.setCustomSpacing(FilaUI.Spacing.small, after: nextButton)
            $0.setCustomSpacing(FilaUI.Spacing.compact, after: editButton)
        }
        let divider = UIView().then { $0.backgroundColor = .separator }
        [header, table, divider, cursor].forEach(view.addSubview)
        header.snp.makeConstraints { make in
            make.top.leading.trailing.equalTo(view.safeAreaLayoutGuide)
            headerHeight = make.height.equalTo(32).constraint
        }
        table.snp.makeConstraints { make in
            make.top.equalTo(header.snp.bottom)
            make.leading.trailing.equalTo(header)
            make.bottom.equalTo(divider.snp.top)
        }
        divider.snp.makeConstraints { make in
            make.leading.trailing.equalTo(table)
            make.bottom.equalTo(cursor.snp.top).offset(-FilaUI.Spacing.compact)
            make.height.equalTo(1 / max(1, traitCollection.displayScale))
        }
        cursor.snp.makeConstraints { make in
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide).inset(FilaUI.Spacing.medium)
            make.bottom.equalTo(view.safeAreaLayoutGuide).inset(FilaUI.Spacing.compact)
        }
        spacer.snp.makeConstraints { make in
            make.width.greaterThanOrEqualTo(0)
        }
        for button in [editButton, offsetButton] {
            button.snp.makeConstraints { make in
                make.size.greaterThanOrEqualTo(FilaUI.minimumTapTarget)
            }
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        }
        for button in [previousButton, nextButton] {
            button.snp.makeConstraints { make in make.size.equalTo(FilaUI.minimumTapTarget) }
        }
        position.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        position.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        if file.byteCount == 0 {
            table.backgroundView = StatusView(content: .message(
                symbol: "doc", title: String(localized: "Empty File"), detail: nil,
            ))
        }
        (parent as? ViewerContainerViewController)?.confirmReplacement = { [weak self] prepareToPresent, replace in
            guard let self, !isSaving else { return }
            guard !edits.isEmpty else { return replace() }
            prepareToPresent()
            confirmDiscarding(then: replace)
        }
        refreshControls()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = table.bounds.width
        guard width > 0, grid?.width != width || grid?.font != HexGridLayout.byteFont(for: traitCollection) else { return }
        let topOffset = Int64(table.indexPathsForVisibleRows?.first?.row ?? 0) * Int64(bytesPerRow)
        let cursorWasVisible = selectedOffset.map { table.indexPathsForVisibleRows?.contains(indexPath(for: $0)) == true } ?? false
        let digits = max(8, String(max(0, file.byteCount - 1), radix: 16).count)
        let grid = HexGridLayout(width: width, offsetDigits: digits, traits: traitCollection)
        self.grid = grid
        header.grid = grid
        headerHeight?.update(offset: grid.headerHeight)
        table.rowHeight = grid.rowHeight
        table.reloadData()
        if topOffset < file.byteCount {
            table.scrollToRow(at: indexPath(for: topOffset), at: .top, animated: false)
            if cursorWasVisible, let selectedOffset { reveal(selectedOffset) }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            view.setNeedsLayout()
        }
    }

    private var bytesPerRow: Int { grid?.bytesPerRow ?? 8 }

    private func cursorButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        let configuration = UIButton.Configuration.plain().with {
            $0.title = title
            $0.buttonSize = .small
            $0.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 6, bottom: 9, trailing: 6)
        }
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
        let background = UIView().then {
            $0.isUserInteractionEnabled = false
            $0.layer.cornerRadius = 8
            $0.layer.cornerCurve = .continuous
        }
        button.insertSubview(background, at: 0)
        background.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.top.bottom.equalToSuperview().inset(7)
        }
        button.configurationUpdateHandler = { button in
            let opacity: CGFloat = button.isHighlighted ? 0.24 : FilaUI.selectionTintAlpha
            background.backgroundColor = button.tintColor.withAlphaComponent(button.isEnabled ? opacity : 0.06)
        }
        return button
    }

    private func stepButton(_ delta: Int64, symbol: String, title: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: symbol)
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            guard let self, let selectedOffset else { return }
            select(selectedOffset + delta)
            reveal(selectedOffset + delta)
        })
        button.accessibilityLabel = title
        return button
    }

    private func refreshCursor() {
        if let selectedOffset, let original = originalByte(at: selectedOffset) {
            let value = edits[selectedOffset].map { HexGridView.hex(original) + " → " + HexGridView.hex($0) }
                ?? HexGridView.hex(original)
            position.text = "0x" + HexGridView.address(selectedOffset) + " · " + value
            editButton.isEnabled = !isSaving
        } else {
            position.text = FilePresentation.byteLabel(file.byteCount)
            editButton.isEnabled = false
        }
        previousButton.isEnabled = !isSaving && (selectedOffset ?? 0) > 0
        nextButton.isEnabled = !isSaving && (selectedOffset ?? file.byteCount) < file.byteCount - 1
    }

    private func refreshControls() {
        refreshCursor()
        offsetButton.isEnabled = !isSaving && file.byteCount > 0
        cancelItem.isEnabled = !isSaving
        saveItem.isEnabled = !isSaving
        navigationItem.hidesBackButton = !edits.isEmpty
        navigationItem.leftBarButtonItem = edits.isEmpty ? nil : cancelItem
        trailingNavigationItems = edits.isEmpty ? [] : [saveItem]
        (parent as? ViewerContainerViewController)?.refreshBarItems()
    }

    private func page(_ index: Int64) -> Data {
        if let cached = pages[index] { return cached }
        let size = Self.pageByteCount
        guard let data = try? file.read(at: index * Int64(size), count: size) else { return Data() }
        pages[index] = data
        pageOrder.append(index)
        if pageOrder.count > Self.cachedPageCount { pages.removeValue(forKey: pageOrder.removeFirst()) }
        return data
    }

    private func originalByte(at offset: Int64) -> UInt8? {
        let size = Int64(Self.pageByteCount)
        let data = page(offset / size)
        let index = Int(offset % size)
        return index < data.count ? data[index] : nil
    }

    private func indexPath(for offset: Int64) -> IndexPath {
        IndexPath(row: Int(offset / Int64(bytesPerRow)), section: 0)
    }

    private func show(_ cell: HexRowCell, at indexPath: IndexPath) {
        let offset = Int64(indexPath.row) * Int64(bytesPerRow)
        let size = Int64(Self.pageByteCount)
        let data = page(offset / size)
        let start = Int(offset % size)
        var bytes: [UInt8] = []
        var edited: Set<Int> = []
        if start < data.count {
            bytes = Array(data[start ..< min(start + bytesPerRow, data.count)])
            for column in bytes.indices {
                if let value = edits[offset + Int64(column)] {
                    bytes[column] = value
                    edited.insert(column)
                }
            }
        }
        let selected = selectedOffset.flatMap { index -> Int? in
            guard index >= offset, index - offset < Int64(bytes.count) else { return nil }
            return Int(index - offset)
        }
        cell.gridView.grid = grid
        cell.gridView.row = .init(offset: offset, bytes: bytes, selected: selected, edited: edited, isStriped: indexPath.row % 2 == 1)
    }

    private func redrawRow(at offset: Int64) {
        let indexPath = indexPath(for: offset)
        if let cell = table.cellForRow(at: indexPath) as? HexRowCell { show(cell, at: indexPath) }
    }

    private func select(_ offset: Int64) {
        guard !isSaving, offset >= 0, offset < file.byteCount, offset != selectedOffset else { return }
        let previous = selectedOffset
        selectedOffset = offset
        if let previous, indexPath(for: previous) != indexPath(for: offset) { redrawRow(at: previous) }
        redrawRow(at: offset)
        refreshCursor()
    }

    private func reveal(_ offset: Int64, centered: Bool = false) {
        let indexPath = indexPath(for: offset)
        let visible = CGRect(origin: table.contentOffset, size: table.bounds.size)
        if centered || !visible.contains(table.rectForRow(at: indexPath)) {
            table.scrollToRow(at: indexPath, at: .middle, animated: false)
        }
    }

    private func goToOffset() {
        let alert = FilaAlertViewController.input(
            title: String.LocalizationValue("Go to Offset"),
            message: String.LocalizationValue("Enter a decimal offset, or a hexadecimal offset with a 0x prefix."),
            placeholder: String.LocalizationValue("Offset"),
            text: "",
            doneButtonText: String.LocalizationValue("Go"),
        ) { [weak self] text in
            guard let self else { return }
            guard let offset = HexWindow.parseOffset(text) else {
                presentOffsetError(String(localized: "That is not a valid offset. Enter a decimal offset, or a hexadecimal offset with a 0x prefix."))
                return
            }
            guard offset < file.byteCount else {
                presentOffsetError(String(
                    format: String(localized: "This offset is past the end of the file. Enter 0x%llx or less."),
                    max(0, file.byteCount - 1),
                ))
                return
            }
            select(offset)
            reveal(offset, centered: true)
        }
        present(alert, animated: true)
    }

    private func presentOffsetError(_ message: String) {
        let alert = FilaAlertViewController(title: String.LocalizationValue("Invalid Offset"), message: .init(message)) { [weak self] context in
            context.allowSimpleDispose()
            context.addAction(title: String.LocalizationValue("Close"), role: .cancel) { context.dispose() }
            context.addAction(title: String.LocalizationValue("Go to Offset"), role: .normal) {
                context.dispose { self?.goToOffset() }
            }
        }
        present(alert, animated: true)
    }

    private func editByte() {
        guard canWrite else { return }
        guard !isSaving, let offset = selectedOffset, let original = originalByte(at: offset) else { return }
        let alert = FilaAlertViewController.input(
            title: String.LocalizationValue("Edit Byte"),
            message: .init(String(
                format: String(localized: "Enter two hex digits (00–FF) for the byte at %@."),
                "0x" + HexGridView.address(offset),
            )),
            placeholder: .init(HexGridView.hex(0)),
            text: HexGridView.hex(edits[offset] ?? original),
            doneButtonText: String.LocalizationValue("Apply"),
        ) { [weak self] text in
            guard let self else { return }
            let hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard hex.utf8.count == 2, hex.allSatisfy(\.isHexDigit), let byte = UInt8(hex, radix: 16) else {
                presentMessage(
                    String(localized: "Invalid Byte"),
                    message: String(localized: "Enter exactly two hexadecimal digits from 00 to FF."),
                )
                return
            }
            edits[offset] = byte == original ? nil : byte
            redrawRow(at: offset)
            refreshControls()
        }
        present(alert, animated: true)
    }

    private func discardEdits() {
        confirmDiscarding()
    }

    private func confirmDiscarding(then leave: (() -> Void)? = nil) {
        let alert = FilaAlertViewController.discardChanges { [weak self] in
            guard let self else { return }
            self.edits.removeAll()
            self.table.reloadData()
            self.refreshControls()
            leave?()
        }
        presentDiscardPrompt(alert)
    }

    @objc private func askToSave() {
        guard !isSaving, !edits.isEmpty else { return }
        let alert = FilaAlertViewController(
            title: String.LocalizationValue("Back Up and Save"),
            message: String.LocalizationValue("The original will be kept beside the edited file as a backup."),
        ) { [weak self] context in
            context.addAction(title: String.LocalizationValue("Cancel"), role: .cancel) { context.dispose() }
            context.addAction(title: String.LocalizationValue("Save"), role: .normal) { context.dispose { self?.save() } }
        }
        present(alert, animated: true)
    }

    private func save() {
        isSaving = true
        refreshControls()
        Task { [weak self] in
            guard let self else { return }
            do {
                let backupPath = try await ProgressCard.run(
                    title: String(localized: "Back Up and Save"),
                    message: String(localized: "Preparing the backup and writing your edits."),
                    cancellable: false,
                    from: self,
                ) { _ in
                    let result = try await HexFileSave.save(self.edits, source: self.file, at: self.path, link: self.link)
                    self.file = result.file
                    return result.backupPath
                }
                edits.removeAll()
                pages.removeAll()
                pageOrder.removeAll()
                table.reloadData()
                isSaving = false
                refreshControls()
                if backupPath.hasSuffix(".bak") {
                    Toast.show(String(localized: "Saved with Backup"))
                } else {
                    presentMessage(String(localized: "Saved with Backup"), message: String(
                        format: String(localized: "Backup saved as %@."), (backupPath as NSString).lastPathComponent,
                    ))
                }
            } catch {
                isSaving = false
                refreshControls()
                let preserved = error as? HexFileSave.PreservedFile
                let cause = preserved?.cause ?? error
                var message = (cause as? FilaFailure)?.systemError == ESTALE
                    ? String(localized: "The file changed on disk. Reopen it before editing bytes again.")
                    : FailureMessage.text(for: cause, whileWriting: true)
                if let preserved {
                    message += "\n\n" + String(
                        format: String(localized: "Check the file and the recovery path %@ before saving again."), preserved.path,
                    )
                }
                presentMessage(String(localized: "Unable to Save"), message: message)
            }
        }
    }
}

extension HexViewerViewController: UITableViewDataSource {
    func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
        let width = Int64(bytesPerRow)
        return Int(file.byteCount / width + (file.byteCount % width == 0 ? 0 : 1))
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: HexRowCell.identifier, for: indexPath)
        if let cell = cell as? HexRowCell {
            cell.gridView.selectByte = { [weak self] in self?.select($0) }
            show(cell, at: indexPath)
        }
        return cell
    }
}
