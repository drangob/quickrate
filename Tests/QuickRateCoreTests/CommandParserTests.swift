import XCTest
@testable import QuickRateCore

final class CommandParserTests: XCTestCase {
    private let rate = CommandParser.specs[0]
    private let goTo = CommandParser.specs[1]

    func testParsesRate() {
        XCTAssertEqual(try CommandParser.parse("rate 4").get(), .rate(4))
        XCTAssertEqual(try CommandParser.parse("  R   0 ").get(), .rate(0))
    }

    func testRejectsBadRatings() {
        for input in ["rate", "rate 6", "rate -1", "rate four"] {
            XCTAssertEqual(CommandParser.parse(input), .failure(.usage(rate)), input)
        }
    }

    func testParsesGoToByNumberWithEveryAlias() {
        for input in ["go to 120", "goto 120", "go 120", "g 120", "Go To 120", "120"] {
            XCTAssertEqual(try CommandParser.parse(input).get(), .goTo(.number(120)), input)
        }
    }

    func testParsesGoToByName() {
        XCTAssertEqual(try CommandParser.parse("go to DSCF1401").get(), .goTo(.name("DSCF1401")))
    }

    func testParsesTagCommands() {
        let red = FinderTag(name: "Red", color: .red)
        let gray = FinderTag.named("gray")
        let keeper = FinderTag(name: "Keeper", color: .none)
        XCTAssertEqual(try CommandParser.parse("tag red").get(), .tag(.add([red])))
        XCTAssertEqual(try CommandParser.parse("t RED grey Keeper").get(), .tag(.add([red, gray, keeper])))
        XCTAssertEqual(try CommandParser.parse("untag red").get(), .tag(.remove([red])))
        XCTAssertEqual(try CommandParser.parse("untag").get(), .tag(.clear))
        XCTAssertEqual(try CommandParser.parse("ut ALL").get(), .tag(.clear))
        XCTAssertEqual(CommandParser.parse("tag"), .failure(.usage(CommandParser.specs[2])))
    }

    func testGoToNeedsATarget() {
        XCTAssertEqual(CommandParser.parse("go to"), .failure(.usage(goTo)))
    }

    func testUnknownCommand() {
        XCTAssertEqual(CommandParser.parse("delete everything"), .failure(.unknown("delete")))
        XCTAssertEqual(CommandParser.parse("   "), .failure(.empty))
    }

    func testSuggestions() {
        XCTAssertEqual(CommandParser.suggestions(for: ""), CommandParser.specs)
        XCTAssertEqual(CommandParser.suggestions(for: "ra"), [rate])
        XCTAssertEqual(CommandParser.suggestions(for: "go t"), [goTo])
        XCTAssertEqual(CommandParser.suggestions(for: "rate 3"), [rate])
        XCTAssertEqual(CommandParser.suggestions(for: "42"), [goTo])
        XCTAssertEqual(CommandParser.suggestions(for: "zz"), [])
    }

    func testResolvesTargets() {
        let photos = ["DSCF0002", "DSCF1401", "DSCF1402"].compactMap {
            Photo(id: $0, name: $0, jpeg: URL(fileURLWithPath: "/\($0).JPG"), raw: nil)
        }
        XCTAssertEqual(PhotoTarget.number(1).index(in: photos), 0)
        XCTAssertNil(PhotoTarget.number(0).index(in: photos))
        XCTAssertNil(PhotoTarget.number(4).index(in: photos))
        XCTAssertEqual(PhotoTarget.name("dscf1402").index(in: photos), 2)
        XCTAssertEqual(PhotoTarget.name("140").index(in: photos), 1)
        XCTAssertNil(PhotoTarget.name("9999").index(in: photos))
    }
}
