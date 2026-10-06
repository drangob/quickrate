import Foundation

public struct PhotoMetadata: Equatable, Sendable {
    /// nil when the file has no rating field to read or write.
    public var rating: Int?
    public var tags: [FinderTag]

    public init(rating: Int?, tags: [FinderTag]) {
        self.rating = rating
        self.tags = tags
    }
}

public struct PhotoFilter: Equatable, Sendable {
    public enum Rating: Equatable, Sendable {
        case any
        case unrated
        case atLeast(Int)
        case exactly(Int)
        case atMost(Int)
    }

    public enum TagMatch: Sendable {
        case any, all
    }

    public enum Kind: CaseIterable, Sendable {
        case all, withRaw, jpegOnly, rawOnly
    }

    public var rating: Rating
    public var tags: [FinderTag]
    public var tagMatch: TagMatch
    public var kind: Kind
    public var name: String

    public init(rating: Rating = .any, tags: [FinderTag] = [], tagMatch: TagMatch = .any, kind: Kind = .all, name: String = "") {
        self.rating = rating
        self.tags = tags
        self.tagMatch = tagMatch
        self.kind = kind
        self.name = name
    }

    public var isEmpty: Bool { self == PhotoFilter() }

    /// Rating and tag rules can only be judged once a photo's file has been read.
    public var needsMetadata: Bool { rating != .any || !tags.isEmpty }

    public func matches(_ photo: Photo, _ metadata: PhotoMetadata?) -> Bool {
        switch kind {
        case .all: break
        case .withRaw: guard photo.raw != nil else { return false }
        case .jpegOnly: guard photo.jpeg != nil, photo.raw == nil else { return false }
        case .rawOnly: guard photo.raw != nil, photo.jpeg == nil else { return false }
        }
        if !name.isEmpty, !photo.name.localizedCaseInsensitiveContains(name) { return false }
        guard needsMetadata else { return true }
        guard let metadata else { return false }

        // Rejects (-1) and files without a rating field count as unrated.
        let stars = max(metadata.rating ?? 0, 0)
        switch rating {
        case .any: break
        case .unrated: guard stars == 0 else { return false }
        case .atLeast(let minimum): guard stars >= minimum else { return false }
        case .exactly(let value): guard stars == value else { return false }
        case .atMost(let maximum): guard stars <= maximum else { return false }
        }

        guard !tags.isEmpty else { return true }
        let hasTag = { (tag: FinderTag) in metadata.tags.contains { $0.matches(tag) } }
        switch tagMatch {
        case .any: return tags.contains(where: hasTag)
        case .all: return tags.allSatisfy(hasTag)
        }
    }

    /// Short description for the viewer's HUD, e.g. "★3+ · Red or Green".
    public var summary: String {
        var parts: [String] = []
        switch rating {
        case .any: break
        case .unrated: parts.append("Unrated")
        case .atLeast(let value): parts.append(value == 5 ? "★5" : "★\(value)+")
        case .exactly(let value): parts.append("★\(value)")
        case .atMost(let value): parts.append("★\(value) or less")
        }
        if !tags.isEmpty {
            parts.append(tags.map(\.name).joined(separator: tagMatch == .any ? " or " : " and "))
        }
        switch kind {
        case .all: break
        case .withRaw: parts.append("with RAF")
        case .jpegOnly: parts.append("JPG only")
        case .rawOnly: parts.append("RAF only")
        }
        if !name.isEmpty { parts.append("“\(name)”") }
        return parts.isEmpty ? "All photos" : parts.joined(separator: " · ")
    }

    /// Builds a filter from command-bar words such as `3+ red green all jpg`.
    /// `3` or `3*` means exactly three stars, `3+` three or more, `3-` three or fewer; `>=3`, `<=3` and `=3` also work.
    public static func parse(_ words: [String]) -> PhotoFilter? {
        var filter = PhotoFilter()
        for word in words {
            let lowered = word.lowercased()
            switch lowered {
            case "unrated": filter.rating = .unrated
            case "any": filter.tagMatch = .any
            case "all": filter.tagMatch = .all
            case "jpg", "jpeg": filter.kind = .jpegOnly
            case "raf", "raw": filter.kind = .rawOnly
            case "pairs", "both": filter.kind = .withRaw
            default:
                if let rating = parseRating(lowered) {
                    filter.rating = rating
                } else if lowered.first?.isNumber == true || lowered.hasPrefix(">") || lowered.hasPrefix("<") || lowered.hasPrefix("=") {
                    return nil
                } else {
                    filter.tags.append(FinderTag.named(word))
                }
            }
        }
        return filter
    }

    private static func parseRating(_ word: String) -> Rating? {
        var text = Substring(word)
        var make: (Int) -> Rating = Rating.exactly
        if text.hasPrefix(">=") {
            make = Rating.atLeast
            text = text.dropFirst(2)
        } else if text.hasPrefix("<=") {
            make = Rating.atMost
            text = text.dropFirst(2)
        } else if text.hasPrefix("=") {
            text = text.dropFirst()
        }
        text = text.filter { $0 != "*" }[...]
        if text.hasSuffix("+") {
            make = Rating.atLeast
            text = text.dropLast()
        } else if text.hasSuffix("-") {
            make = Rating.atMost
            text = text.dropLast()
        }
        guard let value = Int(text), (0...5).contains(value) else { return nil }
        return value == 0 ? .unrated : make(value)
    }
}
