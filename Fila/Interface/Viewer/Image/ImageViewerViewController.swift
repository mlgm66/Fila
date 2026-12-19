import FilaBackendUI
import FilaProtocol
import SnapKit
import UIKit

/// The image viewer: one zoomable page, or — opened from a folder holding
/// more than one image — a horizontal pager through them.
///
/// A zoomed page pans to its edge before the pager takes the swipe, which is
/// what nesting a zooming scroll view inside a scrolling page controller does
/// by itself. Only the page on screen and its two neighbours are kept, so a
/// folder of photos costs three rasters, not all of them.
final class ImageViewerViewController: TabContentViewController {
    private let overview: ImageOverview?
    private var pageCount: Int { overview?.count ?? 1 }
    private let makePage: ((Int) -> ImagePageViewController)?
    private let positionLabel = UILabel()
    private var isPaging = false
    private var opensOverviewAfterPaging = false
    /// Built only for a gallery. A lone image is hosted directly: a pager with
    /// nothing to page to still owns a horizontal scroll view, and that would
    /// take the full-width swipe back out of the navigation controller.
    private lazy var pages = UIPageViewController(
        transitionStyle: .scroll,
        navigationOrientation: .horizontal,
        options: [.interPageSpacing: FilaUI.Spacing.large],
    )
    private var current: ImagePageViewController
    /// The pages already made, by gallery index. The pager asks for a
    /// neighbour again whenever a swipe starts, and an abandoned swipe must
    /// not read and decode the same file twice.
    private var made: [Int: ImagePageViewController] = [:]

    private var container: ViewerContainerViewController? {
        parent as? ViewerContainerViewController
    }

    func catalogTitleMenu(actions: FileActions, path: String) -> [UIMenuElement] {
        let page = current
        return actions.imageTitleMenuElements(name: page.name, image: page.catalogImage, index: page.index, catalogPath: path) { [weak self] in
            self?.showMetadata(title: String(localized: "Properties"), rows: page.metadata)
        }
    }

    private lazy var infoAction = UIAction(
        title: String(localized: "Image Info"),
        image: UIImage(systemName: "info.circle"),
    ) { [weak self] _ in
        guard let self else { return }
        showMetadata(title: String(localized: "Image Info"), rows: current.metadata)
    }

    private lazy var overviewButton: UIBarButtonItem = {
        let item = UIBarButtonItem(
            image: UIImage(systemName: "square.grid.2x2"),
            primaryAction: UIAction { [weak self] _ in self?.showOverview() },
        )
        item.accessibilityLabel = String(localized: "Image Overview")
        return item
    }()

    convenience init(details: FileDetails, file: DescriptorFile, gallery: ImageGallery?) {
        let current = ImagePageViewController(index: gallery?.index ?? 0, details: details, file: file)
        let overview = gallery.map { gallery in
            ImageOverview(
                title: (gallery.directory as NSString).lastPathComponent,
                count: gallery.entries.count,
                showsDimensions: false,
            ) { index in
                let node = gallery.entries[index]
                return ImageOverview.Item(
                    name: FilePresentation.visibleName(node.name), size: nil, fileIcon: FilePresentation.icon(for: node),
                )
            } thumbnail: { index in
                await gallery.thumbnail(at: index)
            }
        }
        let makePage = gallery.map { gallery in
            { (index: Int) in ImagePageViewController(index: index, path: gallery.path(at: index)) }
        }
        self.init(current: current, overview: overview, makePage: makePage)
    }

    init(current: ImagePageViewController, overview: ImageOverview?, makePage: ((Int) -> ImagePageViewController)?) {
        self.current = current
        self.overview = overview
        self.makePage = makePage
        made[current.index] = current
        super.init(nibName: nil, bundle: nil)
        title = current.name
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func prepare() async {
        await current.prepare()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let host: UIViewController
        if pageCount > 1 {
            pages.dataSource = self
            pages.delegate = self
            host = pages
        } else {
            host = current
        }
        addChild(host)
        view.addSubview(host.view)
        host.view.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.top.bottom.equalTo(view.safeAreaLayoutGuide)
        }
        host.didMove(toParent: self)
        current.loadViewIfNeeded()
        if pageCount > 1 {
            pages.setViewControllers([current], direction: .forward, animated: false)
            trailingNavigationItems = [overviewButton]
            installPositionLabel()
            updatePosition()
        }

        if let container {
            container.childMenuElements = [infoAction]
            container.refreshBarItems()
        }
    }

    private func page(at index: Int) -> ImagePageViewController? {
        guard let makePage, (0 ..< pageCount).contains(index) else { return nil }
        if let page = made[index] {
            return page
        }
        let page = makePage(index)
        page.onSettled = { [weak self] page in
            guard let self, page === current else { return }
            follow(page)
        }
        made[index] = page
        return page
    }

    /// 标题和文件菜单跟随当前图片。只保留当前页与相邻页。
    private func follow(_ page: ImagePageViewController) {
        current = page
        made = made.filter { abs($0.key - page.index) <= 1 }
        updatePosition()
        if page.isFile {
            title = page.name
            container?.follow(page.details, galleryIndex: page.index, contentFormat: page.contentFormat)
        } else if title != page.name {
            title = page.name
            container?.refreshBarItems()
        }
    }

    private func showOverview() {
        guard let overview, overview.count > 1 else { return }
        let presenter = (container as UIViewController?) ?? self
        guard presenter.viewIfLoaded?.window != nil,
              (presenter.navigationController?.topViewController ?? presenter) === presenter,
              presenter.presentedViewController == nil else { return }
        if isPaging {
            opensOverviewAfterPaging = true
            return
        }
        let controller = ImageOverviewViewController(source: overview, current: current.index) { [weak self] index, thumbnail in
            self?.selectPage(at: index, thumbnail: thumbnail)
        }
        presenter.presentAsSheet(controller)
    }

    private func selectPage(at index: Int, thumbnail: UIImage?) {
        guard index != current.index, let target = page(at: index) else { return }
        let direction: UIPageViewController.NavigationDirection = index > current.index ? .forward : .reverse
        if let thumbnail { target.showThumbnailWhileLoading(thumbnail) }
        current.resetZoom()
        pages.setViewControllers([target], direction: direction, animated: false)
        follow(target)
    }

    private func installPositionLabel() {
        let pill = UIView()
        pill.backgroundColor = .systemBackground
        pill.layer.cornerRadius = 8
        pill.isUserInteractionEnabled = false
        positionLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
        )
        positionLabel.adjustsFontForContentSizeCategory = true
        positionLabel.textColor = .secondaryLabel
        positionLabel.lineBreakMode = .byTruncatingTail
        pill.addSubview(positionLabel)
        view.addSubview(pill)
        pill.snp.makeConstraints { make in
            make.centerX.equalTo(view.safeAreaLayoutGuide)
            make.bottom.equalTo(view.safeAreaLayoutGuide).inset(9)
            make.leading.greaterThanOrEqualTo(view.safeAreaLayoutGuide).inset(10)
            make.trailing.lessThanOrEqualTo(view.safeAreaLayoutGuide).inset(10)
        }
        positionLabel.snp.makeConstraints { $0.edges.equalToSuperview().inset(UIEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)) }
    }

    private func updatePosition() {
        guard let overview, overview.count > 1 else { return }
        let index = current.index + 1
        let count = "\(index.formatted()) / \(overview.count.formatted())"
        let spoken = String(localized: "\(index) of \(overview.count)")
        if let dimensions = overview.item(current.index).dimensions {
            positionLabel.text = "\(dimensions) · \(count)"
            positionLabel.accessibilityLabel = "\(dimensions), \(spoken)"
        } else {
            positionLabel.text = count
            positionLabel.accessibilityLabel = spoken
        }
    }

    private func showMetadata(title: String, rows: [(String, String)]) {
        let controller = KeyValueListViewController(title: title, rows: rows)
        presentAsSheet(UINavigationController(rootViewController: controller))
    }
}

extension ImageViewerViewController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    func pageViewController(_: UIPageViewController, willTransitionTo _: [UIViewController]) {
        isPaging = true
    }

    func pageViewController(
        _: UIPageViewController,
        viewControllerBefore viewController: UIViewController,
    ) -> UIViewController? {
        (viewController as? ImagePageViewController).flatMap { page(at: $0.index - 1) }
    }

    func pageViewController(
        _: UIPageViewController,
        viewControllerAfter viewController: UIViewController,
    ) -> UIViewController? {
        (viewController as? ImagePageViewController).flatMap { page(at: $0.index + 1) }
    }

    func pageViewController(
        _: UIPageViewController,
        didFinishAnimating _: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool,
    ) {
        isPaging = false
        if completed, let page = pages.viewControllers?.first as? ImagePageViewController, page !== current {
            for previous in previousViewControllers {
                (previous as? ImagePageViewController)?.resetZoom()
            }
            follow(page)
        }
        if opensOverviewAfterPaging {
            opensOverviewAfterPaging = false
            showOverview()
        }
    }
}
