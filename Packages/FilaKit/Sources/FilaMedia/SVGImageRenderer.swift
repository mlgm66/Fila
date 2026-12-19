import CoreGraphics
import Foundation
import SwiftDraw

public enum SVGImageRenderer {
    public static let maximumByteCount: Int64 = 4 * 1024 * 1024
    private static let maximumRasterSize = 2048

    public static func matches(name: String) -> Bool {
        (name as NSString).pathExtension.caseInsensitiveCompare("svg") == .orderedSame
    }

    static func read(descriptor: Int32, byteCount: Int64) throws -> Data? {
        guard byteCount > 0, byteCount <= maximumByteCount else { return nil }
        let count = Int(byteCount)
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
            guard let start = buffer.baseAddress else { throw POSIXError(.EIO) }
            var offset = 0
            while offset < count {
                try Task.checkCancellation()
                let read = pread(descriptor, start + offset, count - offset, off_t(offset))
                if read < 0, errno == EINTR { continue }
                guard read >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                guard read > 0 else { throw POSIXError(.EIO) }
                offset += read
            }
        }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard status.st_size == byteCount else { throw POSIXError(.EIO) }
        return data
    }

    public static func render(_ data: Data, maxPixelSize: Int = 2048) throws -> (image: CGImage, size: CGSize)? {
        guard (1 ... maximumRasterSize).contains(maxPixelSize),
              let svg = try load(data)
        else { return nil }
        let size = svg.size
        let scale = CGFloat(maxPixelSize) / max(size.width, size.height)
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(svg, in: CGRect(x: 0, y: 0, width: width, height: height))
        try Task.checkCancellation()
        return context.makeImage().map { ($0, size) }
    }

    static func dimensions(_ data: Data) throws -> CGSize? {
        try load(data)?.size
    }

    private static func load(_ data: Data) throws -> SVG? {
        guard !data.isEmpty, data.count <= maximumByteCount else { return nil }
        try Task.checkCancellation()
        guard let svg = SVG(data: data, options: .disableFilters),
              svg.size.width > 0, svg.size.height > 0,
              svg.size.width < CGFloat(Int.max), svg.size.height < CGFloat(Int.max)
        else { return nil }
        return svg
    }
}
