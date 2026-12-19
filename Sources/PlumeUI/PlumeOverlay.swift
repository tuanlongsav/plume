import AppKit

/// Abstraction implemented by the active overlay presenter (bubble mode) so
/// web, updater and menu-bar modules can coordinate sheets and window levels
/// without importing `PlumeBubble`.
public protocol OverlayHost: AnyObject {
    /// Host window for system sheets (file/photo picker, delete confirm) while
    /// expanded; nil when the overlay card is folded away.
    var sheetHost: NSWindow? { get }

    /// Pause auto-collapse while a sheet or modal panel is presented over the
    /// overlay card, and re-focus the card when it finishes.
    func setModalPresentationActive(_ active: Bool)
}

/// Window level + Space membership for bubbles and the chat card.
///
/// `.statusWindow` / `.floating` sit *below* another app's fullscreen content.
/// `.screenSaver` is what actually stacks above a fullscreen Space.
///
/// Apple's `NSWindow.CollectionBehavior` defines two *separate* mutually
/// exclusive groups:
/// - Fullscreen group: `.fullScreenPrimary`, `.fullScreenAuxiliary`, `.fullScreenNone`
/// - Stage Manager / app group: `.primary`, `.auxiliary`, `.canJoinAllApplications`
///
/// `.fullScreenAuxiliary` and `.canJoinAllApplications` are NOT mutually
/// exclusive — in fact `NSWindow.h` documents `.canJoinAllApplications` as
/// joining fullscreen spaces *"when eligible"*. Without `.fullScreenAuxiliary`,
/// titled resizable panels (`BubbleCardPanel`) are treated as ineligible and
/// can open behind a fullscreen Space on the desktop Space.
public enum PlumeOverlay {
    /// The currently active overlay host (set by bubble mode on show, cleared on hide).
    public static weak var activeHost: OverlayHost?

    /// True while overlay (bubble) mode is active.
    public static var isActive: Bool { activeHost != nil }

    public static let level = NSWindow.Level.screenSaver

    /// One tier above bubbles and card so menus, alerts and update sheets never
    /// open underneath `.screenSaver` panels.
    public static let modalLevel = NSWindow.Level(rawValue: level.rawValue + 1)

    /// Join-all Spaces + fullscreen Space eligibility + Stage Manager overlays.
    public static var collectionBehavior: NSWindow.CollectionBehavior {
        [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .fullScreenDisallowsTiling,
            .stationary,
            .ignoresCycle,
            .canJoinAllApplications,
        ]
    }

    /// Idempotent: avoids rewriting `collectionBehavior` on every keep-alive
    /// tick, which can make WindowServer re-evaluate Space membership mid-use.
    public static func apply(to window: NSWindow) {
        if window.level != level { window.level = level }
        let target = collectionBehavior
        if window.collectionBehavior != target { window.collectionBehavior = target }
        if window.hidesOnDeactivate { window.hidesOnDeactivate = false }
    }

    /// Lift a standalone window (e.g. a call popup) onto the overlay Space tier
    /// when overlay mode is active, without changing its `hidesOnDeactivate`.
    public static func applyIfActive(to window: NSWindow) {
        guard isActive else { return }
        if window.level != level { window.level = level }
        let target = collectionBehavior
        if window.collectionBehavior != target { window.collectionBehavior = target }
    }

    /// Lift an alert or utility progress panel *above* `.screenSaver` overlays
    /// and onto the active fullscreen Space whenever overlay mode is active.
    public static func applyModalIfActive(to window: NSWindow, alwaysLift: Bool = false) {
        guard isActive || alwaysLift else { return }
        if window.level != modalLevel { window.level = modalLevel }
        let target = collectionBehavior
        if window.collectionBehavior != target { window.collectionBehavior = target }
        if window.hidesOnDeactivate { window.hidesOnDeactivate = false }
    }
}

/// Raises AppKit menu windows above Plume's `.screenSaver` bubbles. Without
/// this, `NSMenu.popUp` opens at `.popUpMenu` (~101) and is invisible under
/// the chain — which looks exactly like "right-click does nothing".
///
/// Over another app's fullscreen Space there is a second trap: Plume is not
/// the active app (bubble panels never activate it, by design), so AppKit
/// orders a menu window onto Plume's own desktop Space. Raising its level
/// there does nothing for the user, who only saw the menu after going back
/// to the desktop. A window already ordered onto the wrong Space keeps that
/// association until it is ordered out, so a stranded menu window is ordered
/// out and back in after it gets the overlay's Space behaviour — the same
/// remedy `BubbleCardCoordinator` uses for the card.
public final class ChipMenuLift: NSObject, NSMenuDelegate {
    /// NSMenu.delegate is weak; this keeps the one stateless instance alive.
    public static let shared = ChipMenuLift()

    public func menuWillOpen(_ menu: NSMenu) {
        ChipMenuLift.elevateOpenMenus()
        // The menu window usually appears only after this returns; another
        // pass once it is on screen. Event tracking runs its own run-loop
        // mode, so schedule there explicitly.
        ChipMenuLift.elevateSoon()
    }

    /// Menus Plume does not create — WebKit's context menu in the chat card,
    /// AppKit's text-field menus — have no delegate of ours. While bubble mode
    /// is up, lift every menu as it starts tracking. Installed once; costs
    /// nothing between menus.
    public static func observeAllMenus() {
        _ = observer
    }

    private static let observer: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
    ) { _ in
        guard PlumeOverlay.isActive else { return }
        elevateOpenMenus()
        elevateSoon()
    }

    private static func elevateSoon() {
        RunLoop.main.perform(inModes: [.eventTracking, .common]) {
            elevateOpenMenus()
        }
    }

    public static func elevateOpenMenus() {
        let target = PlumeOverlay.modalLevel
        let behavior = PlumeOverlay.collectionBehavior
        for window in NSApp.windows where isTrackingMenuWindow(window) {
            // Also on hidden menu windows AppKit keeps for reuse: one that
            // already carries the overlay behaviour is ordered in on the
            // right Space to begin with.
            if window.level != target { window.level = target }
            if window.collectionBehavior != behavior { window.collectionBehavior = behavior }
            if window.hidesOnDeactivate { window.hidesOnDeactivate = false }
            // Never order in a menu window that is not showing a menu: that
            // would put an empty menu frame on screen.
            guard window.isVisible else { continue }
            if needsSpaceReattach(isVisible: window.isVisible, isOnActiveSpace: window.isOnActiveSpace) {
                window.orderOut(nil)
            }
            window.orderFrontRegardless()
        }
    }

    /// A visible menu window that is not on the Space the user is looking at
    /// was ordered onto Plume's desktop Space, not over the fullscreen app.
    public static func needsSpaceReattach(isVisible: Bool, isOnActiveSpace: Bool) -> Bool {
        isVisible && !isOnActiveSpace
    }

    /// Match AppKit popup/submenu tracking windows without touching unrelated
    /// windows whose class name happens to contain "Menu".
    public static func isTrackingMenuWindow(_ window: NSWindow) -> Bool {
        let lvl = window.level.rawValue
        if lvl == NSWindow.Level.popUpMenu.rawValue
            || lvl == NSWindow.Level.tornOffMenu.rawValue {
            return true
        }
        let name = window.className
        return name.contains("MenuWindow") || name.contains("ContextMenu")
    }
}
