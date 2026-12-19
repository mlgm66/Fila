import CoreGraphics
import Foundation
import ImageIO

public actor RasterAnimation {
    public struct Frame: Sendable {
        public let image: CGImage
        public let durationNanoseconds: UInt64
    }

    public nonisolated let frameCount: Int
    public nonisolated let playCount: Int?
    private let source: CGImageSource
    private let metadata: Metadata

    private enum Metadata {
        case gif
        case png

        var dictionary: CFString {
            switch self {
            case .gif: kCGImagePropertyGIFDictionary
            case .png: kCGImagePropertyPNGDictionary
            }
        }

        var loopCount: CFString { self == .gif ? kCGImagePropertyGIFLoopCount : kCGImagePropertyAPNGLoopCount }
        var delay: CFString { self == .gif ? kCGImagePropertyGIFDelayTime : kCGImagePropertyAPNGDelayTime }
        var unclampedDelay: CFString {
            self == .gif ? kCGImagePropertyGIFUnclampedDelayTime : kCGImagePropertyAPNGUnclampedDelayTime
        }
    }

    public init?(data: Data) {
        if data.starts(with: "GIF8".utf8) {
            metadata = .gif
        } else if data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) {
            metadata = .png
        } else {
            return nil
        }
        guard let source = CGImageSourceCreateWithData(
                  data as CFData,
                  [kCGImageSourceShouldCache: false] as CFDictionary,
              ),
              ImagePreview.hasSupportedDimensions(source)
        else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return nil }
        frameCount = count
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let animation = properties?[metadata.dictionary] as? [CFString: Any]
        if let repetitions = animation?[metadata.loopCount] as? Int, repetitions >= 0 {
            playCount = repetitions == 0 ? nil : min(repetitions, Int.max - 1) + (metadata == .gif ? 1 : 0)
        } else {
            playCount = 1
        }
        self.source = source
    }

    public func frame(at index: Int) -> Frame? {
        guard !Task.isCancelled, (0 ..< frameCount).contains(index),
              let image = try? ImagePreview.decode(source, at: index)
        else { return nil }
        CGImageSourceRemoveCacheAtIndex(source, index)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let animation = properties?[metadata.dictionary] as? [CFString: Any]
        let delay = (animation?[metadata.unclampedDelay] as? Double)
            ?? (animation?[metadata.delay] as? Double) ?? 0.1
        let seconds = delay.isFinite && delay >= 0.02 ? min(delay, 655.35) : 0.1
        return Frame(image: image, durationNanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
