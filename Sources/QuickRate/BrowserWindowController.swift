import AppKit
import QuickRateCore

/// A Finder-style grid of the photos matching a filter. Photos can be rated and tagged in bulk, opened in the
/// viewer, revealed in Finder or dragged out to other apps.
final class BrowserWindowController: NSWindowController {
    /// Opens the viewer on a photo, stepping through `photos` (the current matches).
    var onOpen: (([Photo], Photo, PhotoFilter) -> Void)?

    private let library: PhotoLibrary
    private let thumbnails = ThumbnailStore()
    private let filterBar = FilterBarView()
    private let collectionView = ThumbnailCollectionView()
    private let layout = NSCollectionViewFlowLayout()
    private let countLabel = NSTextField(labelWithString: "")
    private let progressLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let messageLabel = NSTextField(labelWithString: "")
    private let sizeSlider = NSSlider(value: 170, minValue: 96, maxValue: 340, target: nil, action: nil)
    private var filter = PhotoFilter()
    private var newestFirst: [Photo] = []
    private var matches: [Photo] = []
    private var refilterScheduled = false
    private var messageTimer: Timer?
    private var keyMonitor: Any?

    private var selectedPhotos: [Photo] {
        collectionView.selectionIndexPaths.map(\.item).sorted().compactMap { matches.indices.contains($0) ? matches[$0] : nil }
    }

    init(library: PhotoLibrary) {
        self.library = library
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Browse"
        window.minSize = NSSize(width: 720, height: 400)
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("Browser")
        super.init(window: window)
        buildLayout(in: window)

        filterBar.onChange = { [weak self] filter in self?.filterChanged(filter) }
        collectionView.onDoubleClick = { [weak self] path in self?.open(at: path.item) }
        collectionView.onSelectionChange = { [weak self] in self?.updateCount() }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handleKey(event) } ? nil : event
        }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(libraryPhotosChanged), name: .libraryPhotosChanged, object: library)
        center.addObserver(self, selector: #selector(libraryMetadataChanged(_:)), name: .libraryMetadataChanged, object: library)
        center.addObserver(self, selector: #selector(scanProgressChanged), name: .libraryScanProgressChanged, object: library)
        center.addObserver(self, selector: #selector(libraryError(_:)), name: .libraryError, object: library)
        center.addObserver(self, selector: #selector(keyStatusChanged), name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(keyStatusChanged), name: NSWindow.didResignKeyNotification, object: window)
        libraryPhotosChanged()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func buildLayout(in window: NSWindow) {
        guard let content = window.contentView else { return }

        layout.minimumInteritemSpacing = 10
        layout.minimumLineSpacing = 14
        layout.sectionInset = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.backgroundColors = [.textBackgroundColor]
        collectionView.register(ThumbnailItem.self, forItemWithIdentifier: ThumbnailItem.identifier)
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: false)
        collectionView.menu = contextMenu()
        updateItemSize()

        let scrollView = NSScrollView()
        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        let bottomBar = NSVisualEffectView()
        bottomBar.material = .headerView
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        countLabel.font = .systemFont(ofSize: 12)
        progressLabel.font = .systemFont(ofSize: 12)
        progressLabel.textColor = .secondaryLabelColor
        messageLabel.font = .systemFont(ofSize: 12, weight: .medium)
        messageLabel.textColor = .systemRed
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sizeSlider.target = self
        sizeSlider.action = #selector(sizeChanged)
        sizeSlider.controlSize = .small
        sizeSlider.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let showInFinder = NSButton(title: "Show in Finder", target: self, action: #selector(showInFinder(_:)))
        let openButton = NSButton(title: "Open", target: self, action: #selector(openSelection(_:)))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let small = NSImageView(image: NSImage(systemSymbolName: "photo", accessibilityDescription: nil) ?? NSImage())
        small.symbolConfiguration = .init(pointSize: 9, weight: .regular)
        let large = NSImageView(image: NSImage(systemSymbolName: "photo", accessibilityDescription: nil) ?? NSImage())
        large.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        let bottomRow = NSStackView(views: [countLabel, spinner, progressLabel, messageLabel, spacer, showInFinder, openButton, small, sizeSlider, large])
        bottomRow.spacing = 8
        bottomRow.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)

        for view in [filterBar, scrollView, bottomBar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.addSubview(bottomRow)
        let topDivider = NSBox()
        topDivider.boxType = .separator
        let bottomDivider = NSBox()
        bottomDivider.boxType = .separator
        for divider in [topDivider, bottomDivider] {
            divider.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(divider)
        }

        NSLayoutConstraint.activate([
            filterBar.topAnchor.constraint(equalTo: content.topAnchor),
            filterBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            filterBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            topDivider.topAnchor.constraint(equalTo: filterBar.bottomAnchor),
            topDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottomDivider.topAnchor.constraint(equalTo: scrollView.bottomAnchor),
            bottomDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bottomDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottomBar.topAnchor.constraint(equalTo: bottomDivider.bottomAnchor),
            bottomBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bottomRow.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            bottomRow.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor),
            bottomRow.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            bottomRow.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor),
        ])
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open", action: #selector(openSelection(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show in Finder", action: #selector(showInFinder(_:)), keyEquivalent: "").target = self
        return menu
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeFirstResponder(collectionView)
        library.scanAll()
    }

    /// Replaces the filter, as when the command bar opens the browser with one.
    func apply(_ filter: PhotoFilter) {
        filterBar.set(filter)
        filterChanged(filter)
    }

    // MARK: Library

    @objc private func libraryPhotosChanged() {
        thumbnails.reset()
        newestFirst = library.photos.sorted { first, second in
            let firstDate = first.date ?? .distantPast, secondDate = second.date ?? .distantPast
            if firstDate != secondDate { return firstDate > secondDate }
            return first.id.localizedStandardCompare(second.id) == .orderedDescending
        }
        window?.subtitle = library.root?.lastPathComponent ?? ""
        refilter(force: true)
        scanProgressChanged()
        if window?.isVisible == true { library.scanAll() }
    }

    @objc private func libraryMetadataChanged(_ notification: Notification) {
        if let ids = notification.userInfo?["ids"] as? Set<String> {
            for path in collectionView.indexPathsForVisibleItems() where matches.indices.contains(path.item) {
                let photo = matches[path.item]
                guard ids.contains(photo.id), let item = collectionView.item(at: path) as? ThumbnailItem else { continue }
                configure(item, with: photo)
            }
        }
        filterBar.setTagChoices(custom: library.customTags)
        scheduleRefilter()
    }

    @objc private func scanProgressChanged() {
        if let progress = library.scanProgress {
            spinner.startAnimation(nil)
            progressLabel.stringValue = "Reading ratings and tags… \(progress.done.formatted()) of \(progress.total.formatted())"
        } else {
            spinner.stopAnimation(nil)
            progressLabel.stringValue = ""
        }
    }

    @objc private func libraryError(_ notification: Notification) {
        guard let message = notification.userInfo?["message"] as? String else { return }
        messageTimer?.invalidate()
        messageLabel.stringValue = message
        messageTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.messageLabel.stringValue = "" }
        }
    }

    @objc private func keyStatusChanged() {
        collectionView.refreshSelectionStyle()
    }

    // MARK: Filtering

    private func filterChanged(_ filter: PhotoFilter) {
        self.filter = filter
        refilter(force: false)
    }

    /// Batches the many metadata updates a scan sends, so the grid doesn't reload for every one.
    private func scheduleRefilter() {
        guard !refilterScheduled else { return }
        refilterScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.refilterScheduled = false
            self.refilter(force: false)
        }
    }

    private func refilter(force: Bool) {
        let updated = newestFirst.filter { filter.matches($0, library.metadata(for: $0)) }
        if force || updated.map(\.id) != matches.map(\.id) {
            let selectedIDs = Set(selectedPhotos.map(\.id))
            matches = updated
            collectionView.reloadData()
            collectionView.selectionIndexPaths = Set(matches.indices.filter { selectedIDs.contains(matches[$0].id) }.map { IndexPath(item: $0, section: 0) })
        }
        updateCount()
    }

    private func updateCount() {
        let total = library.photos.count
        var text = filter.isEmpty ? "\(total.formatted()) photos" : "\(matches.count.formatted()) of \(total.formatted()) photos"
        let selected = collectionView.selectionIndexPaths.count
        if selected > 0 { text += ", \(selected.formatted()) selected" }
        if filter.needsMetadata, library.scanProgress != nil { text += " so far" }
        countLabel.stringValue = text
    }

    // MARK: Actions

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.window === window, !(window?.firstResponder is NSText),
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else { return false }
        if event.keyCode == 36 || event.keyCode == 76 {
            openSelection(nil)
            return true
        }
        if let characters = event.charactersIgnoringModifiers, let digit = Int(characters), (0...5).contains(digit) {
            let targets = selectedPhotos
            if !event.isARepeat, !targets.isEmpty { library.setRating(digit, for: targets) }
            return true
        }
        return false
    }

    private func open(at item: Int) {
        guard matches.indices.contains(item) else { return }
        onOpen?(matches, matches[item], filter)
    }

    @objc func openSelection(_ sender: Any?) {
        if let first = collectionView.selectionIndexPaths.map(\.item).min() {
            open(at: first)
        } else if !matches.isEmpty {
            open(at: 0)
        }
    }

    @objc func showInFinder(_ sender: Any?) {
        let photos = selectedPhotos.isEmpty ? matches : selectedPhotos
        guard !photos.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(photos.flatMap(\.files))
    }

    @objc func toggleTag(_ sender: NSMenuItem) {
        let targets = selectedPhotos
        guard !targets.isEmpty, FinderTag.standard.indices.contains(sender.tag) else { return }
        let tag = FinderTag.standard[sender.tag]
        let allHaveIt = targets.allSatisfy { library.tags(for: $0).contains { $0.matches(tag) } }
        library.changeTags(allHaveIt ? .remove([tag]) : .add([tag]), for: targets)
    }

    @objc func removeAllTags(_ sender: Any?) {
        library.changeTags(.clear, for: selectedPhotos)
    }

    @objc func performFindPanelAction(_ sender: Any?) {
        filterBar.focusSearch()
    }

    // MARK: Thumbnail size

    @objc private func sizeChanged() {
        updateItemSize()
    }

    @objc func zoomIn(_ sender: Any?) {
        sizeSlider.doubleValue = min(sizeSlider.maxValue, sizeSlider.doubleValue * 1.25)
        updateItemSize()
    }

    @objc func zoomOut(_ sender: Any?) {
        sizeSlider.doubleValue = max(sizeSlider.minValue, sizeSlider.doubleValue / 1.25)
        updateItemSize()
    }

    private func updateItemSize() {
        let side = sizeSlider.doubleValue.rounded()
        layout.itemSize = NSSize(width: side, height: side + 42)
    }

    private func configure(_ item: ThumbnailItem, with photo: Photo) {
        item.configure(photo, metadata: library.metadata(for: photo))
        if let image = thumbnails.image(for: photo) {
            item.setImage(image)
            return
        }
        let embedded = library.thumbnail(for: photo)
        // Before the scan reaches a photo its embedded preview isn't known yet; it arrives with the metadata.
        guard embedded != nil || library.isInspected(photo) else { return }
        thumbnails.load(photo, embedded: embedded) { [weak item] image in
            guard let item, item.photoID == photo.id else { return }
            item.setImage(image)
        }
    }
}

extension BrowserWindowController: NSCollectionViewDataSource, NSCollectionViewDelegate {
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        matches.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: ThumbnailItem.identifier, for: indexPath)
        if let item = item as? ThumbnailItem, matches.indices.contains(indexPath.item) {
            configure(item, with: matches[indexPath.item])
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        updateCount()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        updateCount()
    }

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        true
    }

    /// Drags the JPG (or the RAF when there's no JPG), so dropping into an uploader adds each photo once.
    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard matches.indices.contains(indexPath.item) else { return nil }
        return matches[indexPath.item].displayURL as NSURL
    }
}

extension BrowserWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleTag(_:)):
            let targets = selectedPhotos
            guard !targets.isEmpty, FinderTag.standard.indices.contains(item.tag) else { return false }
            let tag = FinderTag.standard[item.tag]
            let count = targets.filter { (library.metadata(for: $0)?.tags ?? []).contains { $0.matches(tag) } }.count
            item.state = count == 0 ? .off : count == targets.count ? .on : .mixed
            return true
        case #selector(removeAllTags(_:)):
            return !selectedPhotos.isEmpty
        case #selector(openSelection(_:)), #selector(showInFinder(_:)):
            return !matches.isEmpty
        default:
            return true
        }
    }
}
