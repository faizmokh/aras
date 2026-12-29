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
    /// How far a ring that just closed has turned into a tick: 0 for a ring,
    /// 1 for a tick, and in between while the tick pops into place.
    private var badge: CGFloat = 0
    private var badgeStart: CFTimeInterval?
    private static let badgeDuration: CFTimeInterval = 0.3
    /// The count that was shown, while the new one rolls up into its place.
    private var roll: (from: String, start: CFTimeInterval)?
    private static let rollDuration: CFTimeInterval = 0.25

    private static func fraction(of meta: RowMeta) -> CGFloat? {
        guard let progress = meta.progress, progress.total > 0 else { return nil }
        return min(CGFloat(progress.completed) / CGFloat(progress.total), 1)
    }

    /// `animated` is for a change to the row the view already shows: the ring
    /// fills to its new place while the count rolls, a ring that closes turns
    /// into a tick, and a capsule that comes, goes or changes fades.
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
            let now = CACurrentMediaTime()
            fill = (shownFraction, target, now)
            // The tick waits for the ring to close.
            badge = 0
            if let from = old.progress.map(Self.count), let to = new.progress.map(Self.count), from != to {
                roll = (from, now)
            }
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.stepFill() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fillTimer = timer
        } else {
            shownFraction = target
        }
        if moves, old.due == nil, new.due != nil {
            // A date that was just set comes in from the margin.
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = 8
            slide.toValue = 0
            slide.isAdditive = true
            slide.duration = 0.2
            slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            layer?.add(slide, forKey: "slide")
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0
            appear.toValue = 1
            appear.duration = 0.16
            appear.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(appear, forKey: "appear")
        } else if moves, old.due != new.due || old.hiddenCount != new.hiddenCount || (old.progress == nil) != (new.progress == nil) {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.15
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "meta")
        }
    }

    private static func count(_ progress: (completed: Int, total: Int)) -> String {
        "\(progress.completed)/\(progress.total)"
    }

    /// One frame of the ring filling, then of the tick if the ring closed,
    /// with the count rolling beside them.
    private func stepFill() {
        let now = CACurrentMediaTime()
        if let fill {
            let t = min((now - fill.start) / Self.fillDuration, 1)
            // Ease out.
            let eased = 1 - pow(1 - t, 3)
            shownFraction = fill.from + (fill.to - fill.from) * eased
            if t >= 1 {
                self.fill = nil
                if fill.to >= 1 {
                    badgeStart = now
                }
            }
        }
        if let badgeStart {
            badge = min((now - badgeStart) / Self.badgeDuration, 1)
            if badge >= 1 {
                self.badgeStart = nil
            }
        }
        if let roll, now - roll.start >= Self.rollDuration {
            self.roll = nil
        }
        needsDisplay = true
        if fill == nil, badgeStart == nil, roll == nil {
            stopFill()
        }
    }

    /// Ends whatever is moving, with everything where it was going.
    private func stopFill() {
        fillTimer?.invalidate()
        fillTimer = nil
        if let fill {
            shownFraction = fill.to
            self.fill = nil
        }
        badgeStart = nil
        roll = nil
        badge = (Self.fraction(of: meta) ?? 0) >= 1 ? 1 : 0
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
            pieces.append(.progress(Self.count(progress), fraction: shownFraction))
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
                if badge < 1 {
                    track.stroke()
                }
                if fraction > 0, badge < 1 {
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
                if badge > 0 {
                    drawTick(in: ring.insetBy(dx: -1.25, dy: -1.25))
                }
                let textX = x + Self.ringSize + Self.ringGap
                if let roll {
                    // The old count leaves upwards as the new one comes from below.
                    let t = min((CACurrentMediaTime() - roll.start) / Self.rollDuration, 1)
                    let eased = 1 - pow(1 - t, 3)
                    NSGraphicsContext.saveGraphicsState()
                    NSRect(x: textX, y: top, width: width, height: Self.height).clip()
                    draw(roll.from, color: RowStyle.secondaryText.withAlphaComponent(1 - eased), at: textX, top: top - 9 * eased)
                    draw(text, color: RowStyle.secondaryText.withAlphaComponent(eased), at: textX, top: top + 9 * (1 - eased))
                    NSGraphicsContext.restoreGraphicsState()
                } else {
                    draw(text, color: RowStyle.secondaryText, at: textX, top: top)
                }
            }
            x += width + Self.gap
        }
    }

    /// A ring that is full is a solid disc with a tick in it. The disc pops
    /// in a little large and settles, and the tick is drawn across it last.
    private func drawTick(in box: NSRect) {
        let grow = min(badge / 0.7, 1) - 1
        let scale = 1 + 2.7 * pow(grow, 3) + 1.7 * pow(grow, 2)
        let radius = box.width / 2 * scale
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: box.midX - radius, y: box.midY - radius, width: 2 * radius, height: 2 * radius)).fill()

        let drawn = (badge - 0.4) / 0.6
        guard drawn > 0 else { return }
        let unit = box.width / 12
        let points = [(3.3, 6.2), (5.2, 8.1), (8.7, 4.1)].map { NSPoint(x: box.minX + $0.0 * unit, y: box.minY + $0.1 * unit) }
        let down = hypot(points[1].x - points[0].x, points[1].y - points[0].y)
        let up = hypot(points[2].x - points[1].x, points[2].y - points[1].y)
        let length = drawn * (down + up)
        let tick = NSBezierPath()
        tick.move(to: points[0])
        if length <= down {
            let part = length / down
            tick.line(to: NSPoint(x: points[0].x + (points[1].x - points[0].x) * part, y: points[0].y + (points[1].y - points[0].y) * part))
        } else {
            let part = (length - down) / up
            tick.line(to: points[1])
            tick.line(to: NSPoint(x: points[1].x + (points[2].x - points[1].x) * part, y: points[1].y + (points[2].y - points[1].y) * part))
        }
        tick.lineWidth = 1.6
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        NSColor.white.setStroke()
        tick.stroke()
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
