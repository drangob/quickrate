import Foundation

public enum Command: Equatable, Sendable {
    case rate(Int)
    case goTo(PhotoTarget)
    case tag(TagChange)
    /// nil opens the browser without changing its filter.
    case browse(PhotoFilter?)
}

public enum PhotoTarget: Equatable, Sendable {
    /// 1-based, matching the position shown in the HUD.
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
    public enum Kind: Sendable { case rate, goTo, tag, untag, browse }

    public let kind: Kind
    public let name: String
    public let aliases: [String]
    public let usage: String
    public let summary: String

    var keywords: [String] { [name] + aliases }
}

public enum CommandError: Error, Equatable {
    case empty
    case unknown(String)
    case usage(CommandSpec)

    public var message: String {
        switch self {
        case .empty: ""
        case .unknown(let word): "Unknown command “\(word)”. Try rate, go to, tag, untag or browse."
        case .usage(let spec): "Usage: \(spec.usage)"
        }
    }
}

public enum CommandParser {
    public static let specs = [
        CommandSpec(kind: .rate, name: "rate", aliases: ["r"], usage: "rate <0–5>", summary: "Set the rating on this photo"),
        CommandSpec(kind: .goTo, name: "go to", aliases: ["goto", "go", "g"], usage: "go to <number or name>", summary: "Jump to a photo"),
        CommandSpec(kind: .tag, name: "tag", aliases: ["t"], usage: "tag <colour or name>…", summary: "Add Finder tags to this photo"),
        CommandSpec(kind: .untag, name: "untag", aliases: ["ut"], usage: "untag [<colour or name>… | all]", summary: "Remove Finder tags"),
        CommandSpec(kind: .browse, name: "browse", aliases: ["b", "filter", "f"], usage: "browse [3 | 3+ | 3-] [tags…] [any | all] [jpg | raf | pairs]", summary: "Show matching photos in the browser"),
    ]

    public static func parse(_ input: String) -> Result<Command, CommandError> {
        let text = normalise(input)
        guard !text.isEmpty else { return .failure(.empty) }
        if let number = Int(text) { return .success(.goTo(.number(number))) }

        guard let (spec, argument) = match(text) else {
            return .failure(.unknown(String(text.prefix { $0 != " " }).lowercased()))
        }
        let words = argument.split(separator: " ").map(String.init)
        switch spec.kind {
        case .rate:
            guard let rating = Int(argument), (0...5).contains(rating) else { return .failure(.usage(spec)) }
            return .success(.rate(rating))
        case .goTo:
            guard !argument.isEmpty else { return .failure(.usage(spec)) }
            if let number = Int(argument) { return .success(.goTo(.number(number))) }
            return .success(.goTo(.name(argument)))
        case .tag:
            guard !words.isEmpty else { return .failure(.usage(spec)) }
            return .success(.tag(.add(words.map(FinderTag.named))))
        case .untag:
            if words.isEmpty || words.map({ $0.lowercased() }) == ["all"] { return .success(.tag(.clear)) }
            return .success(.tag(.remove(words.map(FinderTag.named))))
        case .browse:
            if words.isEmpty { return .success(.browse(nil)) }
            if words.map({ $0.lowercased() }) == ["reset"] { return .success(.browse(PhotoFilter())) }
            guard let filter = PhotoFilter.parse(words) else { return .failure(.usage(spec)) }
            return .success(.browse(filter))
        }
    }

    /// Commands worth showing while `input` is being typed: ones it could still become, or has already started.
    public static func suggestions(for input: String) -> [CommandSpec] {
        let text = normalise(input).lowercased()
        guard !text.isEmpty else { return specs }
        if Int(text) != nil { return specs.filter { $0.kind == .goTo } }
        return specs.filter { spec in
            spec.keywords.contains { $0.hasPrefix(text) || text.hasPrefix($0 + " ") }
        }
    }

    /// Collapses whitespace but keeps case, so custom tag names come through as typed.
    private static func normalise(_ input: String) -> String {
        input.trimmingCharacters(in: .whitespaces)
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }

    /// Longest keyword wins, so "go to 5" matches "go to" rather than "go" with the argument "to 5".
    private static func match(_ text: String) -> (CommandSpec, String)? {
        let lowered = text.lowercased()
        let candidates = specs.flatMap { spec in spec.keywords.map { (spec, $0) } }
            .filter { lowered == $0.1 || lowered.hasPrefix($0.1 + " ") }
        guard let (spec, keyword) = candidates.max(by: { $0.1.count < $1.1.count }) else { return nil }
        return (spec, String(text.dropFirst(keyword.count)).trimmingCharacters(in: .whitespaces))
    }
}
