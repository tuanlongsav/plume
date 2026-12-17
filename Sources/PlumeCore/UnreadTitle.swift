import Foundation

/// The unread count the page title carries, or nil when the title says
/// nothing about it.
///
/// Messenger writes the count as a leading "(N)" — "(3) Messenger". While a
/// new message is waiting in the background it also flashes the title to a
/// sender line ("An sent you a message"), which has no count at all. Read as
/// zero, every flash blanked the dock badge and re-badged the bubble chain
/// (and, after the debounce, re-read the whole inbox); nil keeps the last
/// count instead.
public enum UnreadTitle {
    public static func count(from title: String?) -> Int? {
        guard let title else { return nil }
        if title.hasPrefix("("), let close = title.firstIndex(of: ")") {
            let inside = title[title.index(after: title.startIndex)..<close]
            if !inside.isEmpty, inside.allSatisfy({ $0.isASCII && $0.isNumber }),
               let n = Int(inside) {
                return n
            }
        }
        // The app's own resting title, with no count: nothing unread.
        if isRestingTitle(title) { return 0 }
        return nil
    }

    /// True only when `title` is Messenger/Facebook's own idle page title,
    /// not a flashing sender notification whose display name happens to
    /// contain "Facebook" or "Messenger".
    private static func isRestingTitle(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return false }

        if lower == "messenger" || lower == "facebook"
            || lower == "chats" || lower == "đoạn chat" {
            return true
        }

        let flashMarkers = [
            "sent you", "messaged you", "replied", "reacted", "called you",
            "đã gửi", "đã nhắn", "gửi tin nhắn", "nhắn tin",
        ]
        if flashMarkers.contains(where: { lower.contains($0) }) { return false }

        let suffixes = [" | facebook", " - facebook", " | messenger", " - messenger"]
        if suffixes.contains(where: { lower.hasSuffix($0) }) { return true }

        for brand in ["messenger", "facebook"] {
            if lower.hasPrefix(brand + " (") && lower.hasSuffix(")") { return true }
            if lower.hasPrefix(brand + " |") || lower.hasPrefix(brand + " -") { return true }
        }
        return false
    }
}

/// Shared unread count formatting for the Dock icon, menu bar icon and app chip.
public enum UnreadBadge {
    /// Dock, menu bar and app-chip badge text: nothing at zero, capped at
    /// "99+", and nothing at all while the user has asked for no count
    /// (`Preferences.hideUnreadCount`). Notifications are unaffected.
    public static func label(_ count: Int, hidden: Bool = false) -> String? {
        guard !hidden else { return nil }
        return count > 99 ? "99+" : (count > 0 ? String(count) : nil)
    }
}

/// Stable identifiers for delivered `UNNotificationRequest`s.
public enum NotificationID {
    /// The web `tag` names a notification that a newer one with the same tag
    /// replaces (one entry per conversation, updated). Keyed by instance id
    /// alone, a burst of messages piled up as separate banners.
    public static func identifier(id: Int, tag: String?, fromPopup: Bool = false) -> String {
        let prefix = fromPopup ? "plume-popup-" : "plume-"
        if let tag, !tag.isEmpty { return prefix + "tag-" + tag }
        return prefix + "\(id)"
    }
}
