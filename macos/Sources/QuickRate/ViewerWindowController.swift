import AppKit
import QuickRateCore

final class ViewerWindowController: NSWindowController {
    /// Asks the app to open the browser, with a filter to apply or nil to keep the current one.
    var onBrowse: ((PhotoFilter?) -> Void)?
    /// Asks the app to open a folder (or show the folder picker when nil).
    var onOpen: ((URL?) -> Void)?

    private let library: PhotoLibrary
    private let pipeline: PreviewPipeline
    private let scrollView = ZoomScrollView()
    private let canvas = ImageCanvasView()
    private let hud = HUDView()
    private let commandBar = CommandBarView()
    private let statusLabel = NSTextField(labelWithString: PhotoLibrary.emptyMessage)

    /// The photos the arrow keys step through: the whole library, or the browser's matches when opened from there.
    private var sequence: [Photo] = []
    private var filter: PhotoFilter?
    private var index = 0
    private var direction = 1
    private var displayedID: String?
    private var resetZoomOnNextDisplay = true
    private var keyMonitor: Any?

    private var currentPhoto: Photo? {
        sequence.indices.contains(index) ? sequence[index] : nil
    }

    init(library: PhotoLibrary, pipeline: PreviewPipeline) {
        self.library = library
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
        window.isReleasedWhenClosed = false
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

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(libraryPhotosChanged), name: .libraryPhotosChanged, object: library)
        center.addObserver(self, selector: #selector(libraryMetadataChanged(_:)), name: .libraryMetadataChanged, object: library)
        center.addObserver(self, selector: #selector(libraryError(_:)), name: .libraryError, object: library)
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

    // MARK: Library

    @objc private func libraryPhotosChanged() {
        pipeline.reset()
        filter = nil
        sequence = library.photos
        index = 0
        displayedID = nil
        resetZoomOnNextDisplay = true
        canvas.image = nil
        hud.clearMessage()
        window?.title = library.root?.lastPathComponent ?? "QuickRate"

        switch library.status {
        case .empty(let message), .loading(let message):
            commandBar.close()
            statusLabel.stringValue = message
            statusLabel.isHidden = false
            hud.isHidden = true
            window?.subtitle = ""
        case .ready:
            statusLabel.isHidden = true
            hud.isHidden = false
            window?.subtitle = "\(sequence.count) photos"
            showCurrent()
        }
    }

    @objc private func libraryMetadataChanged(_ notification: Notification) {
        guard let photo = currentPhoto, let ids = notification.userInfo?["ids"] as? Set<String>, ids.contains(photo.id) else { return }
        updateHUD()
    }

    @objc private func libraryError(_ notification: Notification) {
        guard let message = notification.userInfo?["message"] as? String else { return }
        hud.flash(message, isError: true)
    }

    /// Steps through `photos` (the browser's matches for `filter`) instead of the whole library.
    func show(_ photos: [Photo], startingAt photo: Photo, filter: PhotoFilter) {
        guard let start = photos.firstIndex(of: photo) else { return }
        if filter.isEmpty {
            self.filter = nil
            sequence = library.photos
            index = sequence.firstIndex(of: photo) ?? 0
        } else {
            self.filter = filter
            sequence = photos
            index = start
            hud.flash("Showing \(photos.count) photos: \(filter.summary). Esc shows all.", isError: false)
        }
        window?.subtitle = "\(sequence.count) photos"
        showCurrent()
        showWindow(nil)
    }

    @objc func showAllPhotos(_ sender: Any?) {
        guard filter != nil else { return }
        let current = currentPhoto
        filter = nil
        sequence = library.photos
        index = current.flatMap { sequence.firstIndex(of: $0) } ?? 0
        window?.subtitle = "\(sequence.count) photos"
        hud.flash("Showing all \(sequence.count) photos", isError: false)
        showCurrent()
    }

    // MARK: Navigation

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.window === window, !commandBar.isActive, !sequence.isEmpty,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else { return false }

        switch event.specialKey {
        case .leftArrow?: move(by: -1); return true
        case .rightArrow?: move(by: 1); return true
        case .home?: jump(to: 0); return true
        case .end?: jump(to: sequence.count - 1); return true
        default: break
        }
        if event.keyCode == 53, filter != nil {
            showAllPhotos(nil)
            return true
        }
        if let characters = event.charactersIgnoringModifiers, let digit = Int(characters), (0...5).contains(digit) {
            if !event.isARepeat, let photo = currentPhoto { library.setRating(digit, for: [photo]) }
            return true
        }
        return false
    }

    private func move(by delta: Int) {
        guard sequence.count > 1 else { return }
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
        guard sequence.indices.contains(target), target != index else { return }
        direction = target > index ? 1 : -1
        index = target
        showCurrent()
    }

    private func wrapped(_ position: Int) -> Int {
        (position % sequence.count + sequence.count) % sequence.count
    }

    private func showCurrent() {
        guard let photo = currentPhoto else { return }
        pipeline.releaseFullImage(unless: photo)
        pipeline.prefetch(prefetchOrder())
        library.load(photo)
        library.load(sequence[wrapped(index + direction)])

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
            .map { sequence[$0] }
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
        if case .browse(let filter) = command {
            onBrowse?(filter)
            return nil
        }
        if case .open(let rawPath) = command {
            if let rawPath {
                let expanded = (rawPath as NSString).expandingTildeInPath
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else {
                    return "Folder not found: \(expanded)"
                }
                onOpen?(URL(fileURLWithPath: expanded, isDirectory: true))
            } else {
                onOpen?(nil)
            }
            return nil
        }
        guard let photo = currentPhoto else { return "No photos are open." }

        switch command {
        case .rate(let rating):
            library.setRating(rating, for: [photo])
        case .tag(let change):
            library.changeTags(change, for: [photo])
        case .goTo(let target):
            guard let found = target.index(in: sequence) else {
                switch target {
                case .number(let number): return "There's no photo \(number). There are \(sequence.count) here."
                case .name(let name): return "No photo matches “\(name)”\(filter == nil ? "" : " in this filtered set")."
                }
            }
            jump(to: found)
        case .browse, .open:
            break
        }
        return nil
    }

    // MARK: Tags

    @objc func toggleTag(_ sender: NSMenuItem) {
        guard let photo = currentPhoto, FinderTag.standard.indices.contains(sender.tag) else { return }
        let tag = FinderTag.standard[sender.tag]
        let hasTag = library.tags(for: photo).contains { $0.matches(tag) }
        library.changeTags(hasTag ? .remove([tag]) : .add([tag]), for: [photo])
    }

    @objc func removeAllTags(_ sender: Any?) {
        guard let photo = currentPhoto else { return }
        library.changeTags(.clear, for: [photo])
    }

    // MARK: HUD

    private func updateHUD() {
        guard let photo = currentPhoto else { return }
        let metadata = library.metadata(for: photo)
        let rating: RatingDisplay
        if let value = metadata?.rating {
            rating = value < 0 ? .rejected : .rated(min(value, 5))
        } else {
            rating = library.isInspected(photo) ? .unavailable : .loading
        }
        let kinds = photo.files.map { $0.pathExtension.uppercased() }.joined(separator: "+")
        let zoom = scrollView.isFitted ? "Fit" : "\(Int((scrollView.magnification / scrollView.actualSizeMagnification * 100).rounded()))%"
        let position = filter.map { "\(index + 1) / \(sequence.count) in \($0.summary)" } ?? "\(index + 1) / \(sequence.count)"
        hud.update(name: photo.name, rating: rating, tags: metadata?.tags ?? [], detail: "\(position)  ·  \(kinds)  ·  \(zoom)")
    }
}

extension ViewerWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(showAllPhotos(_:)) { return filter != nil }
        guard let photo = currentPhoto else { return item.action != #selector(toggleTag(_:)) && item.action != #selector(removeAllTags(_:)) }
        if item.action == #selector(toggleTag(_:)), FinderTag.standard.indices.contains(item.tag) {
            let tag = FinderTag.standard[item.tag]
            item.state = (library.metadata(for: photo)?.tags ?? []).contains { $0.matches(tag) } ? .on : .off
        }
        return true
    }
}

extension NSLayoutConstraint {
    func withPriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
