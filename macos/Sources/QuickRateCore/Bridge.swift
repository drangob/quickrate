import Foundation

// Thin Swift facade over the shared Rust `quickrate-core` crate (via UniFFI).
// Keeps idiomatic Swift types (URL, Date, LocalizedError) for AppKit while all
// XMP, tag, scanning, filtering, command-parsing, and FlashPix logic lives in Rust.

// MARK: - XMP Rating

public enum RatingError: Error, Equatable {
    case noRatingField
    case multipleRatingFields
    case readOnlyPacket
    case unpatchableValue
    case outOfRange(Int)
    case verifyFailed
    case io(String)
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
        case .io(let message): message
        }
    }
}

public struct RatingField: Equatable, Sendable {
    public let offset: Int
    public let length: Int
    public let value: Int?
    public let isWritable: Bool
}

public enum XMPRating {
    static let headSizes = [128 * 1024, 1024 * 1024]

    public static func read(_ url: URL) throws -> Int? {
        do {
            return try xmpReadRating(path: url.path).map(Int.init)
        } catch let error as CoreError {
            throw mapRatingError(error)
        }
    }

    public static func write(_ rating: Int, to url: URL) throws {
        do {
            try xmpWriteRating(rating: Int32(rating), path: url.path)
        } catch let error as CoreError {
            throw mapRatingError(error)
        }
    }

    public static func locate(in bytes: [UInt8]) throws -> RatingField {
        do {
            let f = try xmpLocateInBytes(bytes: Data(bytes))
            return RatingField(
                offset: Int(f.offset),
                length: Int(f.length),
                value: f.value.map(Int.init),
                isWritable: f.isWritable
            )
        } catch let error as CoreError {
            throw mapRatingError(error)
        }
    }

    private static func mapRatingError(_ error: CoreError) -> RatingError {
        switch error {
        case .NoRatingField: .noRatingField
        case .MultipleRatingFields: .multipleRatingFields
        case .ReadOnlyPacket: .readOnlyPacket
        case .UnpatchableValue: .unpatchableValue
        case .OutOfRange(let rating): .outOfRange(Int(rating))
        case .VerifyFailed: .verifyFailed
        case .Io(let message): .io(message)
        }
    }
}

// MARK: - Finder Tags

public enum TagColor: Int, CaseIterable, Sendable {
    case none = 0, gray, green, purple, blue, yellow, red, orange

    var ffi: FfiTagColor {
        switch self {
        case .none: .none
        case .gray: .gray
        case .green: .green
        case .purple: .purple
        case .blue: .blue
        case .yellow: .yellow
        case .red: .red
        case .orange: .orange
        }
    }

    init(_ ffi: FfiTagColor) {
        switch ffi {
        case .none: self = .none
        case .gray: self = .gray
        case .green: self = .green
        case .purple: self = .purple
        case .blue: self = .blue
        case .yellow: self = .yellow
        case .red: self = .red
        case .orange: self = .orange
        }
    }
}

public struct FinderTag: Hashable, Sendable {
    public let name: String
    public let color: TagColor

    public init(name: String, color: TagColor) {
        self.name = name
        self.color = color
    }

    init(_ ffi: FfiTag) {
        self.name = ffi.name
        self.color = TagColor(ffi.color)
    }

    var ffi: FfiTag {
        FfiTag(name: name, color: color.ffi)
    }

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

    var ffi: FfiTagChange {
        switch self {
        case .add(let tags): .add(tags: tags.map(\.ffi))
        case .remove(let tags): .remove(tags: tags.map(\.ffi))
        case .clear: .clear
        }
    }

    init(_ ffi: FfiTagChange) {
        switch ffi {
        case .add(let tags): self = .add(tags.map(FinderTag.init))
        case .remove(let tags): self = .remove(tags.map(FinderTag.init))
        case .clear: self = .clear
        }
    }

    public func applied(to tags: [FinderTag]) -> [FinderTag] {
        tagsApplyChange(tagList: tags.map(\.ffi), change: ffi).map(FinderTag.init)
    }
}

public enum FinderTags {
    static let tagsAttribute = "com.apple.metadata:_kMDItemUserTags"
    static let finderInfoAttribute = "com.apple.FinderInfo"

    public static func read(_ url: URL) throws -> [FinderTag] {
        try tagsRead(path: url.path).map(FinderTag.init)
    }

    public static func update(_ url: URL, with change: TagChange) throws {
        try tagsUpdate(path: url.path, change: change.ffi)
    }

    public static func write(_ tags: [FinderTag], to url: URL) throws {
        try tagsWrite(tagList: tags.map(\.ffi), path: url.path)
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
}

// MARK: - Photo & Scanner

public struct Photo: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let jpeg: URL?
    public let raw: URL?
    public let date: Date?

    public init?(id: String, name: String, jpeg: URL?, raw: URL?, date: Date? = nil) {
        guard jpeg != nil || raw != nil else { return nil }
        self.id = id
        self.name = name
        self.jpeg = jpeg
        self.raw = raw
        self.date = date
    }

    init?(_ ffi: FfiPhoto) {
        let jpegURL = ffi.jpeg.map { URL(fileURLWithPath: $0) }
        let rawURL = ffi.raw.map { URL(fileURLWithPath: $0) }
        let date = ffi.dateUnixSecs.map { Date(timeIntervalSince1970: $0) }
        self.init(id: ffi.id, name: ffi.name, jpeg: jpegURL, raw: rawURL, date: date)
    }

    var ffi: FfiPhoto {
        FfiPhoto(
            id: id,
            name: name,
            jpeg: jpeg?.path,
            raw: raw?.path,
            dateUnixSecs: date?.timeIntervalSince1970
        )
    }

    public var displayURL: URL { (jpeg ?? raw)! }
    public var files: [URL] { [jpeg, raw].compactMap { $0 } }
}

public enum PhotoScanner {
    public static let jpegExtensions: Set<String> = ["jpg", "jpeg"]
    public static let rawExtensions: Set<String> = ["raf"]

    public static func scan(_ root: URL) -> [Photo] {
        scannerScanFolder(root: root.path).compactMap(Photo.init)
    }

    public static func mountedCards() -> [URL] {
        scannerMountedCards().map { URL(fileURLWithPath: $0) }
    }

    public static func isCard(_ volume: URL) -> Bool {
        scannerIsCard(volume: volume.path)
    }
}

// MARK: - Photo Filter

public struct PhotoMetadata: Equatable, Sendable {
    public var rating: Int?
    public var tags: [FinderTag]

    public init(rating: Int?, tags: [FinderTag]) {
        self.rating = rating
        self.tags = tags
    }

    var ffi: FfiPhotoMetadata {
        FfiPhotoMetadata(rating: rating.map(Int32.init), tags: tags.map(\.ffi))
    }
}

public struct PhotoFilter: Equatable, Sendable {
    public enum Rating: Equatable, Sendable {
        case any
        case unrated
        case atLeast(Int)
        case exactly(Int)
        case atMost(Int)

        var ffi: FfiRatingFilter {
            switch self {
            case .any: .any
            case .unrated: .unrated
            case .atLeast(let v): .atLeast(value: Int32(v))
            case .exactly(let v): .exactly(value: Int32(v))
            case .atMost(let v): .atMost(value: Int32(v))
            }
        }

        init(_ ffi: FfiRatingFilter) {
            switch ffi {
            case .any: self = .any
            case .unrated: self = .unrated
            case .atLeast(let v): self = .atLeast(Int(v))
            case .exactly(let v): self = .exactly(Int(v))
            case .atMost(let v): self = .atMost(Int(v))
            }
        }
    }

    public enum TagMatch: Equatable, Sendable {
        case any, all

        var ffi: FfiTagMatch {
            self == .any ? .any : .all
        }

        init(_ ffi: FfiTagMatch) {
            self = ffi == .any ? .any : .all
        }
    }

    public enum Kind: CaseIterable, Equatable, Sendable {
        case all, withRaw, jpegOnly, rawOnly

        var ffi: FfiKindFilter {
            switch self {
            case .all: .all
            case .withRaw: .withRaw
            case .jpegOnly: .jpegOnly
            case .rawOnly: .rawOnly
            }
        }

        init(_ ffi: FfiKindFilter) {
            switch ffi {
            case .all: self = .all
            case .withRaw: self = .withRaw
            case .jpegOnly: self = .jpegOnly
            case .rawOnly: self = .rawOnly
            }
        }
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

    init(_ ffi: FfiPhotoFilter) {
        self.rating = Rating(ffi.rating)
        self.tags = ffi.tags.map(FinderTag.init)
        self.tagMatch = TagMatch(ffi.tagMatch)
        self.kind = Kind(ffi.kind)
        self.name = ffi.name
    }

    var ffi: FfiPhotoFilter {
        FfiPhotoFilter(
            rating: rating.ffi,
            tags: tags.map(\.ffi),
            tagMatch: tagMatch.ffi,
            kind: kind.ffi,
            name: name
        )
    }

    public var isEmpty: Bool { self == PhotoFilter() }
    public var needsMetadata: Bool { rating != .any || !tags.isEmpty }

    public func matches(_ photo: Photo, _ metadata: PhotoMetadata?) -> Bool {
        filterMatches(photoFilter: ffi, photo: photo.ffi, metadata: metadata?.ffi)
    }

    public var summary: String {
        filterSummary(photoFilter: ffi)
    }

    public static func parse(_ words: [String]) -> PhotoFilter? {
        filterParse(words: words).map(PhotoFilter.init)
    }
}

// MARK: - Commands

public enum Command: Equatable, Sendable {
    case rate(Int)
    case goTo(PhotoTarget)
    case tag(TagChange)
    case browse(PhotoFilter?)
    case open(String?)
}

public enum PhotoTarget: Equatable, Sendable {
    case number(Int)
    case name(String)

    public func index(in photos: [Photo]) -> Int? {
        switch self {
        case .number(let number):
            return photos.indices.contains(number - 1) ? number - 1 : nil
        case .name(let query):
            return photos.firstIndex { $0.name.caseInsensitiveCompare(query) == .orderedSame }
                ?? photos.firstIndex { $0.name.localizedCaseInsensitiveContains(query) }
        }
    }
}

public struct CommandSpec: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case rate, goTo, tag, untag, browse, open

        init(_ ffi: FfiCommandKind) {
            switch ffi {
            case .rate: self = .rate
            case .goTo: self = .goTo
            case .tag: self = .tag
            case .untag: self = .untag
            case .browse: self = .browse
            case .open: self = .open
            }
        }
    }

    public let kind: Kind
    public let name: String
    public let aliases: [String]
    public let usage: String
    public let summary: String

    init(_ ffi: FfiCommandSpec) {
        self.kind = Kind(ffi.kind)
        self.name = ffi.name
        self.aliases = ffi.aliases
        self.usage = ffi.usage
        self.summary = ffi.summary
    }
}

public enum CommandError: Error, Equatable {
    case empty
    case unknown(String)
    case usage(CommandSpec)

    public var message: String {
        switch self {
        case .empty: ""
        case .unknown(let word): "Unknown command “\(word)”. Try rate, go to, tag, untag, browse or open."
        case .usage(let spec): "Usage: \(spec.usage)"
        }
    }
}

public enum CommandParser {
    public static var specs: [CommandSpec] {
        commandsSpecs().map(CommandSpec.init)
    }

    public static func parse(_ input: String) -> Result<Command, CommandError> {
        do {
            switch try commandsParse(input: input) {
            case .rate(let r): return .success(.rate(Int(r)))
            case .goTo(.number(let n)): return .success(.goTo(.number(Int(n))))
            case .goTo(.name(let s)): return .success(.goTo(.name(s)))
            case .tag(let change): return .success(.tag(TagChange(change)))
            case .browse(let f): return .success(.browse(f.map(PhotoFilter.init)))
            case .open(let path): return .success(.open(path))
            }
        } catch let error as FfiCommandError {
            switch error {
            case .Empty: return .failure(.empty)
            case .Unknown(let word): return .failure(.unknown(word))
            case .Usage(_, let spec): return .failure(.usage(CommandSpec(spec)))
            }
        } catch {
            return .failure(.empty)
        }
    }

    public static func suggestions(for input: String) -> [CommandSpec] {
        commandsSuggestions(input: input).map(CommandSpec.init)
    }
}
