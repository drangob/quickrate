import AppKit
import QuickRateCore

final class ViewerWindowController: NSWindowController {
    private static let emptyMessage = "Insert an SD card, or press ⌘O to open a folder."

    private(set) var root: URL?

    private let pipeline: PreviewPipeline
    private let scrollView = ZoomScrollView()
    private let canvas = ImageCanvasView()
    private let hud = HUDView()
    private let commandBar = CommandBarView()
    private let statusLabel = NSTextField(labelWithString: ViewerWindowController.emptyMessage)
    // Serial, so reads and writes for a photo happen in the order they were asked for.
    private let ratingQueue = DispatchQueue(label: "quickrate.ratings", qos: .userInitiated)

    private var photos: [Photo] = []
    private var index = 0
    private var direction = 1
    private var displayedID: String?
    private var resetZoomOnNextDisplay = true
    private var ratings: [String: Int] = [:]
    private var unratable: Set<String> = []
    private var tags: [String: [FinderTag]] = [:]
    private var metadataLoaded: Set<String> = []
    private var metadataReads: Set<String> = []
    private var keyMonitor: Any?

    private var currentPhoto: Photo? {
        photos.indices.contains(index) ? photos[index] : nil
    }

    init(pipeline: PreviewPipeline) {
        self.pipeline = pipeline
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "QuickRate"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.minSize = NSSize(width: 480, height: 320)
        window.center()
        window.setFrameAutosaveName("Viewer")
        super.init(window: window)
        buildLayout(in: window)

        pipeline.onPreview = { [weak self] photo, preview in self?.previewArrived(photo, preview) }
        pipeline.onFullImage = { [weak self] photo, image in self?.fullImageArrived(photo, image) }
        scrollView.onZoomChanged = { [weak self] in self?.zoomChanged() }
        canvas.onDoubleClick = { [weak self] event in self?.scrollView.toggleZoom(at: event.locationInWindow) }
        commandBar.onRun = { [weak self] text in self?.run(text) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handleKey(event) } ? nil : event
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func buildLayout(in window: NSWindow) {
        guard let content = window.contentView else { return }
        scrollView.frame = content.bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.documentView = canvas
        content.addSubview(scrollView)

        statusLabel.font = .systemFont(ofSize: 15)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(statusLabel)

        hud.translatesAutoresizingMaskIntoConstraints = false
        hud.isHidden = true
        content.addSubview(hud)

        commandBar.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(commandBar)

        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -40),
            hud.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            hud.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            hud.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -32),
            commandBar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            commandBar.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 12),
            commandBar.widthAnchor.constraint(equalToConstant: 540).withPriority(.defaultHigh),
            commandBar.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -32),
        ])
    }

    // MARK: Opening

    func open(_ folder: URL) {
        reset()
        root = folder
        window?.title = folder.lastPathComponent
        statusLabel.stringValue = "Reading \(folder.lastPathComponent)…"
        statusLabel.isHidden = false
        DispatchQueue.global(qos: .userInitiated).async {
            let found = PhotoScanner.scan(folder)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.root == folder else { return }
                self.photosLoaded(found, in: folder)
            }
        }
    }

    func close(message: String) {
        reset()
        commandBar.close()
        window?.title = "QuickRate"
        statusLabel.stringValue = message
        statusLabel.isHidden = false
    }

    private func reset() {
        pipeline.reset()
        root = nil
        photos = []
        index = 0
        displayedID = nil
        ratings = [:]
        unratable = []
        tags = [:]
        metadataLoaded = []
        metadataReads = []
        resetZoomOnNextDisplay = true
        canvas.image = nil
        hud.isHidden = true
        hud.clearMessage()
        window?.subtitle = ""
    }

    private func photosLoaded(_ found: [Photo], in folder: URL) {
        photos = found
        guard !found.isEmpty else {
            statusLabel.stringValue = "No JPEG or RAF files in \(folder.lastPathComponent)."
            return
        }
        statusLabel.isHidden = true
        hud.isHidden = false
        window?.subtitle = "\(found.count) photos"
        showCurrent()
    }

    // MARK: Navigation

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.window === window, !commandBar.isActive, !photos.isEmpty,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else { return false }

        switch event.specialKey {
        case .leftArrow?: move(by: -1); return true
        case .rightArrow?: move(by: 1); return true
        case .home?: jump(to: 0); return true
        case .end?: jump(to: photos.count - 1); return true
        default: break
        }

        if let characters = event.charactersIgnoringModifiers, let digit = Int(characters), (0...5).contains(digit) {
            if !event.isARepeat { setRating(digit) }
            return true
        }
        return false
    }

    private func move(by delta: Int) {
        guard photos.count > 1 else { return }
        direction = delta > 0 ? 1 : -1
        let target = wrapped(index + delta)
        if delta > 0 && target < index {
            hud.flash("Back to the first photo", isError: false)
        } else if delta < 0 && target > index {
            hud.flash("Round to the last photo", isError: false)
        }
        index = target
        showCurrent()
    }

    private func jump(to target: Int) {
        guard photos.indices.contains(target), target != index else { return }
        direction = target > index ? 1 : -1
        index = target
        showCurrent()
    }

    private func wrapped(_ position: Int) -> Int {
        (position % photos.count + photos.count) % photos.count
    }

    private func showCurrent() {
        guard let photo = currentPhoto else { return }
        pipeline.releaseFullImage(unless: photo)
        pipeline.prefetch(prefetchOrder())
        loadMetadata(photo)
        loadMetadata(photos[wrapped(index + direction)])

        if let preview = pipeline.preview(for: photo) {
            display(photo, preview)
        } else {
            canvas.image = nil
            displayedID = nil
        }
        updateHUD()
    }

    /// Biased towards the direction of travel, since that's where the next keypress almost always goes.
    /// Wraps like the arrow keys do, so the first photos are ready when you reach the end.
    private func prefetchOrder() -> [Photo] {
        let d = direction
        var seen = Set<Int>()
        return [0, d, 2 * d, 3 * d, -d, 4 * d, -2 * d]
            .map { wrapped(index + $0) }
            .filter { seen.insert($0).inserted }
            .map { photos[$0] }
    }

    private func display(_ photo: Photo, _ preview: Preview) {
        let sameSize = canvas.frame.size == preview.fullPixelSize
        // Keeping the zoom when flicking between same-sized photos lets you compare focus across a burst.
        let keepZoom = !resetZoomOnNextDisplay && sameSize && !scrollView.isFitted
        resetZoomOnNextDisplay = false
        if !sameSize { canvas.setFrameSize(preview.fullPixelSize) }
        canvas.image = pipeline.fullImage(for: photo) ?? preview.image
        displayedID = photo.id
        scrollView.updateFit(refit: !keepZoom)
        requestFullImageIfNeeded()
    }

    private func previewArrived(_ photo: Photo, _ preview: Preview?) {
        guard photo.id == currentPhoto?.id, displayedID != photo.id else { return }
        if let preview {
            display(photo, preview)
        } else {
            hud.flash("Couldn't read \(photo.displayURL.lastPathComponent)", isError: true)
        }
    }

    private func fullImageArrived(_ photo: Photo, _ image: CGImage) {
        guard photo.id == currentPhoto?.id, displayedID == photo.id else { return }
        canvas.image = image
    }

    // MARK: Zoom

    private func zoomChanged() {
        updateHUD()
        requestFullImageIfNeeded()
    }

    private func requestFullImageIfNeeded() {
        guard let photo = currentPhoto, displayedID == photo.id, let preview = pipeline.preview(for: photo) else { return }
        let backingScale = window?.backingScaleFactor ?? 2
        let previewScale = CGFloat(preview.image.width) / preview.fullPixelSize.width
        if scrollView.magnification * backingScale > previewScale * 1.05 {
            pipeline.requestFullImage(photo)
        }
    }

    @objc func zoomIn(_ sender: Any?) { scrollView.zoom(to: scrollView.magnification * 1.5) }
    @objc func zoomOut(_ sender: Any?) { scrollView.zoom(to: scrollView.magnification / 1.5) }
    @objc func zoomToFit(_ sender: Any?) { scrollView.fit() }
    @objc func zoomToActualSize(_ sender: Any?) { scrollView.zoom(to: scrollView.actualSizeMagnification) }

    // MARK: Commands

    @objc func showCommandBar(_ sender: Any?) { commandBar.present() }
    @objc func showGoTo(_ sender: Any?) { commandBar.present(prefill: "go to ") }

    private func run(_ text: String) -> String? {
        let command: Command
        switch CommandParser.parse(text) {
        case .success(let parsed): command = parsed
        case .failure(let error): return error.message
        }
        guard !photos.isEmpty else { return "No photos are open." }

        switch command {
        case .rate(let rating):
            setRating(rating)
        case .tag(let change):
            changeTags(change)
        case .goTo(let target):
            guard let found = target.index(in: photos) else {
                switch target {
                case .number(let number): return "There's no photo \(number). This folder has \(photos.count)."
                case .name(let name): return "No photo matches “\(name)”."
                }
            }
            jump(to: found)
        }
        return nil
    }

    // MARK: Ratings

    private func loadMetadata(_ photo: Photo) {
        guard !metadataLoaded.contains(photo.id), !metadataReads.contains(photo.id) else { return }
        metadataReads.insert(photo.id)
        let url = photo.displayURL
        ratingQueue.async {
            let rating = Result { try XMPRating.read(url) }
            let fileTags = (try? FinderTags.read(url)) ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self, self.metadataReads.remove(photo.id) != nil else { return }
                self.metadataLoaded.insert(photo.id)
                // A rating or tag set while this read was queued is newer than what the read saw.
                if self.ratings[photo.id] == nil {
                    switch rating {
                    case .success(let value?): self.ratings[photo.id] = value
                    default: self.unratable.insert(photo.id)
                    }
                }
                if self.tags[photo.id] == nil { self.tags[photo.id] = fileTags }
                if photo.id == self.currentPhoto?.id { self.updateHUD() }
            }
        }
    }

    private func setRating(_ rating: Int) {
        guard let photo = currentPhoto else { return }
        if unratable.contains(photo.id) {
            hud.flash("\(photo.name) has no rating field to write to", isError: true)
            return
        }
        let previous = ratings[photo.id]
        ratings[photo.id] = rating
        updateHUD()

        ratingQueue.async {
            var failures: [String] = []
            for file in photo.files {
                do {
                    try XMPRating.write(rating, to: file)
                } catch {
                    failures.append("\(file.pathExtension.uppercased()): \(error.localizedDescription)")
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.ratingWritten(photo, rating: rating, previous: previous, failures: failures)
            }
        }
    }

    private func ratingWritten(_ photo: Photo, rating: Int, previous: Int?, failures: [String]) {
        guard !failures.isEmpty else { return }
        if failures.count == photo.files.count, ratings[photo.id] == rating {
            ratings[photo.id] = previous
        }
        if photo.id == currentPhoto?.id { updateHUD() }
        hud.flash("\(photo.name) — \(failures.joined(separator: "; "))", isError: true)
    }

    // MARK: Tags

    @objc func toggleTag(_ sender: NSMenuItem) {
        guard let photo = currentPhoto, FinderTag.standard.indices.contains(sender.tag) else { return }
        let tag = FinderTag.standard[sender.tag]
        let hasTag = currentTags(of: photo).contains { $0.matches(tag) }
        changeTags(hasTag ? .remove([tag]) : .add([tag]))
    }

    @objc func removeAllTags(_ sender: Any?) {
        changeTags(.clear)
    }

    private func currentTags(of photo: Photo) -> [FinderTag] {
        tags[photo.id] ?? (try? FinderTags.read(photo.displayURL)) ?? []
    }

    private func changeTags(_ change: TagChange) {
        guard let photo = currentPhoto else { return }
        tags[photo.id] = change.applied(to: currentTags(of: photo))
        updateHUD()

        ratingQueue.async {
            var failures: [String] = []
            for file in photo.files {
                do {
                    try FinderTags.update(file, with: change)
                } catch {
                    failures.append("\(file.pathExtension.uppercased()): \(error.localizedDescription)")
                }
            }
            let onDisk = failures.isEmpty ? nil : try? FinderTags.read(photo.displayURL)
            DispatchQueue.main.async { [weak self] in
                guard let self, !failures.isEmpty else { return }
                if let onDisk { self.tags[photo.id] = onDisk }
                if photo.id == self.currentPhoto?.id { self.updateHUD() }
                self.hud.flash("\(photo.name) tags — \(failures.joined(separator: "; "))", isError: true)
            }
        }
    }

    // MARK: HUD

    private func updateHUD() {
        guard let photo = currentPhoto else { return }
        let rating: RatingDisplay
        if let value = ratings[photo.id] {
            rating = value < 0 ? .rejected : .rated(min(value, 5))
        } else {
            rating = unratable.contains(photo.id) ? .unavailable : .loading
        }
        let kinds = photo.files.map { $0.pathExtension.uppercased() }.joined(separator: "+")
        let zoom = scrollView.isFitted ? "Fit" : "\(Int((scrollView.magnification / scrollView.actualSizeMagnification * 100).rounded()))%"
        hud.update(name: photo.name, rating: rating, tags: tags[photo.id] ?? [], detail: "\(index + 1) / \(photos.count)  ·  \(kinds)  ·  \(zoom)")
    }
}

extension ViewerWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let photo = currentPhoto else { return item.action != #selector(toggleTag(_:)) && item.action != #selector(removeAllTags(_:)) }
        if item.action == #selector(toggleTag(_:)), FinderTag.standard.indices.contains(item.tag) {
            let tag = FinderTag.standard[item.tag]
            item.state = (tags[photo.id] ?? []).contains { $0.matches(tag) } ? .on : .off
        }
        return true
    }
}

private extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
