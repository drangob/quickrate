import Foundation

public struct Photo: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let jpeg: URL?
    public let raw: URL?

    public init?(id: String, name: String, jpeg: URL?, raw: URL?) {
        guard jpeg != nil || raw != nil else { return nil }
        self.id = id
        self.name = name
        self.jpeg = jpeg
        self.raw = raw
    }

    public var displayURL: URL { (jpeg ?? raw)! }
    public var files: [URL] { [jpeg, raw].compactMap { $0 } }
}

public enum PhotoScanner {
    public static let jpegExtensions: Set<String> = ["jpg", "jpeg"]
    public static let rawExtensions: Set<String> = ["raf"]

    /// Pairs JPEGs with their RAF by file name. Hidden files are skipped, which also drops the `._` AppleDouble
    /// files macOS leaves on FAT and exFAT cards.
    public static func scan(_ root: URL) -> [Photo] {
        let dcim = root.appendingPathComponent("DCIM", isDirectory: true)
        let base = isDirectory(dcim) ? dcim : root
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var groups: [String: (name: String, jpeg: URL?, raw: URL?)] = [:]
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            let isJPEG = jpegExtensions.contains(ext)
            guard isJPEG || rawExtensions.contains(ext) else { continue }
            let stem = url.deletingPathExtension()
            let key = stem.path.lowercased()
            var entry = groups[key] ?? (stem.lastPathComponent, nil, nil)
            if isJPEG { entry.jpeg = url } else { entry.raw = url }
            groups[key] = entry
        }

        return groups
            .compactMap { Photo(id: $0.key, name: $0.value.name, jpeg: $0.value.jpeg, raw: $0.value.raw) }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    public static func mountedCards() -> [URL] {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return volumes.filter(isCard)
    }

    public static func isCard(_ volume: URL) -> Bool {
        isDirectory(volume.appendingPathComponent("DCIM", isDirectory: true))
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
