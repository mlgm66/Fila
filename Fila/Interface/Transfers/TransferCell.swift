import FilaBackendUI
import FilaProtocol
import SnapKit
import Then
import UIKit

/// 进行中的任务可点开进度或冲突；已完成的任务显示结果。
final class TransferCell: UICollectionViewListCell {
    var onAction: (() -> Void)?
    private let actionButton = UIButton(type: .system)

    private let symbolView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let detailLabel = UILabel()
    private let amountLabel = UILabel()
    private let percentageLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let progressStack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    override func layoutSubviews() {
        updateListMargins()
        super.layoutSubviews()
    }

    private func build() {
        symbolView.do {
            $0.contentMode = .center
            $0.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title3)
            $0.isAccessibilityElement = false
        }
        titleLabel.do {
            $0.font = .preferredFont(forTextStyle: .headline)
            $0.lineBreakMode = .byTruncatingMiddle
            $0.numberOfLines = 0
        }
        subtitleLabel.do {
            $0.font = .preferredFont(forTextStyle: .subheadline)
            $0.textColor = .secondaryLabel
            $0.lineBreakMode = .byTruncatingMiddle
        }
        for label in [detailLabel, amountLabel, percentageLabel] {
            label.do {
                $0.font = .preferredFont(forTextStyle: .footnote)
                $0.textColor = .secondaryLabel
                $0.lineBreakMode = .byTruncatingMiddle
            }
        }
        detailLabel.numberOfLines = 0
        percentageLabel.do {
            $0.font = FilaUI.Font.monospacedFootnote
            $0.textAlignment = .right
            $0.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        for label in [titleLabel, subtitleLabel, detailLabel, amountLabel, percentageLabel] {
            label.adjustsFontForContentSizeCategory = true
        }
        let numbers = UIStackView(arrangedSubviews: [spinner, amountLabel, percentageLabel]).then {
            $0.axis = .horizontal
            $0.alignment = .center
            $0.spacing = FilaUI.Spacing.small
        }
        progressStack.do {
            $0.axis = .vertical
            $0.spacing = FilaUI.Spacing.small
            $0.addArrangedSubview(progressView)
            $0.addArrangedSubview(numbers)
        }
        actionButton.configuration = .gray()
        actionButton.configuration?.cornerStyle = .capsule
        actionButton.configuration?.buttonSize = .small
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.addAction(UIAction { [weak self] _ in self?.onAction?() }, for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [titleLabel, actionButton]).then {
            $0.axis = .horizontal
            $0.alignment = .center
            $0.spacing = FilaUI.Spacing.small
        }
        let text = UIStackView(arrangedSubviews: [header, subtitleLabel, progressStack, detailLabel]).then {
            $0.axis = .vertical
            $0.spacing = FilaUI.Spacing.compact
            $0.setCustomSpacing(FilaUI.Spacing.medium, after: subtitleLabel)
        }
        contentView.addSubview(symbolView)
        contentView.addSubview(text)
        symbolView.snp.makeConstraints { make in
            make.leading.equalTo(contentView.layoutMarginsGuide)
            make.top.equalTo(text)
            make.width.height.equalTo(FilaUI.IconSize.file)
        }
        text.snp.makeConstraints { make in
            make.leading.equalTo(symbolView.snp.trailing).offset(FilaUI.Spacing.medium)
            make.trailing.equalTo(contentView.layoutMarginsGuide)
            make.top.bottom.equalToSuperview().inset(FilaUI.Spacing.medium)
        }
        separatorLayoutGuide.snp.makeConstraints { make in
            make.leading.equalTo(text)
        }
        spinner.setContentHuggingPriority(.required, for: .horizontal)
        spinner.isAccessibilityElement = false
        progressView.isAccessibilityElement = false
    }

    func configure(_ operation: OperationCenter.Operation) {
        symbolView.image = UIImage(systemName: operation.kind.symbol)
        symbolView.tintColor = operation.isRunning ? tintColor : .secondaryLabel
        titleLabel.text = operation.succeeded ? operation.kind.completionTitle : operation.title
        subtitleLabel.text = operation.subtitle
        subtitleLabel.isHidden = operation.subtitle.isEmpty
        subtitleLabel.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 1

        progressStack.isHidden = !operation.isRunning
        detailLabel.isHidden = true
        detailLabel.text = nil
        spinner.stopAnimating()

        switch operation.state {
        case let .running(progress):
            let fraction = progress?.fraction
            progressView.isHidden = fraction == nil
            progressView.progress = Float(fraction ?? 0)
            percentageLabel.isHidden = fraction == nil
            percentageLabel.text = fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) }
            spinner.isHidden = fraction != nil
            if fraction == nil {
                spinner.startAnimating()
            }
            amountLabel.text = Self.workingAmount(progress)

        case .waitingForConflict:
            progressStack.isHidden = true
            setDetail(String(localized: "Waiting for a Decision"), color: .systemOrange)

        case let .finished(failure):
            if let real = operation.failure {
                setDetail(FailureText.summary(for: real), color: .systemRed)
            } else if failure.code == .cancelled {
                titleLabel.text = String(localized: "Cancelled")
            } else if !failure.recoveryPaths.isEmpty {
                let names = failure.recoveryPaths.map { ($0 as NSString).lastPathComponent }
                setDetail(FailureMessage.backupLocations(names), color: .secondaryLabel)
            }

        case .interrupted:
            setDetail(
                String(localized: "Stopped when Fila closed. Check for incomplete files."),
                color: .systemOrange,
            )
        }

        let undoTitle = operation.succeeded ? operation.undo?.title : nil
        let action = operation.isCancellable ? String(localized: "Cancel") : undoTitle
        if actionButton.configuration?.title != action {
            actionButton.configuration?.title = action
        }
        actionButton.isHidden = action == nil
        isAccessibilityElement = false
        titleLabel.isAccessibilityElement = true
        titleLabel.accessibilityIdentifier = "fila.task." + operation.id.uuidString
        titleLabel.accessibilityTraits = operation.isRunning && operation.kind.canReopen ? .button : .staticText
        accessibilityElements = action == nil ? [titleLabel] : [titleLabel, actionButton]
        titleLabel.accessibilityLabel = [
            titleLabel.text, operation.subtitle, detailLabel.text,
            progressStack.isHidden ? nil : amountLabel.text,
            progressStack.isHidden ? nil : percentageLabel.text,
        ].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func setDetail(_ text: String, color: UIColor) {
        detailLabel.text = text
        detailLabel.textColor = color
        detailLabel.isHidden = false
    }

    private static func workingAmount(_ progress: JobProgress?) -> String {
        guard let progress else { return String(localized: "Preparing…") }
        if progress.bytesTotal > 0 {
            return FilePresentation.byteLabel(progress.bytesDone)
                + " / " + FilePresentation.byteLabel(progress.bytesTotal)
        }
        if progress.itemsTotal > 0 {
            return "\(progress.itemsDone) / \(progress.itemsTotal)"
        }
        if progress.bytesDone > 0 {
            return FilePresentation.byteLabel(progress.bytesDone)
        }
        if progress.itemsDone > 0 {
            return String(localized: "\(progress.itemsDone) items")
        }
        return String(localized: "Preparing…")
    }
}
