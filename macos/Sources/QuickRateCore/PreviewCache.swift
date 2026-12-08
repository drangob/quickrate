import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Screen-sized previews on the Mac's disk, so revisiting a photo doesn't re-read it from the card.
public final class PreviewCache: @unchecked Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static func defaultDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let bundleID = Bundle.main.bundleIdentifier ?? "com.dhorbury.quickrate"
        return caches.appendingPathComponent(bundleID).appendingPathComponent("previews")
    }

    public func purge() {
        try? FileManager.default.removeItem(at: directory)
    }

    public func load(for source: URL, maxPixelSize: Int) -> CGImage? {
        let url = fileURL(for: source, maxPixelSize: maxPixelSize)
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(imageSource, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    public func store(_ image: CGImage, for source: URL, maxPixelSize: Int) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(UUID().uuidString + ".tmp")
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              rename(temporary.path, fileURL(for: source, maxPixelSize: maxPixelSize).path) == 0
        else {
            try? FileManager.default.removeItem(at: temporary)
            return
        }
    }

    func fileURL(for source: URL, maxPixelSize: Int) -> URL {
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let key = "\(source.path)|\(size)|\(maxPixelSize)"
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest).appendingPathExtension("jpg")
    }
}
