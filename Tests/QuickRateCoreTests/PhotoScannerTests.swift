import XCTest
@testable import QuickRateCore

final class PhotoScannerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("DCIM/101_FUJI")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["DSCF0010.JPG", "DSCF0010.RAF", "DSCF0002.JPG", "DSCF0003.RAF", "._DSCF0003.RAF", "DSCF0004.MOV"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testPairsSidecarsSkipsHiddenAndSortsNaturally() {
        let photos = PhotoScanner.scan(root)

        XCTAssertEqual(photos.map(\.name), ["DSCF0002", "DSCF0003", "DSCF0010"])
        XCTAssertEqual(photos[0].files.map(\.pathExtension), ["JPG"])
        XCTAssertEqual(photos[1].files.map(\.pathExtension), ["RAF"])
        XCTAssertEqual(photos[2].files.map(\.pathExtension), ["JPG", "RAF"])
        XCTAssertEqual(photos[2].displayURL.pathExtension, "JPG")
        XCTAssertTrue(photos.allSatisfy { $0.date != nil })
    }

    func testDetectsCardByDCIMFolder() {
        XCTAssertTrue(PhotoScanner.isCard(root))
        XCTAssertFalse(PhotoScanner.isCard(root.appendingPathComponent("DCIM")))
    }
}
