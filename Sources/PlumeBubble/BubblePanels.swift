import AppKit
import PlumeUI
import QuartzCore

// MARK: - Panels

/// The expanded chat card. `.titled` + `.fullSizeContentView` rather than
/// `.borderless`: that buys system rounded corners, shadow, resizing and a
/// draggable titlebar strip for free (a WKWebView swallows mouse events, so
/// `isMovableByWindowBackground` does nothing on a borderless window).
final class BubbleCardPanel: OverlayPanel {
    var onCancel: (() -> Void)?

    init(contentRect: NSRect) {
        // .nonactivatingPanel is load-bearing for fullscreen overlays: without
        // it, makeKey / app activation yank Plume's Space forward and the card
        // sinks behind Claude Desktop (etc.) while the bubbles — which already
        // use this mask — stay on top.
        super.init(contentRect: contentRect,
                   styleMask: [.titled, .closable, .resizable,
                               .fullSizeContentView, .nonactivatingPanel])
        // The panel is already `.nonactivatingPanel`, so becoming key never
        // activates Plume or pulls the user out of a fullscreen Space; keeping
        // `becomesKeyOnlyIfNeeded = false` ensures clicks anywhere inside the
        // WKWebView reliably receive keyboard focus over fullscreen apps.
        becomesKeyOnlyIfNeeded = false
        title = "Plume"                     // never the contact's name
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        // All three hidden: with fullSizeContentView they float over the page
        // and land right on Messenger's own back/call buttons. Esc, clicking
        // away, or tapping the same bubble again collapses the card.
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        minSize = NSSize(width: 380, height: 420)
    }

    /// Still accept keyboard for the WKWebView composer; nonactivatingPanel
    /// only prevents activating the Plume app / demoting the fullscreen Space.
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// One floating bubble. Borderless and circular; holds no web view, so nothing
/// private is rendered while collapsed.
final class BubblePanel: OverlayPanel {
    init(size: CGFloat) {
        // .nonactivatingPanel: .borderless alone still activates Plume on every
        // mouseDown, yanking focus out of whatever the user was typing in.
        super.init(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                   styleMask: [.borderless, .nonactivatingPanel])
        title = "Plume"
        // The chip casts its own layer shadow with an explicit path: a window
        // shadow is derived from the backing store's alpha once, so it would
        // keep the resting circle's outline while the circle magnifies.
        configureTransparentSurface()
    }
}

/// A thin cord from the open bubble down to the chat card — shows which head
/// owns the window. Ignores mouse so it never steals clicks from the chips.
final class BubbleTetherPanel: OverlayPanel {
    private let tether = TetherView(frame: .zero)
    private var lastFrom: NSPoint?
    private var lastTo: NSPoint?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 8, height: 8),
                   styleMask: [.borderless, .nonactivatingPanel])
        configureTransparentSurface()
        ignoresMouseEvents = true
        contentView = tether
    }

    /// `from` = bubble attachment (screen), `to` = card attachment (screen).
    func update(from: NSPoint, to: NSPoint) {
        if isVisible, let lastFrom, let lastTo,
           abs(lastFrom.x - from.x) < 0.25, abs(lastFrom.y - from.y) < 0.25,
           abs(lastTo.x - to.x) < 0.25, abs(lastTo.y - to.y) < 0.25 {
            return
        }
        lastFrom = from
        lastTo = to

        let pad: CGFloat = 16
        let minX = min(from.x, to.x) - pad
        let minY = min(from.y, to.y) - pad
        let w = max(max(from.x, to.x) - minX + pad, 4)
        let h = max(max(from.y, to.y) - minY + pad, 4)
        let frame = NSRect(x: minX, y: minY, width: w, height: h)
        if self.frame != frame {
            setFrame(frame, display: false)
        }
        tether.setEndpoints(
            start: NSPoint(x: from.x - minX, y: from.y - minY),
            end: NSPoint(x: to.x - minX, y: to.y - minY)
        )
        // Don't orderFront every frame — that reshuffles the bubble stack and
        // can leave heads behind the card. Only assert when first shown.
        if !isVisible { orderFrontRegardless() }
    }

    func hide() {
        lastFrom = nil
        lastTo = nil
        orderOut(nil)
    }
}

/// GPU-accelerated cord using `CAShapeLayer` instead of per-frame CPU `draw(_:)`.
final class TetherView: NSView {
    private let cordLayer = CAShapeLayer()
    private let dotsLayer = CAShapeLayer()

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        cordLayer.fillColor = nil
        cordLayer.lineWidth = 2
        cordLayer.lineCap = .round
        layer?.addSublayer(cordLayer)
        layer?.addSublayer(dotsLayer)
        refreshColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setEndpoints(start: NSPoint, end: NSPoint) {
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let cord = CGMutablePath()
        cord.move(to: start)
        cord.addCurve(to: end,
                      control1: CGPoint(x: start.x, y: mid.y),
                      control2: CGPoint(x: end.x, y: mid.y))

        let dot: CGFloat = 5
        let dots = CGMutablePath()
        dots.addEllipse(in: CGRect(x: start.x - dot / 2, y: start.y - dot / 2, width: dot, height: dot))
        dots.addEllipse(in: CGRect(x: end.x - dot / 2, y: end.y - dot / 2, width: dot, height: dot))

        CATransaction.withoutAnimation {
            cordLayer.path = cord
            dotsLayer.path = dots
        }
    }

    private func refreshColors() {
        withEffectiveAppearance {
            cordLayer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
            dotsLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }
}
