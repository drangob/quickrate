import AppKit
import QuickRateCore

/// One cell of the browser grid, styled like Finder's icon view: a grey square behind the selected thumbnail
/// and a blue pill behind its name.
final class ThumbnailItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("ThumbnailItem")

    private(set) var photoID: String?
    private let thumbBackground = NSView()
    private let thumbView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")

    override func loadView() {
        view = NSView()

        thumbBackground.wantsLayer = true
        thumbBackground.layer?.cornerRadius = 6
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.alignment = .center
        nameLabel.font = .systemFont(ofSize: 12)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.wantsLayer = true
        nameLabel.layer?.cornerRadius = 4
        infoLabel.alignment = .center

        for subview in [thumbBackground, thumbView, nameLabel, infoLabel] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            thumbBackground.topAnchor.constraint(equalTo: view.topAnchor),
            thumbBackground.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            thumbBackground.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            thumbBackground.heightAnchor.constraint(equalTo: thumbBackground.widthAnchor),
            thumbView.topAnchor.constraint(equalTo: thumbBackground.topAnchor, constant: 6),
            thumbView.leadingAnchor.constraint(equalTo: thumbBackground.leadingAnchor, constant: 6),
            thumbView.trailingAnchor.constraint(equalTo: thumbBackground.trailingAnchor, constant: -6),
            thumbView.bottomAnchor.constraint(equalTo: thumbBackground.bottomAnchor, constant: -6),
            nameLabel.topAnchor.constraint(equalTo: thumbBackground.bottomAnchor, constant: 4),
            nameLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            nameLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor),
            infoLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            infoLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            infoLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor),
        ])
    }

    func configure(_ photo: Photo, metadata: PhotoMetadata?) {
        if photoID != photo.id { thumbView.image = nil }
        photoID = photo.id
        nameLabel.stringValue = " \(photo.name) "
        infoLabel.attributedStringValue = Self.info(metadata)
        updateSelection()
    }

    func setImage(_ image: NSImage?) {
        thumbView.image = image
    }

    override var isSelected: Bool {
        didSet { updateSelection() }
    }

    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { updateSelection() }
    }

    private func updateSelection() {
        let selected = isSelected || highlightState == .forSelection
        let isKey = collectionView?.window?.isKeyWindow == true && collectionView?.window?.firstResponder === collectionView
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            thumbBackground.layer?.backgroundColor = selected ? NSColor.unemphasizedSelectedContentBackgroundColor.cgColor : nil
            let pill = isKey ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor
            nameLabel.layer?.backgroundColor = selected ? pill.cgColor : nil
        }
        nameLabel.textColor = selected && isKey ? .alternateSelectedControlTextColor : .labelColor
    }

    private static func info(_ metadata: PhotoMetadata?) -> NSAttributedString {
        let result = NSMutableAttributedString()
        guard let metadata else { return result }
        let stars = max(metadata.rating ?? 0, 0)
        if stars > 0 {
            result.append(NSAttributedString(string: String(repeating: "★", count: stars), attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.systemYellow,
            ]))
        }
        for tag in metadata.tags where tag.color != .none {
            result.append(NSAttributedString(string: " ●", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: tag.color.displayColor,
            ]))
        }
        let custom = metadata.tags.filter { $0.color == .none }.map(\.name)
        if !custom.isEmpty {
            result.append(NSAttributedString(string: " " + custom.joined(separator: ", "), attributes: [
                .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        return result
    }
}

/// Adds what NSCollectionView lacks: double-click reporting, and shift-click selecting every item between the
/// last clicked one and this one, as in Finder's list view.
final class ThumbnailCollectionView: NSCollectionView {
    var onDoubleClick: ((IndexPath) -> Void)?
    var onSelectionChange: (() -> Void)?
    private var anchor: IndexPath?

    override func mouseDown(with event: NSEvent) {
        let path = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        if event.modifierFlags.contains(.shift), let path, let anchor, anchor != path {
            window?.makeFirstResponder(self)
            let range = min(anchor.item, path.item)...max(anchor.item, path.item)
            selectionIndexPaths = Set(range.map { IndexPath(item: $0, section: 0) })
            onSelectionChange?()
            return
        }
        let wasSelected = path.map(selectionIndexPaths.contains) ?? false
        super.mouseDown(with: event)
        if let path { anchor = path }
        // Clicking a photo inside a multiple selection keeps the selection so it can be dragged; if the button
        // came up without a drag, narrow it to that photo as Finder does.
        if let path, wasSelected, event.modifierFlags.intersection([.shift, .command]).isEmpty,
           selectionIndexPaths.count > 1, NSApp.currentEvent?.type == .leftMouseUp {
            selectionIndexPaths = [path]
            onSelectionChange?()
        }
        if event.clickCount == 2, let path { onDoubleClick?(path) }
    }

    override func reloadData() {
        anchor = nil
        super.reloadData()
    }

    override func becomeFirstResponder() -> Bool {
        defer { refreshSelectionStyle() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { refreshSelectionStyle() }
        return super.resignFirstResponder()
    }

    func refreshSelectionStyle() {
        for item in visibleItems() {
            item.isSelected = item.isSelected
        }
    }
}

/// Decoded thumbnails for the browser, made from the small previews the library read off the card.
@MainActor
final class ThumbnailStore {
    static let pixelSize = 512

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 300 * 1024 * 1024
        return cache
    }()
    private var waiting: [String: [(NSImage?) -> Void]] = [:]
    private var generation = 0
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func image(for photo: Photo) -> NSImage? {
        cache.object(forKey: photo.id as NSString)
    }

    /// `embedded` is the preview the library read off the card; without one the file itself is asked for a thumbnail.
    func load(_ photo: Photo, embedded: EmbeddedThumbnail?, completion: @escaping (NSImage?) -> Void) {
        if let cached = image(for: photo) {
            completion(cached)
            return
        }
        if waiting[photo.id] != nil {
            waiting[photo.id]?.append(completion)
            return
        }
        waiting[photo.id] = [completion]
        let generation = self.generation
        let size = Self.pixelSize
        queue.addOperation {
            let cgImage = embedded.flatMap { $0.render(maxPixelSize: size) }
                ?? ImageDecoder.thumbnail(photo.displayURL, maxPixelSize: size)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                var image: NSImage?
                if let cgImage {
                    let decoded = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    self.cache.setObject(decoded, forKey: photo.id as NSString, cost: cgImage.width * cgImage.height * 4)
                    image = decoded
                }
                self.waiting.removeValue(forKey: photo.id)?.forEach { $0(image) }
            }
        }
    }

    func reset() {
        generation += 1
        queue.cancelAllOperations()
        waiting = [:]
        cache.removeAllObjects()
    }
}
