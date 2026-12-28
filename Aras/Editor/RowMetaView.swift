import AppKit

/// What stands at a row's right edge: a task's due date, then progress through
/// the tasks under the row or the number of rows a collapsed one hides.
struct RowMeta: Equatable {
    struct Due: Equatable {
        enum Tone {
            case late
            case today
            case later
        }

        var text: String
        var tone: Tone
    }

    var due: Due?
    var progress: (completed: Int, total: Int)?
    var hiddenCount: Int?

    var isEmpty: Bool {
        due == nil && progress == nil && hiddenCount == nil
    }

    /// The same in words, for VoiceOver.
    var spoken: String {
        var parts: [String] = []
        if let due {
            parts.append(due.tone == .late ? "Due \(due.text), overdue" : "Due \(due.text)")
        }
        if let progress {
            parts.append("\(progress.completed) of \(progress.total) done")
        }
        if let hiddenCount {
            parts.append(hiddenCount == 1 ? "1 row hidden" : "\(hiddenCount) rows hidden")
        }
        return parts.joined(separator: ", ")
    }

    static func == (lhs: RowMeta, rhs: RowMeta) -> Bool {
        lhs.due == rhs.due && lhs.hiddenCount == rhs.hiddenCount
            && lhs.progress?.completed == rhs.progress?.completed && lhs.progress?.total == rhs.progress?.total
    }
}

/// Draws a row's meta so each kind can be told by its shape: a date in a
/// tinted capsule, progress as a ring before its count, and hidden rows as a
/// grey chip.
final class RowMetaView: NSView {
    private(set) var meta = RowMeta()

    /// How much of the ring is drawn filled, which runs after `meta`'s own
    /// fraction while the ring fills or empties.
    private var shownFraction: CGFloat = 0
    private var fill: (from: CGFloat, to: CGFloat, start: CFTimeInterval)?
    private var fillTimer: Timer?
    private static let fillDuration: CFTimeInterval = 0.35

    private static func fraction(of meta: RowMeta) -> CGFloat? {
        guard let progress = meta.progress, progress.total > 0 else { return nil }
        return min(CGFloat(progress.completed) / CGFloat(progress.total), 1)
    }

    /// `animated` is for a change to the row the view already shows: the ring
    /// fills to its new place and a capsule that comes, goes or changes fades.
    func set(_ new: RowMeta, animated: Bool) {
        guard new != meta else { return }
        let old = meta
        meta = new
        invalidateIntrinsicContentSize()
        needsDisplay = true
        setAccessibilityLabel(new.spoken)
        setAccessibilityElement(!new.isEmpty)

        let moves = animated && window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let target = Self.fraction(of: new) ?? 0
        stopFill()
        if moves, let before = Self.fraction(of: old), Self.fraction(of: new) != nil, before != target {
            fill = (shownFraction, target, CACurrentMediaTime())
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.stepFill() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fillTimer = timer
        } else {
            shownFraction = target
        }
        if moves, old.due != new.due || old.hiddenCount != new.hiddenCount || (old.progress == nil) != (new.progress == nil) {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.15
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "meta")
        }
    }

    private func stepFill() {
        guard let fill else { return stopFill() }
        let t = min((CACurrentMediaTime() - fill.start) / Self.fillDuration, 1)
        // Ease out.
        let eased = 1 - pow(1 - t, 3)
        shownFraction = fill.from + (fill.to - fill.from) * eased
        needsDisplay = true
        if t >= 1 {
            stopFill()
        }
    }

    private func stopFill() {
        fillTimer?.invalidate()
        fillTimer = nil
        if let fill {
            shownFraction = fill.to
            self.fill = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopFill()
        }
    }

    private static let height: CGFloat = 18
    private static let capsulePadding: CGFloat = 7
    private static let gap: CGFloat = 8
    private static let ringSize: CGFloat = 12
    private static let ringGap: CGFloat = 5

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityRole(.staticText)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RowMetaView is created in code")
    }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(pieces.reduce(0) { $0 + $1.width } + Self.gap * CGFloat(max(pieces.count - 1, 0))), height: Self.height)
    }

    private enum Piece {
        case capsule(String, RowMeta.Due.Tone)
        case progress(String, fraction: CGFloat)

        var text: String {
            switch self {
            case .capsule(let text, _), .progress(let text, _): text
            }
        }

        @MainActor var width: CGFloat {
            let textWidth = ceil(NSAttributedString(string: text, attributes: [.font: RowStyle.metaFont]).size().width)
            switch self {
            case .capsule: return textWidth + 2 * RowMetaView.capsulePadding
            case .progress: return RowMetaView.ringSize + RowMetaView.ringGap + textWidth
            }
        }
    }

    private var pieces: [Piece] {
        var pieces: [Piece] = []
        if let due = meta.due {
            pieces.append(.capsule(due.text, due.tone))
        }
        if let progress = meta.progress, progress.total > 0 {
            pieces.append(.progress("\(progress.completed)/\(progress.total)", fraction: shownFraction))
        }
        if let hiddenCount = meta.hiddenCount {
            pieces.append(.capsule("\(hiddenCount)", .later))
        }
        return pieces
    }

    override func draw(_ dirtyRect: NSRect) {
        var x: CGFloat = 0
        let top = floor((bounds.height - Self.height) / 2)
        for piece in pieces {
            let width = piece.width
            switch piece {
            case .capsule(let text, let tone):
                let (fill, ink): (NSColor, NSColor) = switch tone {
                case .late: (RowStyle.urgentText.withAlphaComponent(0.14), RowStyle.urgentText)
                case .today: (NSColor.controlAccentColor.withAlphaComponent(0.13), RowStyle.accentText)
                case .later: (RowStyle.chip, RowStyle.secondaryText)
                }
                fill.setFill()
                let capsule = NSRect(x: x, y: top, width: width, height: Self.height)
                NSBezierPath(roundedRect: capsule, xRadius: Self.height / 2, yRadius: Self.height / 2).fill()
                draw(text, color: ink, at: x + Self.capsulePadding, top: top)
            case .progress(let text, let fraction):
                let ring = NSRect(x: x, y: top + (Self.height - Self.ringSize) / 2, width: Self.ringSize, height: Self.ringSize)
                    .insetBy(dx: 1.25, dy: 1.25)
                let track = NSBezierPath(ovalIn: ring)
                track.lineWidth = 2.5
                RowStyle.track.setStroke()
                track.stroke()
                if fraction > 0 {
                    // From twelve o'clock, clockwise. The view's y axis points down.
                    let arc = NSBezierPath()
                    arc.appendArc(
                        withCenter: NSPoint(x: ring.midX, y: ring.midY), radius: ring.width / 2,
                        startAngle: -90, endAngle: -90 + 360 * min(fraction, 1)
                    )
                    arc.lineWidth = 2.5
                    NSColor.controlAccentColor.setStroke()
                    arc.stroke()
                }
                draw(text, color: RowStyle.secondaryText, at: x + Self.ringSize + Self.ringGap, top: top)
            }
            x += width + Self.gap
        }
    }

    private func draw(_ text: String, color: NSColor, at x: CGFloat, top: CGFloat) {
        let string = NSAttributedString(string: text, attributes: [.font: RowStyle.metaFont, .foregroundColor: color])
        let size = string.size()
        string.draw(at: NSPoint(x: x, y: top + (Self.height - size.height) / 2))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
