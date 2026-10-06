import AppKit
import QuickRateCore

/// The browser's row of filter controls: rating, Finder tags, file kind and a name search.
final class FilterBarView: NSVisualEffectView {
    var onChange: ((PhotoFilter) -> Void)?

    private enum RatingMode: Int, CaseIterable {
        case any, unrated, atLeast, exactly, atMost

        var title: String {
            switch self {
            case .any: "Any rating"
            case .unrated: "Unrated"
            case .atLeast: "At least"
            case .exactly: "Exactly"
            case .atMost: "At most"
            }
        }
    }

    private let ratingMode = NSPopUpButton()
    private let stars = NSLevelIndicator()
    private let tagButtons = NSStackView()
    private let tagMatch = NSPopUpButton()
    private let kind = NSPopUpButton()
    private let search = NSSearchField()
    private var tagChoices: [FinderTag] = []
    private var knownCustomTags: [FinderTag] = []
    private var selectedTags: [FinderTag] = []

    init() {
        super.init(frame: .zero)
        material = .headerView
        blendingMode = .withinWindow

        ratingMode.addItems(withTitles: RatingMode.allCases.map(\.title))
        ratingMode.target = self
        ratingMode.action = #selector(controlChanged)

        stars.levelIndicatorStyle = .rating
        stars.minValue = 0
        stars.maxValue = 5
        stars.doubleValue = 3
        stars.isEditable = true
        stars.target = self
        stars.action = #selector(starsChanged)
        stars.widthAnchor.constraint(equalToConstant: 76).isActive = true

        tagButtons.spacing = 4
        tagMatch.addItems(withTitles: ["Any of these", "All of these"])
        tagMatch.target = self
        tagMatch.action = #selector(controlChanged)

        kind.addItems(withTitles: ["All files", "With RAF", "JPG only", "RAF only"])
        kind.target = self
        kind.action = #selector(controlChanged)

        search.placeholderString = "Name"
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(controlChanged)
        search.widthAnchor.constraint(equalToConstant: 160).isActive = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [
            Self.caption("Rating"), ratingMode, stars, Self.divider(),
            Self.caption("Tags"), tagButtons, tagMatch, Self.divider(),
            kind, spacer, search,
        ])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        rebuildTagButtons(force: true)
        updateVisibility()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Adds toggles for custom tags found on the card, after the seven colours.
    func setTagChoices(custom: [FinderTag]) {
        knownCustomTags = custom
        rebuildTagButtons(force: false)
    }

    private func rebuildTagButtons(force: Bool) {
        let extra = selectedTags.filter { $0.color == .none && !knownCustomTags.contains(where: $0.matches) }
        let choices = FinderTag.standard + knownCustomTags + extra
        guard force || choices != tagChoices else { return }
        tagChoices = choices
        tagButtons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, tag) in choices.enumerated() {
            let button = tag.color == .none ? Self.textToggle(tag.name) : Self.colourToggle(tag)
            button.tag = index
            button.target = self
            button.action = #selector(tagToggled(_:))
            button.state = selectedTags.contains(where: tag.matches) ? .on : .off
            tagButtons.addArrangedSubview(button)
        }
    }

    func set(_ filter: PhotoFilter) {
        switch filter.rating {
        case .any: ratingMode.selectItem(at: RatingMode.any.rawValue)
        case .unrated: ratingMode.selectItem(at: RatingMode.unrated.rawValue)
        case .atLeast(let value): ratingMode.selectItem(at: RatingMode.atLeast.rawValue); stars.integerValue = value
        case .exactly(let value): ratingMode.selectItem(at: RatingMode.exactly.rawValue); stars.integerValue = value
        case .atMost(let value): ratingMode.selectItem(at: RatingMode.atMost.rawValue); stars.integerValue = value
        }
        selectedTags = filter.tags
        rebuildTagButtons(force: true)
        tagMatch.selectItem(at: filter.tagMatch == .any ? 0 : 1)
        kind.selectItem(at: PhotoFilter.Kind.allCases.firstIndex(of: filter.kind) ?? 0)
        search.stringValue = filter.name
        updateVisibility()
    }

    func focusSearch() {
        window?.makeFirstResponder(search)
    }

    private var filter: PhotoFilter {
        let value = max(1, stars.integerValue)
        let rating: PhotoFilter.Rating
        switch RatingMode(rawValue: ratingMode.indexOfSelectedItem) ?? .any {
        case .any: rating = .any
        case .unrated: rating = .unrated
        case .atLeast: rating = .atLeast(value)
        case .exactly: rating = .exactly(value)
        case .atMost: rating = .atMost(value)
        }
        return PhotoFilter(
            rating: rating,
            tags: selectedTags,
            tagMatch: tagMatch.indexOfSelectedItem == 1 ? .all : .any,
            kind: PhotoFilter.Kind.allCases[max(0, kind.indexOfSelectedItem)],
            name: search.stringValue.trimmingCharacters(in: .whitespaces)
        )
    }

    @objc private func starsChanged() {
        if stars.integerValue < 1 { stars.integerValue = 1 }
        if ratingMode.indexOfSelectedItem == RatingMode.any.rawValue || ratingMode.indexOfSelectedItem == RatingMode.unrated.rawValue {
            ratingMode.selectItem(at: RatingMode.atLeast.rawValue)
        }
        controlChanged()
    }

    @objc private func tagToggled(_ sender: NSButton) {
        guard tagChoices.indices.contains(sender.tag) else { return }
        let tag = tagChoices[sender.tag]
        if sender.state == .on {
            if !selectedTags.contains(where: tag.matches) { selectedTags.append(tag) }
        } else {
            selectedTags.removeAll { $0.matches(tag) }
        }
        controlChanged()
    }

    @objc private func controlChanged() {
        updateVisibility()
        onChange?(filter)
    }

    private func updateVisibility() {
        let mode = RatingMode(rawValue: ratingMode.indexOfSelectedItem) ?? .any
        stars.isHidden = mode == .any || mode == .unrated
        tagMatch.isHidden = selectedTags.count < 2
    }

    private static func caption(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        return label
    }

    private static func divider() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        box.widthAnchor.constraint(equalToConstant: 1).isActive = true
        box.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return box
    }

    private static func colourToggle(_ tag: FinderTag) -> NSButton {
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular).applying(.init(paletteColors: [tag.color.displayColor]))
        let button = NSButton()
        button.setButtonType(.toggle)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: "circle", accessibilityDescription: tag.name)?.withSymbolConfiguration(config)
        button.alternateImage = NSImage(systemSymbolName: "circle.inset.filled", accessibilityDescription: tag.name)?.withSymbolConfiguration(config)
        button.toolTip = tag.name
        return button
    }

    private static func textToggle(_ name: String) -> NSButton {
        let button = NSButton(title: name, target: nil, action: nil)
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .recessed
        button.controlSize = .small
        return button
    }
}
