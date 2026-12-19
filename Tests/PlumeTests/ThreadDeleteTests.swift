import JavaScriptCore
import XCTest
@testable import PlumeCore
@testable import PlumeWeb

final class ThreadDeleteTests: XCTestCase {

    private var ctx: JSContext!

    override func setUp() {
        super.setUp()
        ctx = JSContext()
        ctx.evaluateScript(InjectedScript.deleteMatchJS)
    }

    private func match(_ fn: String, _ label: String) -> Bool {
        let json = InjectedScript.stringLiteral(label)!
        return ctx.evaluateScript("__plumeDeleteMatch.\(fn)(\(json))")?.toBool() ?? false
    }

    func testDeleteItemMatchesBothLocalesAndSpellings() {
        XCTAssertTrue(match("isDeleteItem", "Delete chat"))
        XCTAssertTrue(match("isDeleteItem", "Xóa đoạn chat"))
        XCTAssertTrue(match("isDeleteItem", "Xoá đoạn chat"))
        XCTAssertTrue(match("isDeleteItem", "  Delete  Chat "))
    }

    // The same menu holds these. Clicking any of them instead would be a
    // different, equally irreversible action.
    func testDeleteItemRejectsNeighbouringMenuItems() {
        for other in ["Archive chat", "Lưu trữ đoạn chat", "Leave group", "Rời nhóm",
                      "Block", "Chặn", "Mute notifications", "Report", "Delete", "Xóa", ""] {
            XCTAssertFalse(match("isDeleteItem", other), other)
        }
    }

    func testConfirmAcceptsBareDeleteButNotCancel() {
        XCTAssertTrue(match("isConfirm", "Delete chat"))
        XCTAssertTrue(match("isConfirm", "Delete"))
        XCTAssertTrue(match("isConfirm", "Xóa"))
        XCTAssertFalse(match("isConfirm", "Cancel"))
        XCTAssertFalse(match("isConfirm", "Hủy"))
        XCTAssertFalse(match("isConfirm", "Delete for everyone"))
    }

    func testMenuButtonLabels() {
        XCTAssertTrue(match("isMenuButton", "Menu"))
        XCTAssertTrue(match("isMenuButton", "More options for An"))
        XCTAssertTrue(match("isMenuButton", "Tùy chọn khác cho An"))
        XCTAssertFalse(match("isMenuButton", "Mark as read"))
    }

    func testThreadIdIgnoresNamespaceAndQuery() {
        func id(_ href: String) -> String {
            ctx.evaluateScript("__plumeDeleteMatch.threadId('\(href)')")!.toString()
        }
        XCTAssertEqual(id("https://www.messenger.com/t/123/"), "123")
        XCTAssertEqual(id("https://www.messenger.com/e2ee/t/123/?x=1"), "123")
        XCTAssertEqual(id("https://www.messenger.com/"), "")
        XCTAssertEqual(id("https://www.facebook.com/messages/t/123/"), "123")
        XCTAssertEqual(id("https://www.facebook.com/messages/e2ee/t/123?x=1"), "123")
        XCTAssertEqual(id("https://www.facebook.com/messages/"), "")
    }

    func testOutcomeParsing() {
        XCTAssertEqual(ThreadDeleteOutcome(result: "ok"), .ok)
        XCTAssertNil(ThreadDeleteOutcome(result: "ok").failureMessage)
        XCTAssertEqual(ThreadDeleteOutcome(result: "no-item"), .noItem)
        // Anything unrecognised is a failure, never a success.
        XCTAssertEqual(ThreadDeleteOutcome(result: nil), .failed)
        XCTAssertEqual(ThreadDeleteOutcome(result: "deleted"), .failed)
        XCTAssertNotNil(ThreadDeleteOutcome(result: 1).failureMessage)
    }

    /// `callAsyncJavaScript` wraps this as an async function body; a syntax
    /// error would only surface at the moment the user confirms a delete.
    func testDeleteScriptParses() {
        ctx.evaluateScript("var f = async function (href) {\n\(InjectedScript.deleteThreadJS)\n};")
        XCTAssertNil(ctx.exception, ctx.exception?.toString() ?? "")
    }

    // A community's folder is linked only from the Communities tab, and
    // that tab is gone inside another community's channel list.
    func testSidebarRoutesToACommunityGoThroughItsTab() {
        XCTAssertEqual(ThreadDeletionCoordinator.sidebarRoutes(to: "community:555"),
                       [["community:555"], ["communities", "community:555"],
                        ["all", "communities", "community:555"]])
        XCTAssertEqual(ThreadDeletionCoordinator.sidebarRoutes(to: "groups"), [["groups"]])
        XCTAssertEqual(ThreadDeletionCoordinator.sidebarRoutes(to: "all"), [["all"]])
    }

    // The wait for the row's "⋯" button lets the page move on; the menu is
    // opened only if the row is still in the list and still this chat's.
    func testRecycledRowIsCheckedAgainBeforeOpeningMenu() {
        ctx.evaluateScript("""
        var window = this, result, clicks;
        var button = {
            getAttribute: function () { return "Menu"; },
            click: function () { clicks++; throw new Error("menu clicked"); }
        };
        var link = { href: "/messages/t/1/" };
        var row = {
            isConnected: true,
            closest: function () { return null; },
            querySelector: function () { return link; },
            querySelectorAll: function (sel) { return sel.indexOf("button") >= 0 ? [button] : []; }
        };
        var document = { querySelectorAll: function (sel) {
            return sel.indexOf('[role="row"]') === 0 ? [row] : [];
        }};
        async function removeChat(href) {
            \(InjectedScript.deleteThreadJS)
        }
        function start() {
            clicks = 0; result = "pending";
            row.isConnected = true; link = { href: "/messages/t/1/" };
            removeChat(link.href).then(function (v) { result = v; }, function (e) { result = e.message; });
        }
        """)
        XCTAssertNil(ctx.exception, ctx.exception?.toString() ?? "")
        // React reuses or unmounts the row during the await for its menu.
        for change in ["row.isConnected = false", "link.href = '/messages/t/2/'", "link = null"] {
            ctx.evaluateScript("start(); \(change)")
            XCTAssertEqual(ctx.evaluateScript("result")?.toString(), "no-row", change)
            XCTAssertEqual(ctx.evaluateScript("clicks")?.toInt32(), 0, change)
        }
        ctx.evaluateScript("start()")
        XCTAssertEqual(ctx.evaluateScript("result")?.toString(), "menu clicked")
        XCTAssertEqual(ctx.evaluateScript("clicks")?.toInt32(), 1)
    }

    // The thread helpers are spliced into the document-start script and also
    // evaluated on their own; a syntax slip in either breaks every card open.
    func testInjectedScriptsParse() {
        for js in [InjectedScript.source, InjectedScript.threadHelpersJS] {
            ctx.evaluateScript("new Function(\(InjectedScript.stringLiteral(js)!));")
            XCTAssertNil(ctx.exception, ctx.exception?.toString() ?? "")
        }
        XCTAssertTrue(InjectedScript.source.contains(InjectedScript.threadHelpersJS))
    }
}
