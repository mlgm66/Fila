import FilaBackendKit
import FilaBackendUI
import FilaProtocol
import SnapKit
import Then
import UIKit

/// The grid cell: a thumbnail where one can be made, the icon otherwise.
final class BrowserGridCell: UICollectionViewCell {
    private let image = UIImageView()
    private let appBadge = UIImageView()
    private let label = UILabel()
    private var baseName = ""
    private var baseAccessibilityLabel = ""
    private var appliedTags: [FileTagValue] = []
    /// Identifies the load in flight, so a cell that was reused mid-read does
    /// not end up showing the previous file's thumbnail.
    private var token = UUID()
    private var thumbnailTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        appBadge.do {
            $0.contentMode = .scaleAspectFit
            $0.backgroundColor = .systemBackground
            $0.layer.cornerRadius = 6
            $0.clipsToBounds = true
        }
        image.addSubview(appBadge)
        image.isAccessibilityElement = false
        appBadge.isAccessibilityElement = false
        label.do {
            $0.font = .preferredFont(forTextStyle: .footnote)
            $0.adjustsFontForContentSizeCategory = true
            $0.textAlignment = .center
            $0.numberOfLines = 2
            $0.lineBreakMode = .byTruncatingMiddle
        }
        contentView.addSubview(image)
        contentView.addSubview(label)
        image.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(6)
            make.centerX.equalToSuperview()
            make.width.equalTo(64)
            make.height.equalTo(image.snp.width)
        }
        appBadge.snp.makeConstraints { make in
            make.width.equalTo(image).multipliedBy(0.55)
            make.height.equalTo(appBadge.snp.width)
            make.trailing.bottom.equalTo(image)
        }
        label.snp.makeConstraints { make in
            make.top.equalTo(image.snp.bottom).offset(FilaUI.Spacing.compact)
            make.leading.equalToSuperview().offset(2)
            make.trailing.equalToSuperview().offset(-2)
        }
        // One element: the tile is a picture and its name, and `configure`
        // writes the sentence. Without this the cell's own label is never
        // read — the name label under the icon is what VoiceOver stops on.
        isAccessibilityElement = true
        accessibilityTraits = .button
        contentView.layer.cornerRadius = 8
        contentView.clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("not supported")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailTask?.cancel()
        token = UUID()
    }

    deinit { thumbnailTask?.cancel() }

    override var isSelected: Bool {
        didSet {
            contentView.backgroundColor = isSelected ? .systemFill : nil
            // The fill is the only thing that says "picked" in the grid, and
            // a custom element gets no selected state from UIKit.
            accessibilityTraits = isSelected ? [.button, .selected] : [.button]
        }
    }

    func configure(node: FileNode, path: String, session: FileSession, decoration: FolderDecoration? = nil) {
        let presentation = node.kind == .directory ? decoration : nil
        configureDisplay(
            name: node.name, title: presentation?.name, detail: presentation?.detail, icon: FilePresentation.image(for: node),
            labelColor: presentation == nil ? .label : .systemBrown, dimmed: node.isHidden,
        )
        let isApplication = presentation != nil && URL(fileURLWithPath: node.name).pathExtension.lowercased() == "app"
        appBadge.isHidden = presentation == nil || isApplication

        let token = self.token
        if let presentation, let artwork = SystemCapabilities.applicationArtwork {
            // Same seam as the thumbnail: cached artwork now, the rest later,
            // and only onto the cell that is still showing this node.
            let target = isApplication ? image : appBadge
            if let cached = artwork.cachedIcon(for: presentation.applicationIdentifier) {
                target.image = cached
            } else {
                if !isApplication {
                    appBadge.image = artwork.placeholder
                }
                Task { [weak self] in
                    let icon = await artwork.icon(for: presentation.applicationIdentifier)
                    guard let self, self.token == token else { return }
                    target.image = icon
                }
            }
        }
        guard FilePresentation.canHavePicture(node) else { return }
        showThumbnail { await FilePresentation.picture(for: path, node: node, session: session) }
    }

    func configure(name: String, kind: FileKind, detail: String?, unavailable: Bool) {
        configureDisplay(
            name: name, title: nil, detail: detail, icon: FilePresentation.image(kind: kind, name: name),
            labelColor: unavailable ? .secondaryLabel : .label, dimmed: unavailable,
        )
        appBadge.isHidden = true
    }

    private func configureDisplay(name: String, title: String?, detail: String?, icon: UIImage?, labelColor: UIColor, dimmed: Bool) {
        thumbnailTask?.cancel()
        token = UUID()
        baseName = [title ?? name, detail].compactMap(\.self).map(FilePresentation.visibleName).joined(separator: "\n")
        appliedTags = []
        label.text = baseName
        label.textColor = labelColor
        baseAccessibilityLabel = [title ?? name, detail, title == nil ? nil : name].compactMap(\.self).joined(separator: ", ")
        accessibilityLabel = baseAccessibilityLabel
        image.showIcon(icon)
        image.alpha = dimmed ? 0.5 : 1
    }

    func showThumbnail(_ picture: @escaping () async -> FilePresentation.Picture?) {
        let token = self.token
        thumbnailTask = Task { [weak self] in
            guard let picture = await picture(), let self, self.token == token, !Task.isCancelled else { return }
            image.show(picture)
        }
    }

    static func layoutSection(for environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        let width = environment.container.effectiveContentSize.width
        let side = FileListLayout.margin(width: width, regularWidth: environment.traitCollection.horizontalSizeClass == .regular)
        let columns = max(2, Int(width / 112))
        let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1),
            heightDimension: .fractionalHeight(1),
        ))
        let height = 84 + UIFont.preferredFont(forTextStyle: .footnote).lineHeight * 2
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1),
                heightDimension: .absolute(height),
            ),
            subitem: item,
            count: columns,
        )
        group.interItemSpacing = .fixed(FilaUI.Spacing.small)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = FilaUI.Spacing.small
        section.contentInsets = .init(
            top: FilaUI.Spacing.small,
            leading: side,
            bottom: FilaUI.Spacing.small,
            trailing: side,
        )
        return section
    }

    func setFileTags(_ tags: [FileTagValue]) {
        guard tags != appliedTags else { return }
        appliedTags = tags
        accessibilityLabel = ([baseAccessibilityLabel] + tags.map(\.name)).joined(separator: ", ")
        if let photo = tagDotsImage(tags) {
            let attachment = NSTextAttachment()
            attachment.image = photo
            attachment.bounds = CGRect(x: 0, y: (label.font.capHeight - photo.size.height) / 2,
                                       width: photo.size.width, height: photo.size.height)
            let text = NSMutableAttributedString(attachment: attachment)
            text.append(NSAttributedString(string: " " + baseName))
            label.attributedText = text
        } else {
            label.text = baseName
        }
    }
}
