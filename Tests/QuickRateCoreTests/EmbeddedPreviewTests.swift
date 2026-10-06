import XCTest
@testable import QuickRateCore

final class EmbeddedPreviewTests: XCTestCase {
    private func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let length = payload.count + 2
        return [0xFF, marker, UInt8(length >> 8), UInt8(length & 0xFF)] + payload
    }

    private func fpxrStream(_ data: [UInt8]) -> [UInt8] {
        Array("FPXR\0".utf8) + [0x00, 0x02, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00] + data
    }

    func testReassemblesPreviewSplitAcrossSegments() {
        let preview: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03, 0xFF, 0xD9]
        let contentsList: [UInt8] = Array("FPXR\0".utf8) + [0x00, 0x01, 0x00]
        let firstPart: [UInt8] = [0xAA, 0xBB] + Array(preview[0..<5])
        var head: [UInt8] = [0xFF, 0xD8]
        head += segment(0xE1, Array("Exif\0\0".utf8))
        head += segment(0xE2, contentsList)
        head += segment(0xE2, fpxrStream(firstPart))
        head += segment(0xE2, fpxrStream(Array(preview[5...])))
        head += [0xFF, 0xDA, 0x00, 0x02]
        XCTAssertEqual(EmbeddedPreview.flashPixJPEG(in: head), Data(preview))
    }

    func testReturnsNilWithoutPreviewOrWhenTruncated() {
        let plain: [UInt8] = [0xFF, 0xD8] + segment(0xE1, Array("Exif\0\0".utf8)) + [0xFF, 0xDA, 0x00, 0x02]
        XCTAssertNil(EmbeddedPreview.flashPixJPEG(in: plain))

        let full: [UInt8] = [0xFF, 0xD8] + segment(0xE2, fpxrStream([0xFF, 0xD8, 0xFF, 0x00, 0xFF, 0xD9]))
        XCTAssertNil(EmbeddedPreview.flashPixJPEG(in: Array(full.dropLast(3))))
        XCTAssertNil(EmbeddedPreview.flashPixJPEG(in: Array("not a jpeg".utf8)))
    }
}
