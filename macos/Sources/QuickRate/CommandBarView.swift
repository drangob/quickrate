import AppKit
import QuickRateCore

final class CommandBarView: NSVisualEffectView {
    /// Runs the typed command and returns an error to show, or nil to close the bar.
    var onRun: ((String) -> String?)?

    var isActive: Bool { !isHidden }

    private let field = NSTextField()
    private let rows = NSStackView()
    private let errorLabel = NSTextField(labelWithString: "")
    private var suggestions: [CommandSpec] = []
    private var query = ""
    private var selected = 0

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        isHidden = true

        let icon = NSImageView(image: NSImage(systemSymbolName: "command", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.placeholderString = "rate 4, go to 120…"
        field.cell?.usesSingleLineMode = true
        field.delegate = self

        let fieldRow = NSStackView(views: [icon, field])
        fieldRow.spacing = 8

        let divider = NSBox()
        divider.boxType = .separator

        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 2

        errorLabel.font = .systemFont(ofSize: 12, weight: .medium)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true

        let column = NSStackView(views: [fieldRow, divider, rows, errorLabel])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)

        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
        ] + [fieldRow, divider, rows].map { $0.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -28) })
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func present(prefill: String = "") {
        isHidden = false
        errorLabel.isHidden = true
        field.stringValue = prefill
        query = prefill
        selected = 0
        refresh()
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (prefill as NSString).length, length: 0)
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
        window?.makeFirstResponder(nil)
    }

    private func submit() {
        let text = field.stringValue
        if case .failure(let error) = CommandParser.parse(text) {
            switch error {
            case .empty:
                close()
                return
            case .unknown where !text.trimmingCharacters(in: .whitespaces).contains(" ") && !suggestions.isEmpty:
                complete()
                return
            default:
                break
            }
        }
        if let message = onRun?(text) {
            errorLabel.stringValue = message
            errorLabel.isHidden = false
        } else {
            close()
        }
    }

    private func complete() {
        guard suggestions.indices.contains(selected) else { return }
        field.stringValue = suggestions[selected].name + " "
        query = field.stringValue
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        refresh()
    }

    private func selectSuggestion(_ index: Int) {
        guard !suggestions.isEmpty else { return }
        selected = (index % suggestions.count + suggestions.count) % suggestions.count
        field.stringValue = suggestions[selected].name + " "
        errorLabel.isHidden = true
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        refresh()
    }

    private func refresh() {
        suggestions = CommandParser.suggestions(for: query)
        selected = min(selected, max(0, suggestions.count - 1))
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, spec) in suggestions.enumerated() {
            let row = SuggestionRow(spec: spec, isSelected: index == selected)
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        rows.isHidden = suggestions.isEmpty
    }
}

extension CommandBarView: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        query = field.stringValue
        errorLabel.isHidden = true
        selected = 0
        refresh()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        close()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): submit()
        case #selector(NSResponder.cancelOperation(_:)): close()
        case #selector(NSResponder.insertTab(_:)): complete()
        case #selector(NSResponder.moveUp(_:)): selectSuggestion(selected - 1)
        case #selector(NSResponder.moveDown(_:)): selectSuggestion(selected + 1)
        default: return false
        }
        return true
    }
}

private final class SuggestionRow: NSView {
    init(spec: CommandSpec, isSelected: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.45).cgColor : nil

        let text = NSMutableAttributedString(
            string: spec.usage,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor]
        )
        text.append(NSAttributedString(
            string: "   \(spec.summary)",
            attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]
        ))
        let label = NSTextField(labelWithAttributedString: text)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}
