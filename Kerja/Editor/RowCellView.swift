import AppKit
import OutlineCore

@MainActor
protocol RowCellDelegate: AnyObject {
    func rowCell(_ cell: RowCellView, didChangeText text: String)
    /// Returns whether the command was handled.
    func rowCell(_ cell: RowCellView, perform command: RowCommand) -> Bool
    func rowCellDidToggleDisclosure(_ cell: RowCellView)
    func rowCellDidClickBullet(_ cell: RowCellView)
}

/// One row of the outline: disclosure arrow, bullet or checkbox, and the text.
final class RowCellView: NSTableCellView, NSTextViewDelegate, RowTextViewKeyHandling {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("RowCell")
    private static let indentWidth: CGFloat = 22

    let rowTextView = RowTextView.make()
    weak var delegate: RowCellDelegate?
    private(set) var nodeID: UUID?

    private let disclosure = NSButton()
    private let bullet = NSButton()
    private var leading: NSLayoutConstraint?
    private var isCompleted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        for (button, action) in [(disclosure, #selector(toggleDisclosure)), (bullet, #selector(clickBullet))] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
            button.target = self
            button.action = action
            button.refusesFirstResponder = true
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
        }
        disclosure.contentTintColor = .tertiaryLabelColor

        rowTextView.delegate = self
        rowTextView.keyHandler = self
        addSubview(rowTextView)

        let leading = disclosure.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
        self.leading = leading
        let firstLineCenter = RowStyle.verticalPadding + RowStyle.lineHeight / 2
        NSLayoutConstraint.activate([
            leading,
            disclosure.widthAnchor.constraint(equalToConstant: 16),
            disclosure.centerYAnchor.constraint(equalTo: topAnchor, constant: firstLineCenter),
            bullet.leadingAnchor.constraint(equalTo: disclosure.trailingAnchor),
            bullet.widthAnchor.constraint(equalToConstant: 20),
            bullet.centerYAnchor.constraint(equalTo: disclosure.centerYAnchor),
            rowTextView.leadingAnchor.constraint(equalTo: bullet.trailingAnchor, constant: 4),
            rowTextView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            rowTextView.topAnchor.constraint(equalTo: topAnchor, constant: RowStyle.verticalPadding),
            rowTextView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -RowStyle.verticalPadding),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RowCellView is created in code")
    }

    func configure(node: OutlineNode, depth: Int, hasChildren: Bool) {
        nodeID = node.id
        isCompleted = node.isCompleted
        leading?.constant = 12 + CGFloat(depth) * Self.indentWidth

        disclosure.isHidden = !hasChildren
        disclosure.image = symbol(node.isCollapsed ? "chevron.right" : "chevron.down", size: 9)

        switch node.kind {
        case .bullet:
            bullet.image = symbol("circle.fill", size: 6)
            bullet.contentTintColor = node.isCollapsed && hasChildren ? .labelColor : .secondaryLabelColor
        case .task:
            bullet.image = symbol(node.isCompleted ? "checkmark.circle.fill" : "circle", size: 13)
            bullet.contentTintColor = node.isCompleted ? .controlAccentColor : .secondaryLabelColor
        }

        if rowTextView.string != node.text {
            rowTextView.string = node.text
        }
        restyle()
    }

    private func restyle() {
        guard let storage = rowTextView.textStorage else { return }
        RowStyle.apply(to: storage, isCompleted: isCompleted)
        rowTextView.typingAttributes = RowStyle.baseAttributes(isCompleted: isCompleted)
        rowTextView.invalidateIntrinsicContentSize()
    }

    private func symbol(_ name: String, size: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .semibold))
    }

    @objc private func toggleDisclosure() {
        delegate?.rowCellDidToggleDisclosure(self)
    }

    @objc private func clickBullet() {
        delegate?.rowCellDidClickBullet(self)
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        restyle()
        delegate?.rowCell(self, didChangeText: rowTextView.string)
    }

    // MARK: RowTextViewKeyHandling

    func rowTextView(_ view: RowTextView, handle command: RowCommand) -> Bool {
        delegate?.rowCell(self, perform: command) ?? false
    }
}
