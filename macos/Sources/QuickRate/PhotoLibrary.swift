import AppKit
import QuickRateCore

extension Notification.Name {
    /// The open folder, its photo list or its status changed.
    static let libraryPhotosChanged = Notification.Name("QuickRateLibraryPhotosChanged")
    /// Ratings, tags or thumbnails changed for the photo ids in `userInfo["ids"]`.
    static let libraryMetadataChanged = Notification.Name("QuickRateLibraryMetadataChanged")
    static let libraryScanProgressChanged = Notification.Name("QuickRateLibraryScanProgressChanged")
    /// A write failed; `userInfo["message"]` says why.
    static let libraryError = Notification.Name("QuickRateLibraryError")
}

/// The open card's photos plus everything read from or written to them, shared by the viewer and the browser.
@MainActor
final class PhotoLibrary {
    enum Status: Equatable {
        case empty(String)
        case loading(String)
        case ready
    }

    static let emptyMessage = "Insert an SD card, or press ⌘O to open a folder."
    private static let scanBatchSize = 40

    private(set) var root: URL?
    private(set) var photos: [Photo] = []
    private(set) var status: Status = .empty(PhotoLibrary.emptyMessage)
    private(set) var scanProgress: (done: Int, total: Int)?

    private var metadata: [String: PhotoMetadata] = [:]
    private var thumbnails: [String: EmbeddedThumbnail] = [:]
    private var inspected: Set<String> = []
    private var pendingReads: Set<String> = []
    // Values set in this session are newer than anything a queued read saw, so reads never overwrite them.
    private var ratingsSetHere: Set<String> = []
    private var tagsSetHere: Set<String> = []
    private var generation = 0
    private var scanToken: ScanToken?
    private var wantsFullScan = false

    // Serial, so writes reach the card in the order they were made.
    private let writeQueue = DispatchQueue(label: "quickrate.writes", qos: .userInitiated)
    private let readQueue = DispatchQueue(label: "quickrate.reads", qos: .userInitiated)
    private let scanQueue = DispatchQueue(label: "quickrate.scan", qos: .utility)

    // MARK: Opening

    func open(_ folder: URL) {
        reset()
        root = folder
        status = .loading("Reading \(folder.lastPathComponent)…")
        post(.libraryPhotosChanged)
        let generation = self.generation
        DispatchQueue.global(qos: .userInitiated).async {
            let found = PhotoScanner.scan(folder)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                self.photos = found
                self.status = found.isEmpty ? .empty("No JPEG or RAF files in \(folder.lastPathComponent).") : .ready
                self.post(.libraryPhotosChanged)
                if self.wantsFullScan { self.scanAll() }
            }
        }
    }

    func close(message: String) {
        reset()
        status = .empty(message)
        post(.libraryPhotosChanged)
    }

    private func reset() {
        generation += 1
        scanToken?.cancel()
        scanToken = nil
        scanProgress = nil
        root = nil
        photos = []
        metadata = [:]
        thumbnails = [:]
        inspected = []
        pendingReads = []
        ratingsSetHere = []
        tagsSetHere = []
    }

    // MARK: Reading

    func metadata(for photo: Photo) -> PhotoMetadata? {
        metadata[photo.id]
    }

    func isInspected(_ photo: Photo) -> Bool {
        inspected.contains(photo.id)
    }

    func thumbnail(for photo: Photo) -> EmbeddedThumbnail? {
        thumbnails[photo.id]
    }

    /// Every custom (uncoloured) tag seen so far, for the browser's tag filters.
    var customTags: [FinderTag] {
        var seen: [FinderTag] = []
        for tags in metadata.values.map(\.tags) {
            for tag in tags where tag.color == .none && !seen.contains(where: { $0.matches(tag) }) {
                seen.append(tag)
            }
        }
        return seen.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Reads one photo ahead of the bulk scan, for the viewer.
    func load(_ photo: Photo) {
        guard !inspected.contains(photo.id), pendingReads.insert(photo.id).inserted else { return }
        let generation = self.generation
        readQueue.async {
            let inspection = PhotoInspector.inspect(photo)
            DispatchQueue.main.async { [weak self] in self?.apply([(photo, inspection)], generation: generation) }
        }
    }

    /// Reads every photo once in the background, so filters can see ratings and tags. Results arrive in batches.
    func scanAll() {
        wantsFullScan = true
        guard scanToken == nil, status == .ready else { return }
        let todo = photos.filter { !inspected.contains($0.id) }
        guard !todo.isEmpty else { return }

        let token = ScanToken()
        scanToken = token
        scanProgress = (photos.count - todo.count, photos.count)
        post(.libraryScanProgressChanged)
        let generation = self.generation
        let batchSize = Self.scanBatchSize
        scanQueue.async {
            var batch: [(Photo, PhotoInspection)] = []
            for (position, photo) in todo.enumerated() {
                if token.isCancelled { return }
                batch.append((photo, PhotoInspector.inspect(photo)))
                if batch.count == batchSize || position == todo.count - 1 {
                    let finished = batch
                    batch = []
                    DispatchQueue.main.async { [weak self] in self?.apply(finished, generation: generation) }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanToken === token else { return }
                self.scanToken = nil
                self.scanProgress = nil
                self.post(.libraryScanProgressChanged)
            }
        }
    }

    private func apply(_ results: [(Photo, PhotoInspection)], generation: Int) {
        guard generation == self.generation else { return }
        var changed: Set<String> = []
        for (photo, inspection) in results {
            pendingReads.remove(photo.id)
            guard inspected.insert(photo.id).inserted else { continue }
            var merged = metadata[photo.id] ?? inspection.metadata
            if !ratingsSetHere.contains(photo.id) { merged.rating = inspection.metadata.rating }
            if !tagsSetHere.contains(photo.id) { merged.tags = inspection.metadata.tags }
            metadata[photo.id] = merged
            if let thumbnail = inspection.thumbnail { thumbnails[photo.id] = thumbnail }
            changed.insert(photo.id)
        }
        if let progress = scanProgress {
            scanProgress = (min(progress.done + results.count, progress.total), progress.total)
            post(.libraryScanProgressChanged)
        }
        if !changed.isEmpty { post(.libraryMetadataChanged, ids: changed) }
    }

    // MARK: Writing

    func setRating(_ rating: Int, for targets: [Photo]) {
        let unratable = targets.filter { inspected.contains($0.id) && metadata[$0.id]?.rating == nil }
        if !unratable.isEmpty {
            let who = unratable.count == 1 ? unratable[0].name : "\(unratable.count) photos"
            report("\(who) \(unratable.count == 1 ? "has" : "have") no rating field to write to")
        }
        let unratableIDs = Set(unratable.map(\.id))
        let ratable = targets.filter { !unratableIDs.contains($0.id) }
        guard !ratable.isEmpty else { return }

        var previous: [String: Int?] = [:]
        for photo in ratable {
            previous[photo.id] = metadata[photo.id]?.rating
            var updated = metadata[photo.id] ?? PhotoMetadata(rating: nil, tags: [])
            updated.rating = rating
            metadata[photo.id] = updated
            ratingsSetHere.insert(photo.id)
        }
        post(.libraryMetadataChanged, ids: Set(ratable.map(\.id)))

        let generation = self.generation
        writeQueue.async {
            var failures: [(photo: Photo, errors: [String])] = []
            for photo in ratable {
                let errors = photo.files.compactMap { file -> String? in
                    do {
                        try XMPRating.write(rating, to: file)
                        return nil
                    } catch {
                        return "\(file.pathExtension.uppercased()): \(error.localizedDescription)"
                    }
                }
                if !errors.isEmpty { failures.append((photo, errors)) }
            }
            guard !failures.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                for failure in failures where failure.errors.count == failure.photo.files.count {
                    guard self.metadata[failure.photo.id]?.rating == rating else { continue }
                    self.metadata[failure.photo.id]?.rating = previous[failure.photo.id] ?? nil
                    self.ratingsSetHere.remove(failure.photo.id)
                }
                self.post(.libraryMetadataChanged, ids: Set(failures.map(\.photo.id)))
                self.report(Self.describe(failures, action: "rate"))
            }
        }
    }

    /// Tags as they stand now, reading the file directly if the photo hasn't been read yet.
    func tags(for photo: Photo) -> [FinderTag] {
        metadata[photo.id]?.tags ?? (try? FinderTags.read(photo.displayURL)) ?? []
    }

    func changeTags(_ change: TagChange, for targets: [Photo]) {
        guard !targets.isEmpty else { return }
        for photo in targets {
            var updated = metadata[photo.id] ?? PhotoMetadata(rating: nil, tags: tags(for: photo))
            updated.tags = change.applied(to: updated.tags)
            metadata[photo.id] = updated
            tagsSetHere.insert(photo.id)
        }
        post(.libraryMetadataChanged, ids: Set(targets.map(\.id)))

        let generation = self.generation
        writeQueue.async {
            var failures: [(photo: Photo, errors: [String])] = []
            var onDisk: [String: [FinderTag]] = [:]
            for photo in targets {
                let errors = photo.files.compactMap { file -> String? in
                    do {
                        try FinderTags.update(file, with: change)
                        return nil
                    } catch {
                        return "\(file.pathExtension.uppercased()): \(error.localizedDescription)"
                    }
                }
                if !errors.isEmpty {
                    failures.append((photo, errors))
                    onDisk[photo.id] = try? FinderTags.read(photo.displayURL)
                }
            }
            guard !failures.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                for (id, tags) in onDisk { self.metadata[id]?.tags = tags }
                self.post(.libraryMetadataChanged, ids: Set(failures.map(\.photo.id)))
                self.report(Self.describe(failures, action: "tag"))
            }
        }
    }

    private static func describe(_ failures: [(photo: Photo, errors: [String])], action: String) -> String {
        let shown = failures.prefix(3).map { "\($0.photo.name) (\($0.errors.joined(separator: "; ")))" }
        let more = failures.count > 3 ? " and \(failures.count - 3) more" : ""
        return "Couldn't \(action) \(shown.joined(separator: ", "))\(more)"
    }

    // MARK: Notifications

    private func report(_ message: String) {
        NotificationCenter.default.post(name: .libraryError, object: self, userInfo: ["message": message])
    }

    private func post(_ name: Notification.Name, ids: Set<String>? = nil) {
        NotificationCenter.default.post(name: name, object: self, userInfo: ids.map { ["ids": $0] })
    }
}

private final class ScanToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
