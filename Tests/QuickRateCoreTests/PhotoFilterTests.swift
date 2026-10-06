import XCTest
@testable import QuickRateCore

final class PhotoFilterTests: XCTestCase {
    private let red = FinderTag.named("red")
    private let green = FinderTag.named("green")
    private let pair = Photo(id: "a", name: "DSCF0001", jpeg: URL(fileURLWithPath: "/a.JPG"), raw: URL(fileURLWithPath: "/a.RAF"))!
    private let jpegOnly = Photo(id: "b", name: "DSCF0002", jpeg: URL(fileURLWithPath: "/b.JPG"), raw: nil)!
    private let rawOnly = Photo(id: "c", name: "DSCF0003", jpeg: nil, raw: URL(fileURLWithPath: "/c.RAF"))!

    private func metadata(_ rating: Int?, _ tags: [FinderTag] = []) -> PhotoMetadata {
        PhotoMetadata(rating: rating, tags: tags)
    }

    func testEmptyFilterMatchesEverythingEvenBeforeMetadataLoads() {
        XCTAssertTrue(PhotoFilter().matches(pair, nil))
        XCTAssertFalse(PhotoFilter().needsMetadata)
    }

    func testRatingRules() {
        XCTAssertTrue(PhotoFilter(rating: .atLeast(3)).matches(pair, metadata(4)))
        XCTAssertFalse(PhotoFilter(rating: .atLeast(3)).matches(pair, metadata(2)))
        XCTAssertTrue(PhotoFilter(rating: .exactly(3)).matches(pair, metadata(3)))
        XCTAssertFalse(PhotoFilter(rating: .exactly(3)).matches(pair, metadata(4)))
        XCTAssertTrue(PhotoFilter(rating: .atMost(2)).matches(pair, metadata(0)))
        XCTAssertTrue(PhotoFilter(rating: .unrated).matches(pair, metadata(nil)))
        XCTAssertTrue(PhotoFilter(rating: .unrated).matches(pair, metadata(-1)))
        XCTAssertFalse(PhotoFilter(rating: .atLeast(1)).matches(pair, nil), "unknown metadata can't satisfy a rating rule")
    }

    func testTagRules() {
        let both = metadata(0, [red, green])
        let justRed = metadata(0, [FinderTag(name: "RED", color: .red)])
        XCTAssertTrue(PhotoFilter(tags: [red, green], tagMatch: .any).matches(pair, justRed))
        XCTAssertFalse(PhotoFilter(tags: [red, green], tagMatch: .all).matches(pair, justRed))
        XCTAssertTrue(PhotoFilter(tags: [red, green], tagMatch: .all).matches(pair, both))
        XCTAssertFalse(PhotoFilter(tags: [red]).matches(pair, metadata(5)))
    }

    func testKindAndName() {
        XCTAssertTrue(PhotoFilter(kind: .withRaw).matches(rawOnly, nil))
        XCTAssertFalse(PhotoFilter(kind: .withRaw).matches(jpegOnly, nil))
        XCTAssertTrue(PhotoFilter(kind: .jpegOnly).matches(jpegOnly, nil))
        XCTAssertFalse(PhotoFilter(kind: .jpegOnly).matches(pair, nil))
        XCTAssertTrue(PhotoFilter(kind: .rawOnly).matches(rawOnly, nil))
        XCTAssertTrue(PhotoFilter(name: "0002").matches(jpegOnly, nil))
        XCTAssertFalse(PhotoFilter(name: "0002").matches(pair, nil))
    }

    func testParsesCommandWords() {
        XCTAssertEqual(PhotoFilter.parse(["3"]), PhotoFilter(rating: .exactly(3)))
        XCTAssertEqual(PhotoFilter.parse(["3*"]), PhotoFilter(rating: .exactly(3)))
        XCTAssertEqual(PhotoFilter.parse(["3+"]), PhotoFilter(rating: .atLeast(3)))
        XCTAssertEqual(PhotoFilter.parse(["3*+"]), PhotoFilter(rating: .atLeast(3)))
        XCTAssertEqual(PhotoFilter.parse([">=4"]), PhotoFilter(rating: .atLeast(4)))
        XCTAssertEqual(PhotoFilter.parse(["2-"]), PhotoFilter(rating: .atMost(2)))
        XCTAssertEqual(PhotoFilter.parse(["0"]), PhotoFilter(rating: .unrated))
        XCTAssertEqual(PhotoFilter.parse(["unrated", "jpg"]), PhotoFilter(rating: .unrated, kind: .jpegOnly))
        XCTAssertEqual(PhotoFilter.parse(["3+", "Red", "green", "all"]), PhotoFilter(rating: .atLeast(3), tags: [red, green], tagMatch: .all))
        XCTAssertEqual(PhotoFilter.parse(["Keeper"])?.tags, [FinderTag(name: "Keeper", color: .none)])
        XCTAssertNil(PhotoFilter.parse(["7+"]))
        XCTAssertNil(PhotoFilter.parse([">=x"]))
    }

    func testBrowseCommand() {
        XCTAssertEqual(try CommandParser.parse("browse").get(), .browse(nil))
        XCTAssertEqual(try CommandParser.parse("b reset").get(), .browse(PhotoFilter()))
        XCTAssertEqual(try CommandParser.parse("f 3+ red").get(), .browse(PhotoFilter(rating: .atLeast(3), tags: [red])))
        XCTAssertEqual(CommandParser.parse("browse 9"), .failure(.usage(CommandParser.specs[4])))
    }

    func testSummary() {
        XCTAssertEqual(PhotoFilter().summary, "All photos")
        XCTAssertEqual(PhotoFilter(rating: .atLeast(3), tags: [red, green]).summary, "★3+ · Red or Green")
    }
}
