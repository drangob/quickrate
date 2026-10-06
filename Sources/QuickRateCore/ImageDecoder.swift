import CoreGraphics
import Foundation
import ImageIO

public enum ImageDecoder {
    private static let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary

    public static func orientedPixelSize(of url: URL) -> CGSize? {
        guard let source = imageSource(for: url),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// Decodes upright, already rotated by EXIF orientation, with the long edge capped at `maxPixelSize`.
    public static func decode(_ url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = imageSource(for: url) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A small image for a thumbnail grid. Uses a thumbnail stored in the file when there is one, so it only
    /// decodes the whole image as a last resort.
    public static func thumbnail(_ url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = imageSource(for: url) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func decode(jpeg data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// RAFs are shown via their embedded JPEG: macOS can't develop every Fuji body's raw data, and the
    /// embedded JPEG is much faster to decode anyway.
    private static func imageSource(for url: URL) -> CGImageSource? {
        if PhotoScanner.rawExtensions.contains(url.pathExtension.lowercased()) {
            guard let jpeg = embeddedJPEG(inRAF: url) else { return nil }
            return CGImageSourceCreateWithData(jpeg as CFData, sourceOptions)
        }
        return CGImageSourceCreateWithURL(url as CFURL, sourceOptions)
    }

    /// The RAF header stores the embedded JPEG's offset and length as big-endian UInt32s at bytes 84 and 88.
    static func embeddedJPEG(inRAF url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 92), header.count == 92,
              header.starts(with: Data("FUJIFILMCCD-RAW".utf8))
        else { return nil }
        let bytes = [UInt8](header)
        let offset = bytes[84..<88].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let length = bytes[88..<92].reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, (try? handle.seek(toOffset: offset)) != nil,
              let jpeg = try? handle.read(upToCount: length), jpeg.count == length
        else { return nil }
        return jpeg
    }
}
