import CoreGraphics
import Foundation
import ImageIO

public struct PhotoInspection: Sendable {
    public let metadata: PhotoMetadata
    public let thumbnail: EmbeddedThumbnail?
}

/// A small preview stored in a photo's file, plus what's needed to show it the right way up and without the
/// letterboxing it was stored with.
public struct EmbeddedThumbnail: Sendable {
    public let jpeg: Data
    /// EXIF orientation of the main image; the preview itself carries none.
    public let orientation: UInt32
    /// Width over height of the main image as stored, before orientation is applied.
    public let aspectRatio: Double?

    public func render(maxPixelSize: Int) -> CGImage? {
        guard var image = ImageDecoder.decode(jpeg: jpeg, maxPixelSize: maxPixelSize) else { return nil }
        if let aspectRatio, let cropped = Self.crop(image, toAspectRatio: aspectRatio) { image = cropped }
        return Self.oriented(image, orientation) ?? image
    }

    static func crop(_ image: CGImage, toAspectRatio ratio: Double) -> CGImage? {
        let width = Double(image.width), height = Double(image.height)
        let current = width / height
        guard ratio > 0, abs(current - ratio) > 0.01 else { return nil }
        let rect: CGRect
        if current < ratio {
            let newHeight = (width / ratio).rounded()
            rect = CGRect(x: 0, y: ((height - newHeight) / 2).rounded(), width: width, height: newHeight)
        } else {
            let newWidth = (height * ratio).rounded()
            rect = CGRect(x: ((width - newWidth) / 2).rounded(), y: 0, width: newWidth, height: height)
        }
        return image.cropping(to: rect)
    }

    /// Redraws `image` as EXIF `orientation` says it should be displayed.
    static func oriented(_ image: CGImage, _ orientation: UInt32) -> CGImage? {
        guard (2...8).contains(orientation) else { return image }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let swapsAxes = orientation >= 5
        guard let context = CGContext(
            data: nil,
            width: swapsAxes ? image.height : image.width,
            height: swapsAxes ? image.width : image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // Each maps a point of the stored image (y up) to where it belongs in the displayed one.
        let transform: CGAffineTransform
        switch orientation {
        case 2: transform = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 3: transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 4: transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case 5: transform = CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
        case 6: transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case 7: transform = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        default: transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        }
        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }
}

/// Reads everything the browser needs about a photo from the start of its file, so a whole card can be
/// scanned without reading every full-size image.
public enum PhotoInspector {
    /// Covers the XMP rating and the FlashPix preview in Fuji JPEGs, which ends around 112 KB in.
    public static let headSize = 128 * 1024

    public static func inspect(_ photo: Photo) -> PhotoInspection {
        let url = photo.displayURL
        let head = readHead(of: url, count: headSize)

        let rating: Int?
        if let field = try? XMPRating.locate(in: head) {
            rating = field.value
        } else {
            rating = (try? XMPRating.read(url)) ?? nil
        }
        let tags = (try? FinderTags.read(url)) ?? []
        var thumbnail: EmbeddedThumbnail?
        if photo.jpeg != nil, let jpeg = EmbeddedPreview.flashPixJPEG(in: head) {
            let properties = CGImageSourceCreateWithData(Data(head) as CFData, nil)
                .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
            let width = properties[kCGImagePropertyPixelWidth] as? Double
            let height = properties[kCGImagePropertyPixelHeight] as? Double
            thumbnail = EmbeddedThumbnail(
                jpeg: jpeg,
                orientation: properties[kCGImagePropertyOrientation] as? UInt32 ?? 1,
                aspectRatio: width.flatMap { w in height.map { w / $0 } }
            )
        }
        return PhotoInspection(metadata: PhotoMetadata(rating: rating, tags: tags), thumbnail: thumbnail)
    }

    static func readHead(of url: URL, count: Int) -> [UInt8] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        return [UInt8]((try? handle.read(upToCount: count)) ?? Data())
    }
}

public enum EmbeddedPreview {
    /// The 640×480 preview Fuji cameras store as a FlashPix stream split across APP2 segments, ahead of the
    /// main image data. Returns nil when `head` doesn't contain a complete one.
    public static func flashPixJPEG(in head: [UInt8]) -> Data? {
        flashpixExtract(head: Data(head))
    }
}
