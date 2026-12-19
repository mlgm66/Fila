import FilaBackendUI
import FilaFormats
import FilaMedia
import FilaProtocol
import ImageIO
import SnapKit
import Then
import UIKit

/// 从已打开的描述符读取图片，负责缩放、动画和图像信息。
final class ImagePageViewController: UIViewController {
    /// Where this page sits in its gallery; zero without one.
    let index: Int
    let name: String
    /// Nil until the file has been looked up, and for good if the lookup failed.
    /// The screen's file menu acts on this, so it stays off until it is known.
    private(set) var details: FileDetails?
    private(set) var contentFormat: FileFormat?
    private(set) var metadata: [(String, String)] = []
    var catalogImage: CGImage? {
        guard !isFile, !metadata.isEmpty else { return nil }
        return imageView.image?.cgImage
    }

    var isFile: Bool {
        switch source {
        case .opened, .path: true
        case .rendered, .resource: false
        }
    }
    /// Once the page knows which file it shows, or that it cannot show one.
    var onSettled: ((ImagePageViewController) -> Void)?

    private enum Source {
        case opened(DescriptorFile)
        case path(String)
        case rendered(CGImage, size: CGSize)
        case resource(size: CGSize, load: @MainActor () async -> CGImage?)
    }

    private let source: Source
    private var loadTask: Task<Void, Never>?
    private var animation: RasterAnimation?
    private var animationTask: Task<Void, Never>?
    private var isVisible = false
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()

    convenience init(index: Int, details: FileDetails, file: DescriptorFile) {
        self.init(index: index, name: URL(fileURLWithPath: details.path).lastPathComponent, source: .opened(file))
        self.details = details
    }

    convenience init(index: Int, path: String) {
        self.init(index: index, name: URL(fileURLWithPath: path).lastPathComponent, source: .path(path))
    }

    convenience init(index: Int, name: String, size: CGSize, image: CGImage) {
        self.init(index: index, name: name, source: .rendered(image, size: size))
    }

    convenience init(index: Int, name: String, size: CGSize, load: @escaping @MainActor () async -> CGImage?) {
        self.init(index: index, name: name, source: .resource(size: size, load: load))
    }

    private init(index: Int, name: String, source: Source) {
        self.index = index
        self.name = name
        self.source = source
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        loadTask?.cancel()
        animationTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        scrollView.do {
            $0.delegate = self
            $0.minimumZoomScale = 1
            $0.maximumZoomScale = 12
            $0.showsHorizontalScrollIndicator = false
            $0.showsVerticalScrollIndicator = false
            $0.contentInsetAdjustmentBehavior = .never
        }

        imageView.do {
            $0.contentMode = .scaleAspectFit
            $0.frame = view.bounds
            $0.isUserInteractionEnabled = true
        }

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        imageView.addGestureRecognizer(doubleTap)

        scrollView.addSubview(imageView)
        view.addSubview(scrollView)
        scrollView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        load()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isVisible = true
        startAnimation()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isVisible = false
        animationTask?.cancel()
        animationTask = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard imageView.bounds.size != scrollView.bounds.size else { return }
        scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false)
        imageView.frame = CGRect(origin: .zero, size: scrollView.bounds.size)
        scrollView.contentSize = scrollView.bounds.size
    }

    /// A page swiped away comes back whole, the way Photos does it. Only a
    /// swipe: a tab switch or a pushed Properties page keeps the zoom.
    func resetZoom() {
        scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false)
    }

    private func load() {
        switch source {
        case let .rendered(image, size):
            show(image, size: size)
        case let .resource(size, load):
            loadTask = Task { [weak self] in
                defer { self?.loadTask = nil }
                let image = await load()
                guard let self, !Task.isCancelled else { return }
                if let image {
                    show(image, size: size)
                } else {
                    show(failure: ViewerFailure.readFailed(EINVAL))
                }
            }
        case let .opened(file):
            guard let details else { return }
            loadFile(at: details.path, opened: file)
        case let .path(path):
            loadFile(at: path)
        }
    }

    func prepare() async {
        loadViewIfNeeded()
        guard let loadTask else { return }
        await withTaskCancellationHandler {
            await loadTask.value
        } onCancel: {
            loadTask.cancel()
        }
    }

    func showThumbnailWhileLoading(_ image: UIImage) {
        loadViewIfNeeded()
        guard loadTask != nil, imageView.image == nil else { return }
        imageView.image = image
    }

    private func loadFile(at path: String, opened: DescriptorFile? = nil) {
        loadTask = Task { [weak self, details] in
            defer { self?.loadTask = nil }
            var found = details
            do {
                let file: DescriptorFile
                if let opened {
                    file = opened
                } else {
                    let session = FileSession.shared
                    found = try await session.perform(retryOnDisconnect: true) { try await $0.details(of: path) }
                    file = try await session.perform(retryOnDisconnect: true) {
                        try await DescriptorFile.open(path, link: $0)
                    }
                }
                guard let found else { return }
                let worker = Task.detached(priority: .userInitiated) {
                    try Self.decode(file, details: found)
                }
                let decoded = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard let self, !Task.isCancelled else { return }
                self.details = found
                contentFormat = decoded.format
                show(decoded.image, metadata: decoded.metadata, animation: decoded.animation)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.details = found
                show(failure: error)
            }
        }
    }

    private struct Decoded: Sendable {
        let image: CGImage
        let metadata: [(String, String)]
        let animation: RasterAnimation?
        let format: FileFormat
    }

    private nonisolated static func decode(
        _ file: DescriptorFile,
        details: FileDetails,
    ) throws -> Decoded {
        let data: Data
        do {
            defer { file.close() }
            try Task.checkCancellation()
            data = try file.readAll(limit: ViewerLimits.inMemoryDocumentByteCount)
        }
        try Task.checkCancellation()
        if let raster = try ImagePreview.decode(data: data) {
            let format = FileFormat.detect(head: data.prefix(FileFormat.detectionByteCount), name: "")
            return Decoded(image: raster, metadata: describe(data, details: details), animation: RasterAnimation(data: data), format: format)
        }
        let unsupported = ViewerFailure.unsupportedContent(
            String(localized: "This image format is not supported. Open it as Hex to see its contents."),
        )
        guard SVGImageRenderer.matches(name: details.path) else { throw unsupported }
        let limit = SVGImageRenderer.maximumByteCount
        guard data.count <= limit else {
            throw FormatFailure.tooLarge(byteCount: Int64(data.count), limit: limit)
        }
        guard let result = try SVGImageRenderer.render(data) else { throw unsupported }
        return Decoded(
            image: result.image,
            metadata: [
                (String(localized: "Dimensions"), "\(Int(result.size.width)) × \(Int(result.size.height))"),
                (String(localized: "Type"), "public.svg-image"),
            ],
            animation: nil,
            format: .text,
        )
    }

    private func show(_ image: CGImage, metadata: [(String, String)], animation: RasterAnimation? = nil) {
        imageView.image = UIImage(cgImage: image)
        // Without a label the whole screen is one unnamed image. The file
        // name is what the title bar already says this is.
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = name
        imageView.accessibilityTraits = .image
        self.metadata = metadata
        self.animation = animation
        startAnimation()
        onSettled?(self)
    }

    private func show(_ image: CGImage, size: CGSize) {
        show(image, metadata: [
            (String(localized: "Name"), name),
            (String(localized: "Dimensions"), "\(Int(size.width)) × \(Int(size.height))"),
        ])
    }

    private func startAnimation() {
        guard isVisible, let animation, animationTask == nil else { return }
        animationTask = Task { [weak imageView] in
            var remainingPlays = animation.playCount
            while remainingPlays != 0 {
                for index in 0 ..< animation.frameCount {
                    guard let frame = await animation.frame(at: index),
                          !Task.isCancelled, let imageView
                    else { return }
                    imageView.image = UIImage(cgImage: frame.image)
                    do { try await Task.sleep(nanoseconds: frame.durationNanoseconds) } catch { return }
                }
                remainingPlays = remainingPlays.map { $0 - 1 }
            }
        }
    }

    private func show(failure: Error) {
        imageView.image = nil
        showCenteredFailure(failure)
        onSettled?(self)
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        if scrollView.zoomScale > scrollView.minimumZoomScale {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let size = CGSize(width: scrollView.bounds.width / 4, height: scrollView.bounds.height / 4)
            scrollView.zoom(
                to: CGRect(
                    origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2),
                    size: size,
                ),
                animated: true,
            )
        }
    }

    /// Pixel dimensions first, because that is what someone opening an asset in
    /// a bundle actually came for. The EXIF selection is the shooting settings
    /// and the timestamp; the full dictionary is dozens of keys, most of them
    /// vendor noise.
    private nonisolated static func describe(_ data: Data, details: FileDetails) -> [(String, String)] {
        var rows: [(String, String)] = []
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return rows }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]

        if let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int
        {
            rows.append((String(localized: "Dimensions"), "\(width) × \(height)"))
        }

        if let type = CGImageSourceGetType(source) {
            rows.append((String(localized: "Type"), type as String))
        }
        if let depth = properties[kCGImagePropertyDepth] as? Int {
            rows.append((String(localized: "Bit Depth"), String(depth)))
        }
        if let model = properties[kCGImagePropertyColorModel] as? String {
            rows.append((String(localized: "Color Model"), model))
        }
        if let profile = properties[kCGImagePropertyProfileName] as? String {
            rows.append((String(localized: "Color Profile"), profile))
        }
        if CGImageSourceGetCount(source) > 1 {
            rows.append((String(localized: "Frames"), String(CGImageSourceGetCount(source))))
        }
        rows.append((
            String(localized: "File Size"),
            FilePresentation.byteLabel(details.node.size),
        ))

        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            let interesting: [(CFString, String)] = [
                (kCGImagePropertyExifDateTimeOriginal, String(localized: "Taken")),
                (kCGImagePropertyExifLensModel, String(localized: "Lens")),
                (kCGImagePropertyExifFNumber, String(localized: "Aperture")),
                (kCGImagePropertyExifExposureTime, String(localized: "Exposure")),
                (kCGImagePropertyExifFocalLength, String(localized: "Focal Length")),
            ]
            for (key, label) in interesting {
                if let value = exif[key] {
                    rows.append((label, "\(value)"))
                }
            }
            if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Any])?.first {
                rows.append((String(localized: "ISO"), "\(iso)"))
            }
        }
        if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            if let make = tiff[kCGImagePropertyTIFFMake] {
                rows.append((String(localized: "Camera Make"), "\(make)"))
            }
            if let model = tiff[kCGImagePropertyTIFFModel] {
                rows.append((String(localized: "Camera Model"), "\(model)"))
            }
        }
        // The coordinates themselves are not shown: this is a file manager, and
        // the answer someone needs before sharing a file is whether they are in
        // there at all.
        if properties[kCGImagePropertyGPSDictionary] != nil {
            rows.append((String(localized: "Location"), String(localized: "Present in this file")))
        }
        return rows
    }
}

extension ImagePageViewController: UIScrollViewDelegate {
    func viewForZooming(in _: UIScrollView) -> UIView? {
        imageView
    }
}
