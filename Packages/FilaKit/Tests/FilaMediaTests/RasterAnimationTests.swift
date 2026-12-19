import CoreGraphics
@testable import FilaMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

struct RasterAnimationTests {
    @Test(arguments: [false, true])
    func `Frame reads preserve image, timing and finite loop counts`(isPNG: Bool) async throws {
        let type = isPNG ? UTType.png : .gif
        let dictionary = isPNG ? kCGImagePropertyPNGDictionary : kCGImagePropertyGIFDictionary
        let loopKey = isPNG ? kCGImagePropertyAPNGLoopCount : kCGImagePropertyGIFLoopCount
        let delayKey = isPNG ? kCGImagePropertyAPNGDelayTime : kCGImagePropertyGIFDelayTime
        let data = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 2, nil))
        CGImageDestinationSetProperties(writer, [
            dictionary: [loopKey: 2],
        ] as CFDictionary)
        for (red, delay) in [(true, 0.12), (false, 0.3)] {
            let context = try #require(CGContext(
                data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
            ))
            context.setFillColor(red: red ? 1 : 0, green: 0, blue: red ? 0 : 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            CGImageDestinationAddImage(writer, try #require(context.makeImage()), [
                dictionary: [delayKey: delay],
            ] as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(writer))

        let animation = try #require(RasterAnimation(data: data as Data))
        #expect(animation.frameCount == 2)
        #expect(animation.playCount == (isPNG ? 2 : 3))
        let first = try #require(await animation.frame(at: 0))
        let second = try #require(await animation.frame(at: 1))
        #expect((119_999_000 ... 120_001_000).contains(first.durationNanoseconds))
        #expect((299_999_000 ... 300_001_000).contains(second.durationNanoseconds))
        let firstPixels = try #require(first.image.dataProvider?.data) as Data
        let secondPixels = try #require(second.image.dataProvider?.data) as Data
        #expect(firstPixels != secondPixels)
        #expect(await animation.frame(at: 2) == nil)
    }
}
