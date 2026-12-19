import Then
import UIKit

@MainActor
enum TabActionBar {
    enum Action: String, CaseIterable {
        case search
        case recents
        case favorites
        case settings
        case tabs

        var title: String {
            switch self {
            case .search: String(localized: "Search")
            case .recents: String(localized: "Recents")
            case .favorites: String(localized: "Favorites")
            case .settings: String(localized: "Settings")
            case .tabs: String(localized: "Tabs")
            }
        }

        @MainActor
        func makeItem(perform: @escaping @MainActor (Action) -> Void) -> UIBarButtonItem {
            let primaryAction = UIAction { _ in perform(self) }
            let item: UIBarButtonItem
            switch self {
            case .search:
                item = UIBarButtonItem(systemItem: .search, primaryAction: primaryAction)
            case .recents:
                item = UIBarButtonItem(image: UIImage(systemName: "clock"), primaryAction: primaryAction)
            case .favorites:
                item = UIBarButtonItem(image: UIImage(systemName: "star"), primaryAction: primaryAction)
            case .settings:
                item = UIBarButtonItem(image: UIImage(systemName: "gearshape"), primaryAction: primaryAction)
            case .tabs:
                item = UIBarButtonItem(image: UIImage(systemName: "square.on.square"), primaryAction: primaryAction)
            }
            return item.then {
                $0.title = title
                $0.accessibilityLabel = title
                $0.accessibilityIdentifier = "fila.\(rawValue)"
                if #available(iOS 26.0, *) {
                    $0.identifier = rawValue
                    $0.sharesBackground = false
                }
            }
        }
    }

    static func items(perform: @escaping @MainActor (Action) -> Void) -> [UIBarButtonItem] {
        Action.allCases.enumerated().flatMap { index, action in
            let item = action.makeItem(perform: perform)
            return index == 0 ? [item] : [.flexibleSpace(), item]
        }
    }
}
