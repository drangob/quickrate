import CoreGraphics
import XCTest
@testable import QuickRateCore

final class EmbeddedThumbnailTests: XCTestCase {
    /// A 2×1 image: red on the left, blue on the right.
    private func redBlue() -> CGImage {
        let context = CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        return context.makeImage()!
    }

    /// Colour names of the pixels, top row first.
    private func pixels(_ image: CGImage) -> [String] {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return (0..<(image.width * image.height)).map { bytes[$0 * 4] > 128 ? "red" : "blue" }
    }

    func testOrientationSix() throws {
        // Rotate 90° clockwise to display: the stored left column becomes the top.
        let image = try XCTUnwrap(EmbeddedThumbnail.oriented(redBlue(), 6))
        XCTAssertEqual([image.width, image.height], [1, 2])
        XCTAssertEqual(pixels(image), ["red", "blue"])
    }

    func testOrientationEight() throws {
        // Rotate 90° anticlockwise to display: the stored left column becomes the bottom.
        let image = try XCTUnwrap(EmbeddedThumbnail.oriented(redBlue(), 8))
        XCTAssertEqual([image.width, image.height], [1, 2])
        XCTAssertEqual(pixels(image), ["blue", "red"])
    }

    func testOrientationThreeAndUpright() throws {
        XCTAssertEqual(pixels(try XCTUnwrap(EmbeddedThumbnail.oriented(redBlue(), 3))), ["blue", "red"])
        XCTAssertEqual(pixels(try XCTUnwrap(EmbeddedThumbnail.oriented(redBlue(), 1))), ["red", "blue"])
    }

    func testCropRemovesLetterbox() throws {
        let context = CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cropped = try XCTUnwrap(EmbeddedThumbnail.crop(context.makeImage()!, toAspectRatio: 1.5))
        XCTAssertEqual([cropped.width, cropped.height], [640, 427])
        XCTAssertNil(EmbeddedThumbnail.crop(cropped, toAspectRatio: 1.5), "already the right shape")
    }
}
