import AppKit
import QuickRateCore

enum RatingDisplay {
    case loading
    case rated(Int)
    case rejected
    case unavailable
}

final class HUDView: NSVisualEffectView {
    private let nameLabel = HUDView.label(size: 13, weight: .semibold)
    private let starsLabel = HUDView.label(size: 17, weight: .regular)
    private let tagsLabel = HUDView.label(size: 13, weight: .medium)
    private let detailLabel = HUDView.label(size: 12, weight: .regular, color: .secondaryLabelColor)
    private let messageLabel = HUDView.label(size: 12, weight: .medium)
    private var messageTimer: Timer?

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true

        let row = NSStackView(views: [nameLabel, starsLabel, tagsLabel, detailLabel])
        row.spacing = 14
        messageLabel.isHidden = true
        let column = NSStackView(views: [row, messageLabel])
        column.orientation = .vertical
        column.spacing = 4
        column.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(name: String, rating: RatingDisplay, tags: [FinderTag], detail: String) {
        nameLabel.stringValue = name
        starsLabel.attributedStringValue = Self.stars(for: rating)
        tagsLabel.attributedStringValue = Self.tags(tags)
        tagsLabel.isHidden = tags.isEmpty
        detailLabel.stringValue = detail
    }

    func flash(_ message: String, isError: Bool) {
        messageTimer?.invalidate()
        messageLabel.stringValue = message
        messageLabel.textColor = isError ? .systemRed : .labelColor
        messageLabel.isHidden = false
        messageTimer = Timer.scheduledTimer(withTimeInterval: isError ? 5 : 2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.messageLabel.isHidden = true }
        }
    }

    func clearMessage() {
        messageTimer?.invalidate()
        messageLabel.isHidden = true
    }

    /// Colour tags show as dots, as in Finder; custom tags show their name.
    private static func tags(_ tags: [FinderTag]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, tag) in tags.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: " ")) }
            if tag.color == .none {
                result.append(NSAttributedString(string: tag.name, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]))
            } else {
                result.append(NSAttributedString(string: "●", attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: tag.color.displayColor]))
            }
        }
        return result
    }

    private static func stars(for rating: RatingDisplay) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: 17)
        switch rating {
        case .rated(let value):
            let result = NSMutableAttributedString()
            result.append(NSAttributedString(string: String(repeating: "★", count: value), attributes: [.font: font, .foregroundColor: NSColor.systemYellow]))
            result.append(NSAttributedString(string: String(repeating: "☆", count: max(0, 5 - value)), attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]))
            return result
        case .loading:
            return NSAttributedString(string: "☆☆☆☆☆", attributes: [.font: font, .foregroundColor: NSColor.quaternaryLabelColor])
        case .rejected:
            return NSAttributedString(string: "Rejected", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.systemRed])
        case .unavailable:
            return NSAttributedString(string: "Can't rate", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor])
        }
    }

    private static func label(size: CGFloat, weight: NSFont.Weight, color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingMiddle
        return label
    }
}

extension TagColor {
    var displayColor: NSColor {
        switch self {
        case .none: .secondaryLabelColor
        case .gray: .systemGray
        case .green: .systemGreen
        case .purple: .systemPurple
        case .blue: .systemBlue
        case .yellow: .systemYellow
        case .red: .systemRed
        case .orange: .systemOrange
        }
    }
}
