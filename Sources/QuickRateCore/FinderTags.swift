import Darwin
import Foundation

/// Finder's label colour numbers, as stored in both the tag list and FinderInfo.
public enum TagColor: Int, CaseIterable, Sendable {
    case none = 0, gray, green, purple, blue, yellow, red, orange
}

public struct FinderTag: Hashable, Sendable {
    public let name: String
    public let color: TagColor

    public init(name: String, color: TagColor) {
        self.name = name
        self.color = color
    }

    /// Finder's colour tags in the order its Tags menu lists them. Finder stores the localised name, and English
    /// outside the US calls the grey tag "Grey", so writing "Gray" there would create a second, separate tag.
    public static var standard: [FinderTag] {
        let locale = Locale.current
        let grey = locale.language.languageCode == .english && locale.region != .unitedStates ? "Grey" : "Gray"
        return [
            FinderTag(name: "Red", color: .red),
            FinderTag(name: "Orange", color: .orange),
            FinderTag(name: "Yellow", color: .yellow),
            FinderTag(name: "Green", color: .green),
            FinderTag(name: "Blue", color: .blue),
            FinderTag(name: "Purple", color: .purple),
            FinderTag(name: grey, color: .gray),
        ]
    }

    /// Colour names map to Finder's standard tags; anything else becomes an uncoloured custom tag.
    public static func named(_ name: String) -> FinderTag {
        let probe = FinderTag(name: name, color: .none)
        return standard.first { $0.matches(probe) } ?? probe
    }

    public func matches(_ other: FinderTag) -> Bool {
        matchKey == other.matchKey
    }

    private var matchKey: String {
        let lowered = name.lowercased()
        return lowered == "grey" ? "gray" : lowered
    }
}

public enum TagChange: Equatable, Sendable {
    case add([FinderTag])
    case remove([FinderTag])
    case clear

    public func applied(to tags: [FinderTag]) -> [FinderTag] {
        switch self {
        case .add(let added):
            return tags + added.filter { new in !tags.contains { $0.matches(new) } }
        case .remove(let removed):
            return tags.filter { tag in !removed.contains { $0.matches(tag) } }
        case .clear:
            return []
        }
    }
}

/// Reads and writes tags the way Finder does: the `_kMDItemUserTags` list plus the legacy colour label in
/// FinderInfo. On FAT and exFAT cards macOS keeps both in the file's `._` AppleDouble sibling, so the photo's
/// own bytes are never touched.
public enum FinderTags {
    static let tagsAttribute = "com.apple.metadata:_kMDItemUserTags"
    static let finderInfoAttribute = "com.apple.FinderInfo"
    private static let finderInfoLength = 32
    private static let labelByte = 9
    private static let labelMask: UInt8 = 0x0E

    public static func read(_ url: URL) throws -> [FinderTag] {
        guard let data = try attribute(tagsAttribute, of: url) else { return [] }
        return try decode(data)
    }

    public static func update(_ url: URL, with change: TagChange) throws {
        let current = try read(url)
        let updated = change.applied(to: current)
        guard updated != current else { return }
        try write(updated, to: url)
    }

    public static func write(_ tags: [FinderTag], to url: URL) throws {
        if tags.isEmpty {
            try removeAttribute(tagsAttribute, of: url)
        } else {
            try setAttribute(tagsAttribute, encode(tags), of: url)
        }
        try writeLabel(tags.first { $0.color != .none }?.color ?? .none, to: url)
    }

    static func encode(_ tags: [FinderTag]) throws -> Data {
        let entries = tags.map { "\($0.name)\n\($0.color.rawValue)" }
        return try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
    }

    static func decode(_ data: Data) throws -> [FinderTag] {
        guard let entries = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String] else { return [] }
        return entries.map { entry in
            let parts = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let color = parts.count > 1 ? Int(parts[1]).flatMap(TagColor.init(rawValue:)) ?? .none : .none
            return FinderTag(name: String(parts[0]), color: color)
        }
    }

    private static func writeLabel(_ color: TagColor, to url: URL) throws {
        var info = [UInt8](try attribute(finderInfoAttribute, of: url) ?? Data())
        if info.count < finderInfoLength { info += [UInt8](repeating: 0, count: finderInfoLength - info.count) }
        info[labelByte] = (info[labelByte] & ~labelMask) | (UInt8(color.rawValue) << 1)
        if info.allSatisfy({ $0 == 0 }) {
            try removeAttribute(finderInfoAttribute, of: url)
        } else {
            try setAttribute(finderInfoAttribute, Data(info), of: url)
        }
    }

    private static func attribute(_ name: String, of url: URL) throws -> Data? {
        let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        if size < 0 {
            if errno == ENOATTR { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        guard read >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return data.prefix(read)
    }

    private static func setAttribute(_ name: String, _ value: Data, of url: URL) throws {
        let result = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func removeAttribute(_ name: String, of url: URL) throws {
        guard removexattr(url.path, name, XATTR_NOFOLLOW) == 0 || errno == ENOATTR else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
