import AppKit
import JavaScriptCore
import XCTest
@testable import PlumeBubble
@testable import PlumeCore
@testable import PlumeWeb

/// The picker's All / Unread / Groups tabs click Messenger's own tabs by
/// label, so the match must be exact: a chat named "Nhóm bạn thân" or the
/// "Communities" tab must never be clicked for Groups.
final class InboxFilterTests: XCTestCase {

    private var ctx: JSContext!

    override func setUp() {
        super.setUp()
        ctx = JSContext()
        ctx.evaluateScript(InjectedScript.inboxFilterMatchJS)
    }

    private func kind(_ label: String) -> String {
        let json = InjectedScript.stringLiteral(label)!
        return ctx.evaluateScript("__plumeInboxFilterLabels.kindOf(\(json))")?.toString() ?? "?"
    }

    func testTabLabelsInBothLanguages() {
        XCTAssertEqual(kind("Tất cả"), "all")
        XCTAssertEqual(kind("All"), "all")
        XCTAssertEqual(kind("Chưa đọc"), "unread")
        XCTAssertEqual(kind("Unread"), "unread")
        XCTAssertEqual(kind("Nhóm"), "groups")
        XCTAssertEqual(kind("Groups"), "groups")
        XCTAssertEqual(kind("  nhom "), "groups")
        XCTAssertEqual(kind("CHƯA  ĐỌC"), "unread")
    }

    func testOtherLabelsAreNotTabs() {
        for label in ["Cộng đồng", "Communities", "Nhóm bạn thân", "Group chat",
                      "Xem tất cả", "See all", "Tin nhắn chưa đọc", "", "Đoạn chat"] {
            XCTAssertEqual(kind(label), "", label)
        }
    }

    // Every case the picker offers has a label set in the page script.
    func testEveryFilterHasLabels() {
        let all = ["Tất cả": InboxFilter.all, "Chưa đọc": .unread, "Nhóm": .groups]
        XCTAssertEqual(Set(all.values), Set(InboxFilter.allCases))
        for (label, filter) in all { XCTAssertEqual(kind(label), filter.rawValue, label) }
    }

    // No DOM here, so the page part throws a ReferenceError; what must not
    // happen is a SyntaxError, which would take every helper down with it.
    func testInjectedSourceParses() {
        let c = JSContext()!
        var errorName = ""
        c.exceptionHandler = { _, value in errorName = value?.objectForKeyedSubscript("name")?.toString() ?? "" }
        c.evaluateScript(InjectedScript.source)
        XCTAssertNotEqual(errorName, "SyntaxError")
    }

    func testPageHelperIsInstalled() {
        XCTAssertTrue(InjectedScript.source.contains("__plumeInboxFilterLabels"))
        XCTAssertTrue(InjectedScript.source.contains("window.__plumeInboxFilter = function"))
    }
}

/// Leaving bubble mode hands the web view back to the main window before the
/// bubble controller is freed; its teardown must not pull it out again.
final class CardWebViewOwnershipTests: XCTestCase {

    func testCardDetachesOnlyFromItsOwnContent() {
        let card = NSView()
        let mainWindowContent = NSView()
        XCTAssertTrue(BubbleCardVisibility.cardOwnsWebView(webViewSuperview: card, cardContent: card))
        XCTAssertFalse(BubbleCardVisibility.cardOwnsWebView(webViewSuperview: mainWindowContent,
                                                            cardContent: card))
        XCTAssertFalse(BubbleCardVisibility.cardOwnsWebView(webViewSuperview: nil, cardContent: card))
        XCTAssertFalse(BubbleCardVisibility.cardOwnsWebView(webViewSuperview: nil, cardContent: nil))
    }
}
