import XCTest
@testable import PlumeCore

final class UnreadCountTests: XCTestCase {

    func testParsesLeadingCount() {
        XCTAssertEqual(UnreadTitle.count(from: "(3) Messenger"), 3)
        XCTAssertEqual(UnreadTitle.count(from: "(150) Messenger"), 150)
    }

    func testZeroWhenNoCount() {
        XCTAssertEqual(UnreadTitle.count(from: "Messenger"), 0)
        XCTAssertNil(UnreadTitle.count(from: nil))
        XCTAssertEqual(UnreadTitle.count(from: "(0) Messenger"), 0)
        XCTAssertNil(UnreadTitle.count(from: "() Messenger"))
    }

    // Only a *leading* all-digit "(N)" counts — unrelated parentheses do not.
    func testIgnoresNonLeadingOrNonNumericParens() {
        XCTAssertEqual(UnreadTitle.count(from: "Messenger (Work)"), 0)
        XCTAssertNil(UnreadTitle.count(from: "Foo (12) Bar"))
        XCTAssertNil(UnreadTitle.count(from: "(a3) Messenger"))
        XCTAssertNil(UnreadTitle.count(from: "(12"))   // no closing paren
    }

    // Dock and app chip share this, so both show the same text.
    func testBadgeLabel() {
        XCTAssertNil(UnreadBadge.label(0))
        XCTAssertNil(UnreadBadge.label(-1))
        XCTAssertEqual(UnreadBadge.label(7), "7")
        XCTAssertEqual(UnreadBadge.label(99), "99")
        XCTAssertEqual(UnreadBadge.label(100), "99+")
    }

    // "Hide Unread Count" blanks every badge, whatever the count.
    func testHiddenBadgeShowsNothing() {
        for count in [0, 1, 42, 500] {
            XCTAssertNil(UnreadBadge.label(count, hidden: true), "\(count)")
        }
    }

    // On facebook.com the title is only a trigger (its count includes
    // notifications); these pin what the parser itself does with those titles.
    func testFacebookTitleShapes() {
        XCTAssertEqual(UnreadTitle.count(from: "(3) Facebook"), 3)
        XCTAssertEqual(UnreadTitle.count(from: "(3) Messenger | Facebook"), 3)
        XCTAssertEqual(UnreadTitle.count(from: "Facebook"), 0)
        XCTAssertNil(UnreadTitle.count(from: "An messaged you"))
    }
}

final class UnreadTitleTests: XCTestCase {

    func testCountFromLeadingParens() {
        XCTAssertEqual(UnreadTitle.count(from: "(3) Messenger"), 3)
        XCTAssertEqual(UnreadTitle.count(from: "(12) Facebook"), 12)
    }

    func testRestingTitleMeansNothingUnread() {
        XCTAssertEqual(UnreadTitle.count(from: "Messenger"), 0)
        XCTAssertEqual(UnreadTitle.count(from: "Facebook"), 0)
        XCTAssertEqual(UnreadTitle.count(from: "Chats"), 0)
        XCTAssertEqual(UnreadTitle.count(from: "Đoạn chat"), 0)
        XCTAssertEqual(UnreadTitle.count(from: "Messenger | Facebook"), 0)
        XCTAssertEqual(UnreadTitle.count(from: "Chats | Messenger"), 0)
        XCTAssertEqual(UnreadTitle.count(from: "Đoạn chat | Facebook"), 0)
        XCTAssertEqual(UnreadTitle.count(from: "Messenger (Work)"), 0)
    }

    // Messenger flashes the title to a sender line while a message waits;
    // that says nothing about the count, so the badge must keep its value.
    func testFlashTitleIsUnknown() {
        XCTAssertNil(UnreadTitle.count(from: "An sent you a message"))
        XCTAssertNil(UnreadTitle.count(from: "An đã gửi cho bạn một tin nhắn"))
        XCTAssertNil(UnreadTitle.count(from: nil))
        XCTAssertNil(UnreadTitle.count(from: "(٣) An"))   // non-ASCII digits
    }

    // A sender whose name includes "Facebook" or "Messenger" must not be
    // mistaken for the idle page title and blank the unread badge.
    func testSenderNamedFacebookOrMessengerDoesNotBlankBadge() {
        XCTAssertNil(UnreadTitle.count(from: "Facebook User sent you a message"))
        XCTAssertNil(UnreadTitle.count(from: "Messenger Bot đã gửi tin nhắn"))
        XCTAssertNil(UnreadTitle.count(from: "Facebook Support messaged you"))
        XCTAssertNil(UnreadTitle.count(from: "Messenger Team"))
    }
}

final class NotificationIdentifierTests: XCTestCase {

    func testTagReplacesAndIdFallsBack() {
        XCTAssertEqual(NotificationID.identifier(id: 7, tag: "thread-1"),
                       "plume-tag-thread-1")
        // Same tag, different instances: one entry, replaced.
        XCTAssertEqual(NotificationID.identifier(id: 8, tag: "thread-1"),
                       NotificationID.identifier(id: 7, tag: "thread-1"))
        XCTAssertEqual(NotificationID.identifier(id: 7, tag: ""), "plume-7")
        XCTAssertEqual(NotificationID.identifier(id: 7, tag: nil), "plume-7")
    }
}

final class PopupNotificationIdentifierTests: XCTestCase {

    // A call window numbers its notifications from 1 too; it must never
    // replace or close the main page's notification with the same id.
    func testPopupIdentifiersAreSeparate() {
        XCTAssertNotEqual(NotificationID.identifier(id: 1, tag: nil, fromPopup: true),
                          NotificationID.identifier(id: 1, tag: nil))
        XCTAssertNotEqual(NotificationID.identifier(id: 1, tag: "t", fromPopup: true),
                          NotificationID.identifier(id: 1, tag: "t"))
    }
}
