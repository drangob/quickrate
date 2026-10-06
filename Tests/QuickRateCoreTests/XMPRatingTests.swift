import XCTest
@testable import QuickRateCore

final class XMPRatingTests: XCTestCase {
    private func packet(_ body: String, mode: Character = "w", padding: Int = 64) -> [UInt8] {
        let xml = """
        <?xpacket begin='\u{FEFF}' id='W5M0MpCehiHzreSzNTczkc9d'?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF><rdf:Description rdf:about="" \(body)</rdf:Description></rdf:RDF></x:xmpmeta>
        \(String(repeating: " ", count: padding))
        <?xpacket end='\(mode)'?>
        """
        return Array("JUNK-BEFORE".utf8) + Array(xml.utf8) + Array("JUNK-AFTER".utf8)
    }

    private func temporaryFile(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        try Data(bytes).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testLocatesElementForm() throws {
        let bytes = packet(#"><xmp:Rating>4</xmp:Rating>"#)
        let field = try XMPRating.locate(in: bytes)
        XCTAssertEqual(field.value, 4)
        XCTAssertEqual(field.length, 1)
        XCTAssertTrue(field.isWritable)
        XCTAssertEqual(bytes[field.offset], UInt8(ascii: "4"))
    }

    func testLocatesAttributeForm() throws {
        let field = try XMPRating.locate(in: packet(#"xmp:Rating="3">"#))
        XCTAssertEqual(field.value, 3)
        XCTAssertEqual(field.length, 1)
    }

    func testReportsRejectAsTwoCharacters() throws {
        let field = try XMPRating.locate(in: packet(#"><xmp:Rating>-1</xmp:Rating>"#))
        XCTAssertEqual(field.value, -1)
        XCTAssertEqual(field.length, 2)
    }

    func testIgnoresRatingOutsideAPacket() {
        let bytes = Array("<xmp:Rating>5</xmp:Rating>".utf8)
        XCTAssertThrowsError(try XMPRating.locate(in: bytes)) { XCTAssertEqual($0 as? RatingError, .noRatingField) }
    }

    func testRefusesMultipleFields() {
        let bytes = packet(#"xmp:Rating="1"><xmp:Rating>2</xmp:Rating>"#)
        XCTAssertThrowsError(try XMPRating.locate(in: bytes)) { XCTAssertEqual($0 as? RatingError, .multipleRatingFields) }
    }

    func testMarksReadOnlyPacket() throws {
        let field = try XMPRating.locate(in: packet(#"><xmp:Rating>0</xmp:Rating>"#, mode: "r"))
        XCTAssertFalse(field.isWritable)
    }

    func testWriteChangesExactlyOneByte() throws {
        let original = packet(#"><xmp:Rating>0</xmp:Rating>"#)
        let url = try temporaryFile(original)

        try XMPRating.write(5, to: url)

        let updated = [UInt8](try Data(contentsOf: url))
        XCTAssertEqual(updated.count, original.count)
        let differences = zip(original, updated).enumerated().filter { $0.element.0 != $0.element.1 }
        XCTAssertEqual(differences.count, 1)
        XCTAssertEqual(try XMPRating.read(url), 5)
    }

    func testWriteRefusesOutOfRange() throws {
        let url = try temporaryFile(packet(#"><xmp:Rating>0</xmp:Rating>"#))
        XCTAssertThrowsError(try XMPRating.write(6, to: url)) { XCTAssertEqual($0 as? RatingError, .outOfRange(6)) }
    }

    func testWriteRefusesReadOnlyPacket() throws {
        let url = try temporaryFile(packet(#"><xmp:Rating>0</xmp:Rating>"#, mode: "r"))
        XCTAssertThrowsError(try XMPRating.write(3, to: url)) { XCTAssertEqual($0 as? RatingError, .readOnlyPacket) }
    }

    func testWriteRefusesToOverwriteReject() throws {
        let url = try temporaryFile(packet(#"><xmp:Rating>-1</xmp:Rating>"#))
        XCTAssertThrowsError(try XMPRating.write(3, to: url)) { XCTAssertEqual($0 as? RatingError, .unpatchableValue) }
    }

    func testFindsPacketBeyondTheFirstReadChunk() throws {
        let filler = [UInt8](repeating: 0xAB, count: XMPRating.headSizes[0])
        let url = try temporaryFile(filler + packet(#"><xmp:Rating>2</xmp:Rating>"#))
        XCTAssertEqual(try XMPRating.read(url), 2)
    }
}
