import AppKit
import XDMCore

/// The progress of one download. Every connection fills a stretch of its own.
@MainActor
final class SegmentBar: NSView {
    private struct Look: Equatable {
        var segments: [Activity.Segment] = []
        var tint = NSColor.controlAccentColor
        var isVague = false
    }
    private var look = Look() { didSet { if look != oldValue { needsDisplay = true } } }
    var isOnAccent = false { didSet { if isOnAccent != oldValue { needsDisplay = true } } }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 6) }

    func show(_ item: Item, _ activity: Activity?) {
        var new = Look()
        switch item.state {
        case .paused, .queued: new.tint = .tertiaryLabelColor
        case .failed: new.tint = .systemRed
        case .finishing: new.tint = .systemGreen
        default: break
        }
        if item.state == .finishing, let done = activity?.finishing {
            new.segments = [.init(start: 0, filled: done, end: 1, isActive: true)]
        } else if let activity, item.state == .downloading {
            new.segments = activity.segments
            new.isVague = activity.fraction == nil
        } else if let total = item.total, total > 0, item.received > 0 {
            new.segments = [.init(start: 0, filled: min(1, Double(item.received) / Double(total)), end: 1, isActive: false)]
        }
        look = new
        setAccessibilityValue(activity?.fraction.map { "\(Int($0 * 100)) %" })
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2, tint = isOnAccent ? NSColor.white : look.tint
        let track = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        (isOnAccent ? NSColor.white.withAlphaComponent(0.3) : NSColor.quaternaryLabelColor).setFill()
        track.fill()
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        if look.isVague {
            tint.withAlphaComponent(0.45).setFill()
            bounds.fill()
        } else {
            tint.setFill()
            for s in look.segments where s.filled > s.start {
                NSRect(x: s.start * bounds.width, y: 0, width: max(1, (s.filled - s.start) * bounds.width), height: bounds.height).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .progressIndicator }
}
