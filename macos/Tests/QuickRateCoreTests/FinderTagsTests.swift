import XCTest
@testable import QuickRateCore

final class FinderTagsTests: XCTestCase {
    private let red = FinderTag(name: "Red", color: .red)
    private let green = FinderTag(name: "Green", color: .green)
    private let keeper = FinderTag(name: "keeper", color: .none)

    private func temporaryFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try Data("not really a jpeg".utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testChangesAreCaseInsensitiveAndDeduplicated() {
        XCTAssertEqual(TagChange.add([FinderTag(name: "RED", color: .red), green]).applied(to: [red]), [red, green])
        XCTAssertEqual(TagChange.remove([FinderTag(name: "red", color: .red)]).applied(to: [red, keeper]), [keeper])
        XCTAssertEqual(TagChange.clear.applied(to: [red, green]), [])
    }

    func testWritesFinderFormatAndColourLabel() throws {
        let url = try temporaryFile()

        try FinderTags.update(url, with: .add([red, keeper]))

        let raw = try XCTUnwrap(url.withUnsafeFileSystemRepresentation { path -> Data? in
            let size = getxattr(path, FinderTags.tagsAttribute, nil, 0, 0, 0)
            guard size > 0 else { return nil }
            var data = Data(count: size)
            _ = data.withUnsafeMutableBytes { getxattr(path, FinderTags.tagsAttribute, $0.baseAddress, size, 0, 0) }
            return data
        })
        let entries = try PropertyListSerialization.propertyList(from: raw, format: nil) as? [String]
        XCTAssertEqual(entries, ["Red\n6", "keeper\n0"])
        XCTAssertEqual(try FinderTags.read(url), [red, keeper])

        var info = [UInt8](repeating: 0, count: 32)
        XCTAssertEqual(getxattr(url.path, FinderTags.finderInfoAttribute, &info, 32, 0, 0), 32)
        XCTAssertEqual(info[9], 0x0C)
    }

    func testClearingRemovesBothAttributes() throws {
        let url = try temporaryFile()
        try FinderTags.update(url, with: .add([green]))

        try FinderTags.update(url, with: .clear)

        XCTAssertEqual(try FinderTags.read(url), [])
        XCTAssertEqual(getxattr(url.path, FinderTags.tagsAttribute, nil, 0, 0, 0), -1)
        XCTAssertEqual(getxattr(url.path, FinderTags.finderInfoAttribute, nil, 0, 0, 0), -1)
    }

    func testNamedMapsColoursAndKeepsCustomNames() {
        XCTAssertEqual(FinderTag.named("purple"), FinderTag(name: "Purple", color: .purple))
        XCTAssertEqual(FinderTag.named("Grey").color, .gray)
        XCTAssertEqual(FinderTag.named("gray"), FinderTag.named("GREY"))
        XCTAssertTrue(FinderTag(name: "Gray", color: .gray).matches(FinderTag(name: "grey", color: .none)))
        XCTAssertEqual(FinderTag.named("Keeper"), FinderTag(name: "Keeper", color: .none))
    }
}
