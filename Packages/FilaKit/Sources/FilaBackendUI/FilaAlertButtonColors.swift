#if canImport(UIKit)
    import UIKit

    public enum FilaAlertButtonRole {
        case cancel, normal, destructive

        @MainActor
        public var colors: (text: UIColor, fill: UIColor) {
            switch self {
            case .cancel:
                (Self.cancelText, Self.cancelFill)
            case .normal:
                (.white, Self.actionFill)
            case .destructive:
                (.white, Self.destructiveFill)
            }
        }

        private static let cancelText = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.44, green: 0.72, blue: 1, alpha: 1)
                : UIColor(named: "AccentColor", in: .main, compatibleWith: traits) ?? .systemBlue
        }
        private static let cancelFill = UIColor { UIColor(white: $0.userInterfaceStyle == .dark ? 0.23 : 0.92, alpha: 1) }
        private static let actionFill = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.05, green: 0.38, blue: 0.67, alpha: 1)
                : UIColor(red: 0, green: 0.329, blue: 0.575, alpha: 1)
        }
        private static let destructiveFill = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.68, green: 0.20, blue: 0.23, alpha: 1)
                : UIColor(red: 0.69, green: 0.16, blue: 0.19, alpha: 1)
        }
    }

    public extension UIViewController {
        /// 只为标准弹窗的文字操作填色，保留输入框自带的粘贴与清除控件。
        func withFilledAlertButtons() -> Self {
            var actions: [(UIView, UILabel)] = []
            func collect(from view: UIView) {
                if view.accessibilityTraits.contains(.button), view.superview is UIStackView,
                   let label = view.subviews.compactMap({ $0 as? UILabel }).first {
                    actions.append((view, label))
                } else {
                    for child in view.subviews { collect(from: child) }
                }
            }
            for child in children { collect(from: child.view) }
            let cancelIndex = actions.count > 2 ? actions.count - 1 : 0
            for (index, action) in actions.enumerated() {
                let (view, label) = action
                let role: FilaAlertButtonRole = actions.count > 1 && index == cancelIndex ? .cancel : .normal
                let colors = role.colors
                view.backgroundColor = colors.fill
                view.layer.borderWidth = 0
                label.textColor = colors.text
            }
            return self
        }
    }
#endif
