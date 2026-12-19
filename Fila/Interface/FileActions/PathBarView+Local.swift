import FilaBackendUI
import UIKit

extension PathBarView {
    /// 保存位置选择器的面包屑从本地后端的根目录开始。
    @MainActor
    static func localCrumbs(for path: String) -> [Crumb] {
        let local = FileSession.shared.local
        let folder = FilePresentation.image(for: .artwork("folder"))
        var crumbs = [Crumb(title: "@" + UIDevice.current.name, target: "/", icon: folder)]
        var prefix = ""
        if local.rootPath != "/" {
            let roots = [local.rootPath, URL(fileURLWithPath: local.rootPath).resolvingSymlinksInPath().path]
            if let root = roots.first(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                crumbs = [Crumb(title: local.root.displayName, target: root, icon: folder)]
                prefix = root
            }
        }
        for component in path.dropFirst(prefix.count).split(separator: "/").map(String.init) {
            prefix += "/" + component
            crumbs.append(Crumb(title: FilePresentation.visibleName(component), target: prefix, icon: folder))
        }
        return crumbs
    }
}
