import Foundation

public enum RatingError: Error, Equatable {
    case noRatingField
    case multipleRatingFields
    case readOnlyPacket
    case unpatchableValue
    case outOfRange(Int)
    case verifyFailed
}

extension RatingError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .noRatingField: "no XMP rating field"
        case .multipleRatingFields: "more than one XMP rating field"
        case .readOnlyPacket: "XMP packet is marked read-only"
        case .unpatchableValue: "existing rating isn't a single digit"
        case .outOfRange(let rating): "rating \(rating) is outside 0–5"
        case .verifyFailed: "rating didn't read back after writing"
        }
    }
}

public struct RatingField: Equatable, Sendable {
    public let offset: Int
    public let length: Int
    public let value: Int?
    public let isWritable: Bool
}

/// Reads and writes `xmp:Rating` by overwriting its digit in place, so the file never changes size and
/// nothing else in it moves. Only works when the camera has already written a rating field.
public enum XMPRating {
    // XMP sits in an APP segment near the start of a JPEG (or of a RAF's embedded JPEG), so 1 MB is plenty.
    static let headSizes = [128 * 1024, 1024 * 1024]

    private static let packetBegin = Array("<?xpacket begin=".utf8)
    private static let packetEnd = Array("<?xpacket end=".utf8)
    private static let elementOpen = Array("<xmp:Rating>".utf8)
    private static let attribute = Array("xmp:Rating=".utf8)

    public static func read(_ url: URL) throws -> Int? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try locate(reading: handle).value
    }

    public static func write(_ rating: Int, to url: URL) throws {
        guard (0...5).contains(rating) else { throw RatingError.outOfRange(rating) }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }

        let field = try locate(reading: handle)
        guard field.isWritable else { throw RatingError.readOnlyPacket }
        guard field.length == 1 else { throw RatingError.unpatchableValue }
        if field.value == rating { return }

        let digit = Data([UInt8(ascii: "0") + UInt8(rating)])
        try handle.seek(toOffset: UInt64(field.offset))
        try handle.write(contentsOf: digit)
        // F_FULLFSYNC flushes past the card reader's own cache, so the card can be pulled straight after rating.
        if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { try handle.synchronize() }

        try handle.seek(toOffset: UInt64(field.offset))
        guard try handle.read(upToCount: 1) == digit else { throw RatingError.verifyFailed }
    }

    static func locate(reading handle: FileHandle) throws -> RatingField {
        for size in headSizes {
            try handle.seek(toOffset: 0)
            let head = [UInt8](try handle.read(upToCount: size) ?? Data())
            do {
                return try locate(in: head)
            } catch RatingError.noRatingField where head.count == size {
                continue
            }
        }
        throw RatingError.noRatingField
    }

    public static func locate(in bytes: [UInt8]) throws -> RatingField {
        var fields: [RatingField] = []
        for packet in packets(in: bytes) {
            for start in occurrences(of: elementOpen, in: bytes, within: packet.range) {
                let valueStart = start + elementOpen.count
                guard let valueEnd = firstIndex(of: UInt8(ascii: "<"), in: bytes, from: valueStart, before: packet.range.upperBound)
                else { continue }
                fields.append(field(bytes, valueStart..<valueEnd, writable: packet.isWritable))
            }
            for start in occurrences(of: attribute, in: bytes, within: packet.range) {
                let quoteIndex = start + attribute.count
                guard quoteIndex < packet.range.upperBound else { continue }
                let quote = bytes[quoteIndex]
                guard quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'"),
                      let valueEnd = firstIndex(of: quote, in: bytes, from: quoteIndex + 1, before: packet.range.upperBound)
                else { continue }
                fields.append(field(bytes, (quoteIndex + 1)..<valueEnd, writable: packet.isWritable))
            }
        }
        guard let only = fields.first else { throw RatingError.noRatingField }
        guard fields.count == 1 else { throw RatingError.multipleRatingFields }
        return only
    }

    private static func field(_ bytes: [UInt8], _ range: Range<Int>, writable: Bool) -> RatingField {
        let text = String(decoding: bytes[range], as: UTF8.self)
        return RatingField(offset: range.lowerBound, length: range.count, value: Int(text), isWritable: writable)
    }

    private static func packets(in bytes: [UInt8]) -> [(range: Range<Int>, isWritable: Bool)] {
        var result: [(Range<Int>, Bool)] = []
        var searchFrom = 0
        while let begin = firstOccurrence(of: packetBegin, in: bytes, from: searchFrom),
              let end = firstOccurrence(of: packetEnd, in: bytes, from: begin + packetBegin.count) {
            // The trailer looks like <?xpacket end='w'?>; the byte after the quote says whether in-place edits are allowed.
            let modeIndex = end + packetEnd.count + 1
            let writable = modeIndex < bytes.count && bytes[modeIndex] == UInt8(ascii: "w")
            result.append((begin..<end, writable))
            searchFrom = end + packetEnd.count
        }
        return result
    }

    private static func occurrences(of needle: [UInt8], in bytes: [UInt8], within range: Range<Int>) -> [Int] {
        var found: [Int] = []
        var from = range.lowerBound
        while let index = firstOccurrence(of: needle, in: bytes, from: from), index + needle.count <= range.upperBound {
            found.append(index)
            from = index + needle.count
        }
        return found
    }

    private static func firstOccurrence(of needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard let first = needle.first, start <= bytes.count - needle.count else { return nil }
        var index = start
        let last = bytes.count - needle.count
        while index <= last {
            if bytes[index] == first && bytes[index..<(index + needle.count)].elementsEqual(needle) {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func firstIndex(of byte: UInt8, in bytes: [UInt8], from start: Int, before end: Int) -> Int? {
        var index = start
        while index < end {
            if bytes[index] == byte { return index }
            index += 1
        }
        return nil
    }
}
