import SnapKit
import Then
import UIKit

extension UICollectionViewDelegate where Self: UIViewController {
    func makeInsetGroupedList(bottomInset: CGFloat = 0) -> UICollectionView {
        let configuration = UICollectionLayoutListConfiguration(appearance: .insetGrouped).with {
            $0.headerMode = .supplementary
            $0.footerMode = .supplementary
        }
        let layout = UICollectionViewCompositionalLayout.list(using: configuration)
        let collection = UICollectionView(frame: .zero, collectionViewLayout: layout).then {
            $0.delegate = self
            $0.contentInset.bottom = bottomInset
        }
        view.addSubview(collection)
        collection.snp.makeConstraints { $0.edges.equalToSuperview() }
        return collection
    }
}

extension UICollectionViewDiffableDataSource {
    @MainActor
    func installGroupedHeadersAndFooters(
        header: @escaping @MainActor (SectionIdentifierType) -> String?,
        footer: @escaping @MainActor (SectionIdentifierType, inout UIListContentConfiguration) -> Void,
    ) {
        let headerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader,
        ) { [weak self] view, _, indexPath in
            var content = UIListContentConfiguration.groupedHeader()
            if let section = self?.sectionIdentifier(for: indexPath.section) {
                content.text = header(section)
            }
            view.contentConfiguration = content
            view.accessibilityTraits = content.text == nil ? [] : .header
        }
        let footerRegistration = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionFooter,
        ) { [weak self] view, _, indexPath in
            var content = UIListContentConfiguration.groupedFooter()
            if let section = self?.sectionIdentifier(for: indexPath.section) {
                footer(section, &content)
            }
            view.contentConfiguration = content
        }
        supplementaryViewProvider = { collection, kind, indexPath in
            let registration = kind == UICollectionView.elementKindSectionHeader ? headerRegistration : footerRegistration
            return collection.dequeueConfiguredReusableSupplementary(using: registration, for: indexPath)
        }
    }
}

extension UISwitch {
    static func filaToggle(
        isOn: Bool,
        isEnabled: Bool = true,
        label: String?,
        onChange: @escaping @MainActor (Bool) -> Void,
    ) -> UISwitch {
        UISwitch().then {
            $0.isOn = isOn
            $0.isEnabled = isEnabled
            $0.accessibilityLabel = label
            $0.addAction(UIAction { action in
                guard let toggle = action.sender as? UISwitch else { return }
                onChange(toggle.isOn)
            }, for: .valueChanged)
        }
    }
}
