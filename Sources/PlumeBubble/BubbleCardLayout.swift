import CoreGraphics
import Foundation

/// Pure sizing and screen-placement geometry for the floating bubble card.
/// Extracted from `ChatBubbleController` so every viewport floor, docked-row
/// lane reservation and screen clamp is shared and unit-testable.
public enum BubbleCardLayout {
    /// Portrait by default — deep enough for roughly fifteen to twenty messages.
    public static let cardSize = CGSize(width: 440, height: 760)
    /// The picker is a list, not a page — it does not inherit the conversation width.
    public static let pickerSize = CGSize(width: 384, height: 620)
    /// Messenger drops the conversation from the DOM below ~900px (Caprine
    /// #1718). The bubble card must be at least this wide so theatre/forward
    /// overlays centre on the same viewport the user sees.
    public static let messengerFloor: CGFloat = 920
    /// Uniform breathing room on all four sides of the card.
    public static let inset: CGFloat = 6

    /// Clamp a card frame origin onto `visible`, reserving the docked-row lane
    /// above the card and snapping to whole points so the card never shimmers.
    public static func clampedOrigin(_ origin: CGPoint,
                                     cardSize size: CGSize,
                                     visible: CGRect,
                                     peakDiameter: CGFloat) -> CGPoint {
        let lane = peakDiameter + 8
        let x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8).rounded()
        let y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - lane).rounded()
        return CGPoint(x: x, y: y)
    }

    /// Position the card below `head`, right-aligned on the right half of the
    /// screen and left-aligned on the left half, then clamped onto `visible`.
    public static func cardOrigin(under head: CGPoint,
                                  cardSize size: CGSize,
                                  visible: CGRect,
                                  canvas: CGFloat,
                                  peakDiameter: CGFloat) -> CGPoint {
        let rawX = head.x > visible.midX
            ? head.x + canvas / 2 - size.width
            : head.x - canvas / 2
        let rawY = head.y - canvas / 2 - 10 - size.height
        return clampedOrigin(CGPoint(x: rawX, y: rawY),
                             cardSize: size, visible: visible, peakDiameter: peakDiameter)
    }

    /// Content size for showing a conversation thread (respecting `messengerFloor`).
    public static func threadContentSize(saved: CGSize?,
                                         minSize: CGSize,
                                         visible: CGRect,
                                         peakDiameter: CGFloat) -> CGSize {
        let base = saved ?? cardSize
        let lane = peakDiameter + 10
        return CGSize(
            width: min(max(base.width, messengerFloor, minSize.width), visible.width - 16),
            height: min(max(base.height, minSize.height), visible.height - lane)
        )
    }

    /// Content size for showing the native conversation picker.
    public static func pickerContentSize(visible: CGRect, canvas: CGFloat) -> CGSize {
        CGSize(
            width: min(pickerSize.width, visible.width - 16),
            height: min(pickerSize.height, visible.height - canvas - 28)
        )
    }

    /// Content size when Messenger's photo theatre expands the card.
    public static func theaterContentSize(minSize: CGSize,
                                          visible: CGRect,
                                          peakDiameter: CGFloat) -> CGSize {
        let lane = peakDiameter + 12
        let pad: CGFloat = 10
        return CGSize(
            width: max(minSize.width, visible.width - pad * 2),
            height: max(minSize.height, visible.height - lane - pad)
        )
    }

    /// Frame origin for the expanded photo-theatre card.
    public static func theaterOrigin(frameSize: CGSize,
                                     visible: CGRect,
                                     peakDiameter: CGFloat) -> CGPoint {
        let lane = peakDiameter + 12
        return CGPoint(
            x: (visible.minX + (visible.width - frameSize.width) / 2).rounded(),
            y: (visible.maxY - lane - frameSize.height).rounded()
        )
    }

    /// Restored content size when exiting photo theatre.
    public static func restoredTheaterSize(saved: CGSize,
                                           minSize: CGSize,
                                           visible: CGRect,
                                           peakDiameter: CGFloat) -> CGSize {
        let lane = peakDiameter + 10
        return CGSize(
            width: min(max(saved.width, minSize.width), visible.width - 16),
            height: min(max(saved.height, minSize.height), visible.height - lane)
        )
    }
}

/// Pure Space/visibility decision rules for the floating bubble card so
/// fullscreen edge cases (off-Space toggle, forced Space re-attachment and
/// transient `resignKey` bounces right after open) are unit-tested cleanly.
public enum BubbleCardVisibility {
    /// The card may only take the shared web view out of its own content
    /// view. Once bubble mode ends the main window owns it again, and a late
    /// teardown detaching it from there left that window blank.
    public static func cardOwnsWebView(webViewSuperview: AnyObject?,
                                       cardContent: AnyObject?) -> Bool {
        guard let webViewSuperview, let cardContent else { return false }
        return webViewSuperview === cardContent
    }

    /// Grace period after opening during which a fullscreen app or Space
    /// transition may bounce `windowDidResignKey` even though the user did not
    /// click away.
    public static let resignKeyGraceWindow: CFTimeInterval = 0.40

    /// Clicking the currently shown bubble toggles the card closed ONLY when
    /// the card is actually visible to the user on the active Space (not stuck
    /// on another Space or mid-fade at near-zero alpha).
    public static func shouldToggleCollapse(toggle: Bool,
                                            isExpanded: Bool,
                                            isVisible: Bool,
                                            isOnActiveSpace: Bool,
                                            alphaValue: CGFloat,
                                            isSameTarget: Bool) -> Bool {
        toggle && isExpanded && isVisible && isOnActiveSpace && alphaValue > 0.5 && isSameTarget
    }

    /// A window that is ordered in (`isVisible`) on another Space does not jump
    /// onto an active fullscreen Space via `orderFrontRegardless()` alone — it
    /// must be ordered out and re-ordered in on the current Space.
    public static func needsSpaceReattach(isVisible: Bool, isOnActiveSpace: Bool) -> Bool {
        isVisible && !isOnActiveSpace
    }

    /// Suppress spurious auto-collapse when `windowDidResignKey` fires right
    /// after opening over a fullscreen app, or while the pointer is still on
    /// the card/chain during the settle window.
    public static func shouldIgnoreResignKey(openedAt: CFTimeInterval,
                                             now: CFTimeInterval,
                                             pointerInsideCardOrChain: Bool,
                                             graceWindow: CFTimeInterval = resignKeyGraceWindow) -> Bool {
        let elapsed = now - openedAt
        if elapsed < 0 { return false }
        if elapsed < 0.25 { return true }
        return elapsed < graceWindow && pointerInsideCardOrChain
    }
}
