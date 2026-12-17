import AppKit
import PlumeCore

/// Pure adaptive polling policy for `BubbleOverlayMonitor`.
///
/// Running a 30 Hz timer continuously while bubble mode is idle costs ~1,800
/// CPU wakeups/minute even on a single-display laptop where global/local
/// `NSEvent` monitors already deliver hover motion. Restrict 30 Hz polling to
/// active drags, drop to 5 Hz for multi-display follow-cursor, and drop to a
/// 3 s keep-alive check when idle on a single display (or follow-display off).
public enum BubblePollPolicy {
    public enum Mode: Equatable {
        case dragging
        case multiDisplayWatch
        case idleKeepAlive

        public var interval: TimeInterval {
            switch self {
            case .dragging:          return 1.0 / 30.0
            case .multiDisplayWatch: return 0.20
            case .idleKeepAlive:     return 3.0
            }
        }

        public var tolerance: TimeInterval {
            switch self {
            case .dragging:          return 0.008
            case .multiDisplayWatch: return 0.05
            case .idleKeepAlive:     return 0.50
            }
        }

        /// Consecutive interior ticks on another display before teleporting
        /// (~200 ms debounce at 5 Hz).
        public var foreignScreenThreshold: Int {
            switch self {
            case .dragging:          return 5
            case .multiDisplayWatch: return 2
            case .idleKeepAlive:     return 1
            }
        }

        /// Number of timer ticks between fullscreen overlay keep-alive checks (~3 s).
        public var keepAliveTickInterval: Int {
            switch self {
            case .dragging:          return 90
            case .multiDisplayWatch: return 15
            case .idleKeepAlive:     return 1
            }
        }
    }

    public static func mode(isDragging: Bool,
                            screenCount: Int,
                            followActiveDisplay: Bool) -> Mode {
        if isDragging { return .dragging }
        if screenCount > 1 && followActiveDisplay { return .multiDisplayWatch }
        return .idleKeepAlive
    }
}

/// Owns global + local mouse monitors and an adaptive poll timer that keep
/// cross-display drags, Dock hover magnification, active-display following and
/// fullscreen overlay keep-alive running while bubble mode is live.
final class BubbleOverlayMonitor {
    private let screens: ScreenResolver
    private var mouseMonitors: [Any] = []
    /// Adaptive poll timer: 30 Hz during drags (cross-display mouse events can
    /// be dropped by macOS global monitors), 5 Hz for multi-display follow, and
    /// 3 s idle keep-alive otherwise.
    private var mousePoll: Timer?
    private var activePollMode: BubblePollPolicy.Mode?
    private var pollMotion = DisplayHop.PollMotion()
    private var foreignScreenTicks = 0
    /// Periodically check overlay Space membership so collapsed heads and the
    /// titled card stay above newly entered fullscreen Spaces.
    private var overlayKeepAliveTicks = 0
    private var lastHoverMouse: NSPoint?

    var isDragging: () -> Bool = { false }
    var headCentre: () -> NSPoint? = { nil }
    var isAppChipHit: (NSPoint) -> Bool = { _ in false }
    var onAppChipRightClick: (NSPoint) -> Void = { _ in }
    var onDragMove: (NSPoint) -> Void = { _ in }
    var onDragEndFromMonitor: (NSPoint) -> Void = { _ in }
    var onDragEndFromPoll: (NSPoint) -> Void = { _ in }
    var onHoverUpdate: (NSPoint) -> Void = { _ in }
    var onSyncClickThrough: () -> Void = {}
    var onFollowCursorToScreen: (NSScreen) -> Void = { _ in }
    var onOverlayKeepAlive: () -> Void = {}

    init(screens: ScreenResolver) {
        self.screens = screens
    }

    deinit { stop() }

    func start() {
        installMouseMonitors()
        refreshCadence()
    }

    func stop() {
        mousePoll?.invalidate()
        mousePoll = nil
        activePollMode = nil
        pollMotion = DisplayHop.PollMotion()
        foreignScreenTicks = 0
        overlayKeepAliveTicks = 0
        lastHoverMouse = nil
        mouseMonitors.forEach { NSEvent.removeMonitor($0) }
        mouseMonitors.removeAll()
    }

    func resetForeignScreenTicks() {
        foreignScreenTicks = 0
    }

    /// Switch the poll timer to the cheapest cadence that satisfies current
    /// drag / display / preference state. Safe to call repeatedly.
    func refreshCadence() {
        guard !mouseMonitors.isEmpty else { return }
        let desired = BubblePollPolicy.mode(
            isDragging: isDragging(),
            screenCount: screens.screenCount,
            followActiveDisplay: Preferences.bubbleFollowActiveDisplay
        )
        guard desired != activePollMode || mousePoll == nil else { return }
        mousePoll?.invalidate()
        activePollMode = desired
        overlayKeepAliveTicks = 0
        let t = Timer(timeInterval: desired.interval, repeats: true) { [weak self] _ in
            self?.pollMouse()
        }
        t.tolerance = desired.tolerance
        RunLoop.main.add(t, forMode: .common)
        mousePoll = t
    }

    private func installMouseMonitors() {
        guard mouseMonitors.isEmpty else { return }
        // The bubbles float over other apps and the magnification field reaches
        // past every panel, so mouseMoved delivered to a key window is useless.
        // Global mouse monitors need no Accessibility grant — only keyboard ones do.
        //
        // leftMouseDragged + leftMouseUp are load-bearing for multi-display:
        // once the cursor leaves the screen the mouseDown landed on, the chip
        // view stops getting mouseDragged/mouseUp, so the chain freezes at the
        // edge and never completes the hop. The monitors keep feeding the drag.
        // rightMouseDown (local): app-chip menu must work even when a neighbour
        // panel is the sticky hover target and would otherwise swallow the event.
        let moveDrag: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp]
        let rightClick: NSEvent.EventTypeMask = [.rightMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: moveDrag.union(rightClick),
                                                     handler: { [weak self] e in
            guard let self else { return }
            if e.type == .rightMouseDown {
                let p = NSEvent.mouseLocation
                guard self.isAppChipHit(p) else { return }
                self.onAppChipRightClick(p)
                return
            }
            self.handleMonitor(e)
        }) { mouseMonitors.append(g) }

        if let l = NSEvent.addLocalMonitorForEvents(matching: moveDrag.union(rightClick),
                                                    handler: { [weak self] e in
            guard let self else { return e }
            if e.type == .rightMouseDown {
                let p = NSEvent.mouseLocation
                guard self.isAppChipHit(p) else { return e }
                self.onAppChipRightClick(p)
                return nil   // consume — avoid double-firing via the view
            }
            self.handleMonitor(e)
            return e
        }) { mouseMonitors.append(l) }
    }

    private func handleMonitor(_ event: NSEvent) {
        let p = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseUp:
            // Idempotent with the chip's own mouseUp: whichever arrives first wins.
            if isDragging() {
                PlumeTrace.log("  drag mouseUp@\(PlumeTrace.p(p)) via monitor")
                onDragEndFromMonitor(p)
            }
        case .leftMouseDragged:
            if isDragging() { onDragMove(p) }
            cursorMoved(to: p)
        default:
            cursorMoved(to: p)
        }
    }

    /// Cheap enough for every mouse-moved event: it only wakes the loop when the
    /// answer actually changed, so a cursor elsewhere on screen costs nothing.
    private func cursorMoved(to p: NSPoint) {
        lastHoverMouse = p
        onHoverUpdate(p)
    }

    private func pollMouse() {
        guard screens.hasScreens else { return }
        let mode = activePollMode ?? .idleKeepAlive

        if isDragging() {
            let p = NSEvent.mouseLocation
            // Button released on another display never reaches the chip view.
            if NSEvent.pressedMouseButtons & 1 == 0 {
                PlumeTrace.log("  drag mouseUp@\(PlumeTrace.p(p)) via poll")
                onDragEndFromPoll(p)
            } else {
                onDragMove(p)
            }
            return
        }

        if mode == .idleKeepAlive {
            // Single-display or follow-display off: global/local monitors own
            // hover, so idle ticks only check Space keep-alive (~every 3 s).
            onOverlayKeepAlive()
            return
        }

        let p = NSEvent.mouseLocation
        // Only re-pick when the pointer actually moved. Re-sampling every poll
        // against packing centres flipped focus under a still cursor.
        let moved = lastHoverMouse.map { hypot(p.x - $0.x, p.y - $0.y) >= 0.5 } ?? true
        if moved {
            lastHoverMouse = p
            onHoverUpdate(p)
        }
        // A pointer at rest cannot newly reach another display; only a hop
        // already being counted down (`foreignScreenTicks`) needs the
        // stationary ticks.
        let movedSincePoll = pollMotion.moved(to: p)
        if movedSincePoll || foreignScreenTicks > 0 {
            followCursorScreenIfNeeded(mouse: p, threshold: mode.foreignScreenThreshold)
        }
        overlayKeepAliveTicks += 1
        if overlayKeepAliveTicks >= mode.keepAliveTickInterval {
            overlayKeepAliveTicks = 0
            onOverlayKeepAlive()
        }
    }

    /// When the cursor parks on another display, bring the chain — and the
    /// floating card, when open — onto that display. Opt-out via Preferences.
    private func followCursorScreenIfNeeded(mouse: NSPoint, threshold: Int) {
        guard Preferences.bubbleFollowActiveDisplay,
              !isDragging(),
              let head = headCentre() else {
            foreignScreenTicks = 0
            return
        }
        let target = screens.nearest(to: mouse)
        let current = screens.nearest(to: head)
        guard target !== current else {
            foreignScreenTicks = 0
            return
        }
        // Ignore the shared edge strip — x≈0 between two displays was
        // flipping the chain every few pixels.
        guard screens.isInterior(target, contains: mouse, inset: 72) else {
            foreignScreenTicks = 0
            return
        }
        foreignScreenTicks += 1
        if foreignScreenTicks == 1 {
            PlumeTrace.log("  poll: mouse on OTHER screen mouse=\(PlumeTrace.p(mouse)) head=\(PlumeTrace.p(head))")
        }
        guard foreignScreenTicks >= threshold else { return }
        foreignScreenTicks = 0
        PlumeTrace.log("\n===== follow-cursor mouse=\(PlumeTrace.p(mouse)) =====")
        onFollowCursorToScreen(target)
    }
}
