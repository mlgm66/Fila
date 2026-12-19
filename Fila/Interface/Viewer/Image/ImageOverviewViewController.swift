import SnapKit
import UIKit

struct ImageOverview {
    struct Item {
        let name: String
        let size: CGSize?
        let fileIcon: FilePresentation.Icon?

        var dimensions: String? {
            size.map { "\(Int($0.width).formatted()) × \(Int($0.height).formatted())" }
        }
    }

    static let thumbnailSize = 360

    let title: String
    let count: Int
    let showsDimensions: Bool
    let item: (Int) -> Item
    let thumbnail: @MainActor (Int) async -> CGImage?
}

final class ImageOverviewViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private let source: ImageOverview
    private let current: Int
    private let onSelect: (Int, UIImage?) -> Void
    private var positioned = false
    private var closing = false

    private let closeButton = UIButton(type: .system)
    private let layout = UICollectionViewFlowLayout()
    private lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout)

    init(source: ImageOverview, current: Int, onSelect: @escaping (Int, UIImage?) -> Void) {
        self.source = source
        self.current = current
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.accessibilityViewIsModal = true

        let header = UIView()
        let title = UILabel()
        title.text = source.title
        let titleFont = UIFont.systemFont(ofSize: 17, weight: .semibold)
        title.font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: titleFont)
        title.adjustsFontForContentSizeCategory = true
        title.textAlignment = .center
        title.numberOfLines = 2
        title.accessibilityTraits.insert(.header)

        let count = UILabel()
        count.text = String(localized: "\(source.count) images")
        count.font = .preferredFont(forTextStyle: .caption1)
        count.adjustsFontForContentSizeCategory = true
        count.textColor = .secondaryLabel
        count.textAlignment = .center

        let labels = UIStackView(arrangedSubviews: [title, count])
        labels.axis = .vertical
        labels.spacing = 3
        header.addSubview(labels)
        labels.snp.makeConstraints { make in
            make.top.equalToSuperview().inset(20)
            make.leading.trailing.equalToSuperview().inset(54)
            make.bottom.equalToSuperview().inset(12)
        }

        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18)), for: .normal)
        closeButton.accessibilityLabel = String(localized: "Close Image Overview")
        closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        header.addSubview(closeButton)
        closeButton.snp.makeConstraints { make in
            make.top.equalToSuperview().inset(11)
            make.trailing.equalToSuperview().inset(6)
            make.size.equalTo(44)
        }

        let separator = UIView()
        separator.backgroundColor = .separator
        header.addSubview(separator)
        separator.snp.makeConstraints { make in
            make.leading.trailing.bottom.equalToSuperview()
            make.height.equalTo(1 / max(traitCollection.displayScale, 1))
        }

        layout.sectionInset = .init(top: 14, left: 12, bottom: 20, right: 12)
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 15
        collection.backgroundColor = .clear
        collection.contentInsetAdjustmentBehavior = .never
        collection.alwaysBounceVertical = true
        collection.register(ImageOverviewCell.self, forCellWithReuseIdentifier: ImageOverviewCell.reuse)
        collection.dataSource = self
        collection.delegate = self

        view.addSubview(header)
        view.addSubview(collection)
        header.snp.makeConstraints { make in
            make.top.leading.trailing.equalTo(view.safeAreaLayoutGuide)
        }
        collection.snp.makeConstraints { make in
            make.top.equalTo(header.snp.bottom)
            make.leading.trailing.bottom.equalTo(view.safeAreaLayoutGuide)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !positioned, collection.bounds.width > 0, collection.bounds.height > 0 else { return }
        collection.layoutIfNeeded()
        collection.scrollToItem(at: IndexPath(item: current, section: 0), at: .centeredVertically, animated: false)
        positioned = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIAccessibility.post(notification: .screenChanged, argument: closeButton)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        for cell in collection.visibleCells {
            (cell as? ImageOverviewCell)?.cancelThumbnail()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            layout.invalidateLayout()
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    private func close() {
        guard !closing else { return }
        closing = true
        dismiss(animated: true)
    }

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int {
        source.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ImageOverviewCell.reuse, for: indexPath) as! ImageOverviewCell
        let index = indexPath.item
        cell.configure(item: source.item(index), index: index, count: source.count, current: index == current)
        return cell
    }

    func collectionView(_: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        let index = indexPath.item
        (cell as? ImageOverviewCell)?.loadThumbnail(at: index, load: source.thumbnail)
    }

    func collectionView(_: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? ImageOverviewCell)?.cancelThumbnail(at: indexPath.item)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard !closing else { return }
        let cell = collectionView.cellForItem(at: indexPath) as? ImageOverviewCell
        onSelect(indexPath.item, cell?.previewImage)
        close()
    }

    func collectionView(
        _ collectionView: UICollectionView, layout _: UICollectionViewLayout, sizeForItemAt _: IndexPath,
    ) -> CGSize {
        let available = collectionView.bounds.width - layout.sectionInset.left - layout.sectionInset.right
        let side = max(1, floor((available - layout.minimumInteritemSpacing * 2) / 3))
        let caption = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traitCollection)
        let dimensions = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        let metadata = source.showsDimensions ? ceil(dimensions.lineHeight) : 0
        return CGSize(width: side, height: side + 5 + ceil(caption.lineHeight * 2) + metadata)
    }
}

private final class ImageOverviewCell: UICollectionViewCell {
    static let reuse = "ImageOverviewCell"

    private let thumbnail = UIImageView()
    private let placeholder = UIImageView()
    private let name = UILabel()
    private let dimensions = UILabel()
    private let check = UIImageView()
    private var representedIndex: Int?
    private var thumbnailTask: Task<Void, Never>?
    private var placeholderWidth: Constraint?

    var previewImage: UIImage? { thumbnail.image }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        thumbnail.backgroundColor = .secondarySystemFill
        thumbnail.contentMode = .scaleAspectFit
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 7
        thumbnail.layer.cornerCurve = .continuous
        contentView.addSubview(thumbnail)
        thumbnail.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview()
            make.height.equalTo(thumbnail.snp.width)
        }

        placeholder.contentMode = .scaleAspectFit
        placeholder.tintColor = .tertiaryLabel
        thumbnail.addSubview(placeholder)
        placeholder.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.height.equalTo(placeholder.snp.width)
            make.width.lessThanOrEqualTo(thumbnail.snp.width).multipliedBy(0.75)
            placeholderWidth = make.width.equalTo(64).priority(.high).constraint
        }

        check.image = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        check.contentMode = .center
        check.tintColor = .white
        check.layer.cornerRadius = 10
        check.layer.borderWidth = 1.5
        contentView.addSubview(check)
        check.snp.makeConstraints { make in
            make.trailing.bottom.equalTo(thumbnail).inset(4)
            make.size.equalTo(20)
        }

        name.font = .preferredFont(forTextStyle: .footnote)
        name.adjustsFontForContentSizeCategory = true
        name.textAlignment = .center
        name.numberOfLines = 2
        name.lineBreakMode = .byTruncatingTail
        dimensions.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
        )
        dimensions.adjustsFontForContentSizeCategory = true
        dimensions.textColor = .secondaryLabel
        dimensions.textAlignment = .center
        dimensions.lineBreakMode = .byTruncatingTail
        let captions = UIStackView(arrangedSubviews: [name, dimensions])
        captions.axis = .vertical
        contentView.addSubview(captions)
        captions.snp.makeConstraints { make in
            make.top.equalTo(thumbnail.snp.bottom).offset(5)
            make.leading.trailing.equalToSuperview()
            make.bottom.lessThanOrEqualToSuperview()
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { thumbnailTask?.cancel() }

    override func prepareForReuse() {
        super.prepareForReuse()
        cancelThumbnail()
        representedIndex = nil
    }

    func configure(item: ImageOverview.Item, index: Int, count: Int, current: Bool) {
        representedIndex = index
        thumbnail.image = nil
        placeholder.isHidden = false
        if let icon = item.fileIcon {
            placeholder.image = FilePresentation.image(for: icon)
            placeholderWidth?.update(offset: 64)
        } else {
            placeholder.image = UIImage(systemName: "photo", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24))
            placeholderWidth?.update(offset: 28)
        }
        name.text = item.name
        dimensions.text = item.dimensions
        dimensions.isHidden = item.dimensions == nil
        thumbnail.layer.borderWidth = current ? 2 : 0
        check.isHidden = !current
        updateOutline()
        accessibilityLabel = [item.name, item.dimensions, String(localized: "\(index + 1) of \(count)")]
            .compactMap { $0 }.joined(separator: ", ")
        accessibilityTraits = current ? [.button, .selected] : .button
    }

    func loadThumbnail(at index: Int, load: @escaping @MainActor (Int) async -> CGImage?) {
        cancelThumbnail()
        thumbnailTask = Task { [weak self] in
            guard let image = await load(index), let self, !Task.isCancelled, representedIndex == index else { return }
            thumbnail.image = UIImage(cgImage: image)
            placeholder.isHidden = true
        }
    }

    func cancelThumbnail(at index: Int? = nil) {
        guard index == nil || index == representedIndex else { return }
        thumbnailTask?.cancel()
        thumbnailTask = nil
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateOutline()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateOutline()
    }

    private func updateOutline() {
        thumbnail.layer.borderColor = tintColor.resolvedColor(with: traitCollection).cgColor
        check.backgroundColor = tintColor
        check.layer.borderColor = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
    }
}
