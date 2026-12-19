import AppKit
import JavaScriptCore
import XCTest
@testable import PlumeBubble
@testable import PlumeCore
@testable import PlumeWeb

/// Bubble mode reads and switches the lists above Messenger's chat list by
/// their labels, so the match must be exact: a chat named "Nhóm bạn thân"
/// must never be clicked for Groups.
final class InboxNavTests: XCTestCase {

    private var ctx: JSContext!

    override func setUp() {
        super.setUp()
        ctx = JSContext()
        ctx.evaluateScript(InjectedScript.inboxNavMatchJS)
    }

    private func kind(_ label: String) -> String {
        let json = InjectedScript.stringLiteral(label)!
        return ctx.evaluateScript("__plumeInboxNavLabels.kindOf(\(json))")?.toString() ?? "?"
    }

    private func isKind(_ label: String, _ k: String) -> Bool {
        let json = InjectedScript.stringLiteral(label)!
        return ctx.evaluateScript("__plumeInboxNavLabels.is(\(json), \"\(k)\")")?.toBool() ?? false
    }

    func testTabLabelsInBothLanguages() {
        XCTAssertEqual(kind("Tất cả"), "all")
        XCTAssertEqual(kind("All"), "all")
        XCTAssertEqual(kind("Hộp thư"), "all")
        XCTAssertEqual(kind("Inbox"), "all")
        XCTAssertEqual(kind("Chưa đọc"), "unread")
        XCTAssertEqual(kind("Unread"), "unread")
        XCTAssertEqual(kind("Nhóm"), "groups")
        XCTAssertEqual(kind("Groups"), "groups")
        XCTAssertEqual(kind("  nhom "), "groups")
        XCTAssertEqual(kind("CHƯA  ĐỌC"), "unread")
        XCTAssertEqual(kind("Cộng đồng"), "communities")
        XCTAssertEqual(kind("Communities"), "communities")
    }

    func testWayBackToTheChats() {
        for label in ["Đoạn chat", "Chats", "Quay lại Đoạn chat", "Back to chats", "Hộp thư", "Inbox"] {
            XCTAssertTrue(isKind(label, "chatsNav"), label)
        }
        XCTAssertFalse(isKind("Nhóm", "chatsNav"))
        XCTAssertFalse(isKind("Tất cả", "chatsNav"))
    }

    func testOtherLabelsAreNotTabs() {
        for label in ["Nhóm bạn thân", "Group chat", "Cộng đồng của tôi",
                      "Xem tất cả", "See all", "Tin nhắn chưa đọc", ""] {
            XCTAssertEqual(kind(label), "", label)
        }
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

    // The thread helpers are also evaluated on their own on a page whose
    // document-start script is older; they must bring the sidebar helpers.
    func testPageHelpersAreInstalled() {
        for js in [InjectedScript.source, InjectedScript.threadHelpersJS] {
            XCTAssertTrue(js.contains("__plumeInboxNavLabels"))
            XCTAssertTrue(js.contains("window.__plumeSwitchSidebar = function"))
            XCTAssertTrue(js.contains("window.__plumeSidebarState = function"))
        }
        XCTAssertTrue(InjectedScript.source.contains("window.__plumeConvSnapshot = function"))
        XCTAssertFalse(InjectedScript.source.contains("__plumeInboxFilter"))
    }

    /// A stand-in sidebar: one navigation landmark holding `controls`, each
    /// with a label, an aria state and a click counter.
    private func sidebar(path: String, controls: String, links: String = "[]") -> JSContext {
        let c = JSContext()!
        c.evaluateScript("""
        var window = this;
        var location = { href: "https://www.facebook.com" + \(InjectedScript.stringLiteral(path)!),
                         pathname: \(InjectedScript.stringLiteral(path)!), hostname: "www.facebook.com" };
        var clicked = [];
        function control(label, attrs) {
            attrs = attrs || {};
            return {
                textContent: label,
                getAttribute: function (n) { return attrs[n] === undefined ? null : attrs[n]; },
                closest: function () { return null; },
                click: function () { clicked.push(label); }
            };
        }
        location.protocol = "https:"; location.host = "www.facebook.com";
        // Just enough of URL for absolute and root-relative links.
        function URL(href, base) {
            var m = new RegExp('^(https?:)//([^/]+)(/[^?#]*)?').exec(href);
            if (m) { this.protocol = m[1]; this.host = m[2]; this.pathname = m[3] || "/"; return; }
            this.protocol = location.protocol; this.host = location.host;
            this.pathname = String(href).split(/[?#]/)[0];
        }
        function anchor(href) {
            return {
                textContent: "", click: function () { clicked.push(href); },
                closest: function () { return null; },
                getAttribute: function (n) { return n === "href" ? href : null; }
            };
        }
        var CONTROLS = \(controls);
        var LINKS = \(links);
        var NAV = { querySelectorAll: function () { return CONTROLS; } };
        var document = {
            querySelectorAll: function (sel) {
                if (sel === '[role="navigation"]') return [NAV];
                if (sel === '[role="navigation"] a[href]') return LINKS;
                return [];
            }
        };
        """)
        c.evaluateScript(InjectedScript.inboxNavMatchJS)
        c.evaluateScript(InjectedScript.sidebarNavJS)
        XCTAssertNil(c.exception, c.exception?.toString() ?? "")
        return c
    }

    func testSidebarStateAndSwitchOnTheInbox() {
        let c = sidebar(path: "/messages/t/1/", controls: """
        [control("Tất cả", { "aria-selected": "true" }), control("Chưa đọc"),
         control("Nhóm"), control("Cộng đồng"), control("Nhóm bạn thân")]
        """)
        let st = c.evaluateScript("JSON.stringify(window.__plumeSidebarState())")!.toString()!
        XCTAssertTrue(st.contains(#""activeTab":"all""#), st)
        XCTAssertTrue(st.contains(#""availableTabs":["all","unread","groups","communities"]"#), st)
        XCTAssertTrue(st.contains(#""inCommunityFolder":false"#), st)

        XCTAssertEqual(c.evaluateScript("window.__plumeSwitchSidebar('groups')")?.toBool(), true)
        XCTAssertEqual(c.evaluateScript("clicked.join('|')")?.toString(), "Nhóm")
        // Already selected: true, and nothing clicked.
        XCTAssertEqual(c.evaluateScript("window.__plumeSwitchSidebar('all')")?.toBool(), true)
        XCTAssertEqual(c.evaluateScript("clicked.join('|')")?.toString(), "Nhóm")
        // On the inbox, "chats" has no way back to click and must not guess.
        XCTAssertEqual(c.evaluateScript("window.__plumeSwitchSidebar('chats')")?.toBool(), false)
        XCTAssertEqual(c.evaluateScript("window.__plumeSwitchSidebar('bogus')")?.toBool(), false)
    }

    func testSwitchBackFromACommunitysChannelList() {
        let c = sidebar(path: "/messages/c/555/t/9001/", controls: """
        [control("Kênh chung"), control("Quay lại Đoạn chat")]
        """)
        let st = c.evaluateScript("JSON.stringify(window.__plumeSidebarState())")!.toString()!
        XCTAssertTrue(st.contains(#""inCommunityFolder":true"#), st)
        XCTAssertEqual(c.evaluateScript("window.__plumeSwitchSidebar('all')")?.toBool(), true)
        XCTAssertEqual(c.evaluateScript("clicked.join('|')")?.toString(), "Quay lại Đoạn chat")
        // Already in that community's folder.
        XCTAssertEqual(c.evaluateScript("window.__plumeSwitchSidebar('community:555')")?.toBool(), true)
        XCTAssertEqual(c.evaluateScript("window.__plumeSwitchSidebar('groups')")?.toBool(), false)
    }

    // The Communities tab can list communities by folder; the scan opens
    // them. Links off the site never count and are never clicked.
    func testCommunityFoldersAndSameSiteLinksOnly() {
        let c = sidebar(path: "/messages/t/1/", controls: """
        [control("Tất cả", { "aria-selected": "true" }), control("Cộng đồng")]
        """, links: """
        [anchor("https://example.org/messages/c/666/"),
         anchor("/messages/c/555/"), anchor("/messages/c/555/t/9/"),
         anchor("https://www.facebook.com/messages/c/777/"),
         anchor("/messages/c/888/"), anchor("/messages/c/999/")]
        """)
        let st = c.evaluateScript("JSON.stringify(window.__plumeSidebarState().communityFolders)")!.toString()
        XCTAssertEqual(st, #"["555","777","888"]"#)
        XCTAssertEqual(c.evaluateScript("window.__plumeSwitchSidebar('community:666')")?.toBool(), false)
        XCTAssertEqual(c.evaluateScript("clicked.length")?.toInt32(), 0)
        XCTAssertEqual(c.evaluateScript("window.__plumeSwitchSidebar('community:777')")?.toBool(), true)
        XCTAssertEqual(c.evaluateScript("clicked.join('|')")?.toString(),
                       "https://www.facebook.com/messages/c/777/")
    }

    func testLabelsNeverOverrideOffSiteLinks() {
        let c = sidebar(path: "/messages/c/111/", controls: """
        [control("Groups", { href: "https://example.org/messages/" }),
         control("All", { href: "http://www.facebook.com/messages/" }),
         control("Chats", { href: "https://example.org/" })]
        """)
        for target in ["groups", "all", "chats"] {
            XCTAssertEqual(c.evaluateScript("__plumeSwitchSidebar('\(target)')")?.toBool(), false)
        }
        XCTAssertEqual(c.evaluateScript("clicked.length")?.toInt32(), 0)
        c.evaluateScript("CONTROLS.push(control('Groups', { href: '/messages/' }))")
        XCTAssertEqual(c.evaluateScript("__plumeSwitchSidebar('groups')")?.toBool(), true)
        XCTAssertEqual(c.evaluateScript("clicked.join()")?.toString(), "Groups")
    }

    func testScrolledSidebarIsReportedInSnapshot() {
        let c = sidebar(path: "/messages/t/1/", controls: "[]")
        c.evaluateScript("""
        var scroller = { scrollHeight: 900, clientHeight: 300, scrollTop: 40 };
        function plumeListRows() { return [{ parentElement: { parentElement: scroller } }]; }
        document.addEventListener = function () {};
        """)
        c.evaluateScript(InjectedScript.conversationSnapshotJS)
        XCTAssertNil(c.exception, c.exception?.toString() ?? "")
        XCTAssertEqual(c.evaluateScript("typeof __plumeSidebarState().scrolledDown")?.toString(), "boolean")
        XCTAssertEqual(c.evaluateScript("JSON.parse(__plumeConvSnapshot(5)).scrolledDown")?.toBool(), false)
        c.evaluateScript("scroller.scrollTop = 41")
        XCTAssertEqual(c.evaluateScript("JSON.parse(__plumeConvSnapshot(5)).scrolledDown")?.toBool(), true)
        c.evaluateScript("plumeListRows = function () { return []; }")
        XCTAssertEqual(c.evaluateScript("__plumeSidebarState().scrolledDown")?.toBool(), false)
    }

    /// The folder link exists only while the Communities tab is selected.
    private func retryContext() -> JSContext {
        let c = sidebar(path: "/messages/t/1/", controls: """
        [control("All"), control("Communities")]
        """)
        c.evaluateScript("""
        var switched = [], timers = [];
        var ROWS = [];
        function setTimeout(fn) { timers.push(fn); return timers.length; }
        function makeRow(href) {
            return {
                closest: function (sel) { return sel.indexOf("grid") >= 0 ? {} : null; },
                querySelector: function (sel) {
                    if (sel !== 'a[role="link"][href]') return null;
                    return { href: href, querySelector: function () { return null; },
                             click: function () { clicked.push(href); } };
                }
            };
        }
        var select = document.querySelectorAll;
        document.querySelectorAll = function (sel) {
            return sel.indexOf('[role="row"]') === 0 ? ROWS : select(sel);
        };
        document.documentElement = { classList: { contains: function () { return false; } } };
        CONTROLS[0].click = function () { LINKS = []; ROWS = []; location.pathname = "/messages/"; };
        CONTROLS[1].click = function () {
            var link = anchor("/messages/c/555/");
            link.click = function () {
                ROWS = [makeRow("https://www.facebook.com/messages/c/555/t/9001/")];
                LINKS = [];
            };
            LINKS = [link];
        };
        """)
        c.evaluateScript(InjectedScript.threadHelpersJS)
        c.evaluateScript("""
        var switchSidebar = window.__plumeSwitchSidebar;
        window.__plumeSwitchSidebar = function (t) {
            switched.push(t);
            return switchSidebar(t);
        };
        function drain() { var n = 0; while (timers.length && n++ < 200) timers.shift()(); }
        """)
        XCTAssertNil(c.exception, c.exception?.toString() ?? "")
        return c
    }

    func testOpenThreadRetryTriesOtherLists() {
        let c = retryContext()
        c.evaluateScript("""
        var r = "pending";
        window.__plumeOpenThreadRetry("https://www.facebook.com/messages/c/555/t/9001/", false, "")
            .then(function (v) { r = v; });
        drain();
        """)
        XCTAssertEqual(c.evaluateScript("switched.join(',')")?.toString(), "communities,community:555")
        XCTAssertEqual(c.evaluateScript("r")?.toBool(), true)
        XCTAssertEqual(c.evaluateScript("clicked.join(',')")?.toString(),
                       "https://www.facebook.com/messages/c/555/t/9001/")
    }

    func testOpenThreadRetryNeedsCommunitiesEvenWithPreferredFolder() {
        let c = retryContext()
        XCTAssertEqual(c.evaluateScript("switchSidebar('community:555')")?.toBool(), false)
        c.evaluateScript("""
        var r = "pending";
        window.__plumeOpenThreadRetry("https://www.facebook.com/messages/c/555/t/9001/", false, "community:555")
            .then(function (v) { r = v; });
        drain();
        """)
        XCTAssertEqual(c.evaluateScript("switched.join(',')")?.toString(), "communities,community:555")
        XCTAssertEqual(c.evaluateScript("r === true")?.toBool(), true)
    }

    // From community A's channel list, a channel of community B: the inbox
    // first, since neither the Communities tab nor B's folder is reachable.
    func testOpenThreadRetryLeavesAnotherCommunityFirst() {
        let c = retryContext()
        c.evaluateScript("""
        location.pathname = "/messages/c/111/t/5/";
        var r = "pending";
        window.__plumeOpenThreadRetry("https://www.facebook.com/messages/c/555/t/9001/", false, "community:555")
            .then(function (v) { r = v; });
        drain();
        """)
        XCTAssertEqual(c.evaluateScript("switched.join(',')")?.toString(),
                       "all,communities,community:555")
        XCTAssertEqual(c.evaluateScript("r === true")?.toBool(), true)

        // Same community: no detour.
        let same = retryContext()
        same.evaluateScript("""
        location.pathname = "/messages/c/555/t/5/";
        window.__plumeOpenThreadRetry("https://www.facebook.com/messages/c/555/t/9001/", false, "")
            .then(function () {});
        drain();
        """)
        XCTAssertEqual(same.evaluateScript("switched[0]")?.toString(), "communities")
    }

    func testOpenThreadRetryGivesUpAfterEveryList() {
        let c = retryContext()
        c.evaluateScript("""
        var r = "pending";
        window.__plumeOpenThreadRetry("https://www.facebook.com/messages/t/42/", false, "")
            .then(function (v) { r = v; });
        drain();
        """)
        XCTAssertEqual(c.evaluateScript("switched.join(',')")?.toString(), "all,groups")
        XCTAssertEqual(c.evaluateScript("r")?.toBool(), false)
        XCTAssertEqual(c.evaluateScript("clicked.length")?.toInt32(), 0)
        XCTAssertEqual(c.evaluateScript("timers.length")?.toInt32(), 0)
    }

    func testMissingChannelEndsOnInboxEvenWhenStartingInAnotherFolder() {
        let c = retryContext()
        c.evaluateScript("""
        location.pathname = "/messages/c/111/t/5/";
        var r = "pending";
        __plumeOpenThreadRetry("/messages/c/555/t/42/", false, "groups").then(function (v) { r = v; });
        drain();
        """)
        XCTAssertEqual(c.evaluateScript("switched.join(',')")?.toString(),
                       "all,communities,community:555,groups,all")
        XCTAssertEqual(c.evaluateScript("r === false")?.toBool(), true)
        XCTAssertEqual(c.evaluateScript("clicked.length")?.toInt32(), 0)
    }

    // A newer open cancels the list-by-list search of the older one.
    func testOpenThreadRetrySearchIsCancelledByNewerCall() {
        let c = retryContext()
        c.evaluateScript("""
        var r1 = "pending", r2 = "pending";
        window.__plumeOpenThreadRetry("https://www.facebook.com/messages/c/555/t/9001/", false, "")
            .then(function (v) { r1 = v; });
        ROWS = [makeRow("https://www.facebook.com/messages/t/7/")];
        window.__plumeOpenThreadRetry("https://www.facebook.com/messages/t/7/", false, "")
            .then(function (v) { r2 = v; });
        drain();
        """)
        XCTAssertEqual(c.evaluateScript("r1")?.toBool(), false)
        XCTAssertEqual(c.evaluateScript("r2")?.toBool(), true)
        XCTAssertEqual(c.evaluateScript("switched.join(',')")?.toString(), "communities")
        XCTAssertEqual(c.evaluateScript("clicked.join(',')")?.toString(), "https://www.facebook.com/messages/t/7/")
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
