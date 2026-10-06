import AppKit
import QuickRateCore

struct Preview {
    let image: CGImage
    let fullPixelSize: CGSize
}

/// Keeps screen-sized previews for the photos around the current one in memory, loading them in the
/// background in priority order, plus one full-resolution image for zooming in on the current photo.
@MainActor
final class PreviewPipeline {
    var onPreview: ((Photo, Preview?) -> Void)?
    var onFullImage: ((Photo, CGImage) -> Void)?

    let maxPixelSize: Int
    private let cache: PreviewCache
    private let capacity = 9
    private var previews: [String: Preview] = [:]
    private var recency: [String] = []
    private var inFlight: [String: Operation] = [:]
    private var full: (id: String, image: CGImage)?
    private var fullInFlight: (id: String, operation: Operation)?

    // Two loads at once keeps the card busy without the current photo queueing behind a long backlog.
    private let previewQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private let fullQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(cache: PreviewCache, maxPixelSize: Int) {
        self.cache = cache
        self.maxPixelSize = maxPixelSize
    }

    static func screenPixelSize() -> Int {
        let edges = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }
        return Int(min(edges.max() ?? 3000, 4096))
    }

    func preview(for photo: Photo) -> Preview? {
        previews[photo.id]
    }

    func fullImage(for photo: Photo) -> CGImage? {
        full?.id == photo.id ? full?.image : nil
    }

    func reset() {
        previewQueue.cancelAllOperations()
        fullQueue.cancelAllOperations()
        inFlight = [:]
        previews = [:]
        recency = []
        full = nil
        fullInFlight = nil
    }

    /// `wanted` is in priority order, with the photo on screen first.
    func prefetch(_ wanted: [Photo]) {
        let wantedIDs = Set(wanted.map(\.id))
        for (id, operation) in inFlight where !wantedIDs.contains(id) {
            operation.cancel()
            inFlight[id] = nil
        }
        for (rank, photo) in wanted.enumerated() where previews[photo.id] == nil {
            let priority: Operation.QueuePriority = rank == 0 ? .veryHigh : rank < 3 ? .high : .normal
            if let operation = inFlight[photo.id] {
                operation.queuePriority = priority
            } else {
                enqueuePreview(photo, priority: priority)
            }
        }
        evict(keeping: wantedIDs)
    }

    func requestFullImage(_ photo: Photo) {
        guard full?.id != photo.id, fullInFlight?.id != photo.id, let preview = previews[photo.id] else { return }
        fullInFlight?.operation.cancel()
        let url = photo.displayURL
        let size = Int(max(preview.fullPixelSize.width, preview.fullPixelSize.height))
        let operation = BlockOperation()
        // Weak avoids a retain cycle; rebinding it strongly keeps the operation alive for the identity check on
        // the main queue, which can run after the queue has finished with it and the pipeline has moved on.
        operation.addExecutionBlock { [weak operation] in
            guard let operation, !operation.isCancelled, let image = ImageDecoder.decode(url, maxPixelSize: size) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.fullInFlight?.operation === operation else { return }
                self.fullInFlight = nil
                self.full = (photo.id, image)
                self.onFullImage?(photo, image)
            }
        }
        fullInFlight = (photo.id, operation)
        fullQueue.addOperation(operation)
    }

    func releaseFullImage(unless photo: Photo) {
        if full?.id != photo.id { full = nil }
        if let pending = fullInFlight, pending.id != photo.id {
            pending.operation.cancel()
            fullInFlight = nil
        }
    }

    private func enqueuePreview(_ photo: Photo, priority: Operation.QueuePriority) {
        let cache = self.cache
        let size = maxPixelSize
        let url = photo.displayURL
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation] in
            guard let operation, !operation.isCancelled else { return }
            var preview: Preview?
            var needsStoring = false
            if let fullPixelSize = ImageDecoder.orientedPixelSize(of: url) {
                if let cached = cache.load(for: url, maxPixelSize: size) {
                    preview = Preview(image: cached, fullPixelSize: fullPixelSize)
                } else if let decoded = ImageDecoder.decode(url, maxPixelSize: size) {
                    preview = Preview(image: decoded, fullPixelSize: fullPixelSize)
                    needsStoring = true
                }
            }
            DispatchQueue.main.async { [weak self] in self?.finishPreview(photo, preview, operation) }
            if needsStoring, let preview { cache.store(preview.image, for: url, maxPixelSize: size) }
        }
        operation.queuePriority = priority
        inFlight[photo.id] = operation
        previewQueue.addOperation(operation)
    }

    private func finishPreview(_ photo: Photo, _ preview: Preview?, _ operation: Operation) {
        guard inFlight[photo.id] === operation else { return }
        inFlight[photo.id] = nil
        if let preview {
            previews[photo.id] = preview
            recency.removeAll { $0 == photo.id }
            recency.append(photo.id)
        }
        onPreview?(photo, preview)
    }

    private func evict(keeping wanted: Set<String>) {
        var index = 0
        while previews.count > capacity, index < recency.count {
            let id = recency[index]
            if wanted.contains(id) {
                index += 1
            } else {
                previews[id] = nil
                recency.remove(at: index)
            }
        }
    }
}
