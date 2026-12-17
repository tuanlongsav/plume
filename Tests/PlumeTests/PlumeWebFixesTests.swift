import AppKit
import JavaScriptCore
import WebKit
import XCTest
@testable import PlumeCore
@testable import PlumeWeb

final class PlumeWebFixesTests: XCTestCase {

    // MARK: - Preferences getter clamping

    func testPreferencesClampsCorruptStoredBubbleLimitAndSize() {
        let defaults = UserDefaults.standard
        let limitKey = "plume.bubbleLimit"
        let sizeKey = "plume.bubbleSize"
        let prevLimit = defaults.object(forKey: limitKey)
        let prevSize = defaults.object(forKey: sizeKey)
        defer {
            if let prevLimit { defaults.set(prevLimit, forKey: limitKey) }
            else { defaults.removeObject(forKey: limitKey) }
            if let prevSize { defaults.set(prevSize, forKey: sizeKey) }
            else { defaults.removeObject(forKey: sizeKey) }
            Preferences.clearBubbleSizeCache()
        }

        defaults.set(0, forKey: limitKey)
        XCTAssertEqual(Preferences.bubbleLimit, 1)
        defaults.set(-10, forKey: limitKey)
        XCTAssertEqual(Preferences.bubbleLimit, 1)
        defaults.set(999, forKey: limitKey)
        XCTAssertEqual(Preferences.bubbleLimit, Preferences.bubbleLimitChoices.max() ?? 12)

        defaults.set(12.0, forKey: sizeKey)
        Preferences.clearBubbleSizeCache()
        XCTAssertEqual(Preferences.bubbleSize, 32)

        defaults.set(240.0, forKey: sizeKey)
        Preferences.clearBubbleSizeCache()
        XCTAssertEqual(Preferences.bubbleSize, 80)
    }

    // MARK: - WebNavigationPolicy

    func testNavigationPolicyActionDecisions() {
        let messenger = URL(string: "https://www.messenger.com/t/123/")!
        let attachment = URL(string: "https://cdn.fbsbx.com/v/t59.2708-21/doc.pdf?dl=1")!
        let external = URL(string: "https://example.com/page")!
        let shim = URL(string: "https://l.messenger.com/l.php?u=https%3A%2F%2Fexample.com%2F")!
        let blank = URL(string: "about:blank")!
        let blob = URL(string: "blob:https://www.messenger.com/1234")!

        // Explicit <a download> always downloads.
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: messenger, isMainFrame: true,
                                               isLinkActivated: true, shouldPerformDownload: true),
            .download
        )

        // Internal Messenger/Facebook URLs stay in-app.
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: messenger, isMainFrame: true,
                                               isLinkActivated: true, shouldPerformDownload: false),
            .allow
        )

        // Attachment host on main frame is tagged both for user clicks AND redirects.
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: attachment, isMainFrame: true,
                                               isLinkActivated: true, shouldPerformDownload: false),
            .allowAttachment
        )
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: attachment, isMainFrame: true,
                                               isLinkActivated: false, shouldPerformDownload: false),
            .allowAttachment
        )

        // Outbound links and non-linkActivated main-frame web redirects open externally.
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: external, isMainFrame: true,
                                               isLinkActivated: true, shouldPerformDownload: false),
            .openExternalAndCancel(external)
        )
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: external, isMainFrame: true,
                                               isLinkActivated: false, shouldPerformDownload: false),
            .openExternalAndCancel(external)
        )
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: shim, isMainFrame: true,
                                               isLinkActivated: false, shouldPerformDownload: false),
            .openExternalAndCancel(shim)
        )

        // Embedded third-party subframes and non-web schemes (about:blank, blob:) are allowed.
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: external, isMainFrame: false,
                                               isLinkActivated: false, shouldPerformDownload: false),
            .allow
        )
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: blank, isMainFrame: true,
                                               isLinkActivated: false, shouldPerformDownload: false),
            .allow
        )
        XCTAssertEqual(
            WebNavigationPolicy.actionDecision(url: blob, isMainFrame: true,
                                               isLinkActivated: false, shouldPerformDownload: false),
            .allow
        )
    }

    func testNavigationPolicyResponseAndMediaDecisions() {
        let attachment = URL(string: "https://cdn.fbsbx.com/v/doc.pdf")!
        let expiredHTML = URL(string: "https://www.facebook.com/expired")!

        XCTAssertEqual(
            WebNavigationPolicy.responseDecision(url: attachment, isForMainFrame: true,
                                                 canShowMIMEType: true, contentDisposition: nil,
                                                 wasPendingAttachment: true),
            .download
        )
        // A tagged attachment that redirected to a renderable HTML page is
        // cancelled and handed off instead of replacing the live inbox.
        XCTAssertEqual(
            WebNavigationPolicy.responseDecision(url: expiredHTML, isForMainFrame: true,
                                                 canShowMIMEType: true, contentDisposition: "inline",
                                                 wasPendingAttachment: true),
            .openExternalAndCancel(expiredHTML)
        )
        // RFC 6266 disposition type only: "attachment" in the filename doesn't trigger download.
        XCTAssertEqual(
            WebNavigationPolicy.responseDecision(url: expiredHTML, isForMainFrame: true,
                                                 canShowMIMEType: true,
                                                 contentDisposition: "inline; filename=\"my-attachment.pdf\"",
                                                 wasPendingAttachment: false),
            .allow
        )

        XCTAssertEqual(
            WebNavigationPolicy.mediaCapturePermission(originHost: "www.messenger.com",
                                                       frameHost: "www.messenger.com"),
            .grant
        )
        XCTAssertEqual(
            WebNavigationPolicy.mediaCapturePermission(originHost: "www.messenger.com",
                                                       frameHost: "static.fbcdn.net"),
            .prompt
        )
        XCTAssertEqual(
            WebNavigationPolicy.mediaCapturePermission(originHost: "example.com",
                                                       frameHost: "www.messenger.com"),
            .prompt
        )
    }

    // MARK: - AttachmentNavTracker

    func testBackToBackDirectLoadsKeepSuccessorTagged() {
        let a = NSObject(), b = NSObject()
        var tracker = AttachmentNavTracker()
        tracker.loadedDirectly(ObjectIdentifier(a))
        tracker.loadedDirectly(ObjectIdentifier(b))
        XCTAssertTrue(tracker.started(ObjectIdentifier(a)))
        XCTAssertTrue(tracker.started(ObjectIdentifier(b)))
        tracker.failed(ObjectIdentifier(a))
        XCTAssertTrue(tracker.responseForMainFrame())
    }

    // MARK: - PDFViewerWindowController cascade math

    func testPDFCascadeTopLeftUsesTrueTopLeftAndStepsDownBy26() {
        let frame = NSRect(x: 100, y: 200, width: 800, height: 900)
        let first = PDFViewerWindowController.nextCascadeTopLeft(lastTopLeft: nil, windowFrame: frame)
        XCTAssertEqual(first, NSPoint(x: 100, y: 1100))

        let second = PDFViewerWindowController.nextCascadeTopLeft(lastTopLeft: first, windowFrame: frame)
        XCTAssertEqual(second, NSPoint(x: 126, y: 1074))

        let third = PDFViewerWindowController.nextCascadeTopLeft(lastTopLeft: second, windowFrame: frame)
        XCTAssertEqual(third, NSPoint(x: 152, y: 1048))
    }

    // MARK: - InjectedScript (JavaScriptCore)

    func testOpenThreadStripsFragmentAndMatchesThreadID() {
        let ctx = JSContext()!
        ctx.evaluateScript("""
        var window = this;
        var location = { href: "https://www.messenger.com/t/999/" };
        var clicked = [];
        var ROWS = [
            {
                closest: function (sel) { return sel.indexOf("grid") >= 0 ? {} : null; },
                querySelector: function (sel) {
                    if (sel === 'a[role="link"][href]') {
                        return {
                            href: "https://www.facebook.com/messages/e2ee/t/12345/?ref=1#top",
                            querySelector: function () { return null; },
                            click: function () { clicked.push("12345"); }
                        };
                    }
                    return null;
                }
            }
        ];
        var document = {
            querySelectorAll: function () { return ROWS; },
            documentElement: { classList: { contains: function () { return false; }, remove: function () {} } }
        };
        """)
        ctx.evaluateScript(InjectedScript.threadHelpersJS)
        XCTAssertNil(ctx.exception, ctx.exception?.toString() ?? "")
        XCTAssertEqual(ctx.evaluateScript("window.__plumeThreadHelpersReady")?.toBool(), true)

        // Matching with a trailing #fragment on the target URL.
        XCTAssertEqual(
            ctx.evaluateScript("window.__plumeOpenThread('https://www.messenger.com/t/12345/#msg', false)")?.toBool(),
            true
        )
        XCTAssertEqual(ctx.evaluateScript("clicked.join(',')")?.toString(), "12345")

        // Already on the thread (even with #fragment on location.href) is a no-op when force == false.
        ctx.evaluateScript("location.href = 'https://www.messenger.com/t/12345/#other';")
        XCTAssertEqual(
            ctx.evaluateScript("window.__plumeOpenThread('https://www.messenger.com/t/12345/', false)")?.toBool(),
            true
        )
        XCTAssertEqual(ctx.evaluateScript("clicked.join(',')")?.toString(), "12345")
    }

    func testOpenThreadRetryIsCancelledByNewerCall() {
        let ctx = JSContext()!
        ctx.evaluateScript("""
        var window = this;
        var location = { href: "https://www.messenger.com/t/999/" };
        var clicked = [];
        var timers = [];
        var ROWS = [];
        var hasCardClass = true;
        function setTimeout(fn) { timers.push(fn); return timers.length; }
        function makeRow(id) {
            return {
                closest: function (sel) { return sel.indexOf("grid") >= 0 ? {} : null; },
                querySelector: function (sel) {
                    if (sel === 'a[role="link"][href]') {
                        return {
                            href: "https://www.messenger.com/t/" + id + "/",
                            querySelector: function () { return null; },
                            click: function () { clicked.push(id); }
                        };
                    }
                    return null;
                }
            };
        }
        var document = {
            querySelectorAll: function () { return ROWS; },
            documentElement: {
                classList: {
                    contains: function (c) { return c === "plume-card-thread" && hasCardClass; },
                    remove: function (c) { if (c === "plume-card-thread") hasCardClass = false; }
                }
            }
        };
        """)
        ctx.evaluateScript(InjectedScript.threadHelpersJS)
        XCTAssertNil(ctx.exception, ctx.exception?.toString() ?? "")

        // Start a retry for thread 111 while the list is empty.
        ctx.evaluateScript("""
        var r1 = "pending", r2 = "pending";
        window.__plumeOpenThreadRetry("https://www.messenger.com/t/111/", false).then(function (v) { r1 = v; });
        """)
        XCTAssertEqual(ctx.evaluateScript("timers.length")?.toInt32(), 1)

        // Before 111's timer fires, the inbox mounts and the user switches to 222.
        ctx.evaluateScript("""
        ROWS = [makeRow("111"), makeRow("222")];
        window.__plumeOpenThreadRetry("https://www.messenger.com/t/222/", false).then(function (v) { r2 = v; });
        """)
        XCTAssertEqual(ctx.evaluateScript("r2")?.toBool(), true)
        XCTAssertEqual(ctx.evaluateScript("clicked.join(',')")?.toString(), "222")

        // Firing the stale timer from 111 must resolve false without clicking 111.
        ctx.evaluateScript("while (timers.length) timers.shift()();")
        XCTAssertEqual(ctx.evaluateScript("r1")?.toBool(), false)
        XCTAssertEqual(ctx.evaluateScript("clicked.join(',')")?.toString(), "222")
    }

    func testPlumeRowUnreadChecksNestedBoldSpan() {
        let ctx = JSContext()!
        ctx.evaluateScript("""
        var STYLE = {
            outer: { fontWeight: "400" },
            inner: { fontWeight: "600" }
        };
        var window = { getComputedStyle: function (n) { return STYLE[n.id] || {}; } };
        var document = { querySelectorAll: function () { return []; } };
        function node(id, text, kids) { return { id: id, textContent: text, childElementCount: kids || 0 }; }
        var row = {
            innerText: "An\\nHẹn mai nhé",
            querySelector: function () { return null; },
            querySelectorAll: function (sel) {
                if (sel.indexOf("html-span") >= 0) return [];
                return [node("outer", "Hẹn mai nhé", 1), node("inner", "Hẹn mai nhé", 0)];
            }
        };
        """)
        ctx.evaluateScript(InjectedScript.listRowsJS)
        XCTAssertEqual(ctx.evaluateScript("plumeRowUnread(row)")?.toBool(), true)
    }

    func testNativeNotificationListenersCloseAndTagDedup() {
        let ctx = JSContext()!
        ctx.evaluateScript("""
        var window = this;
        window.focus = function () {};
        var posted = [];
        var timers = [];
        function post(ch, payload) { posted.push({ ch: ch, payload: payload }); }
        function setTimeout(fn) { timers.push(fn); return timers.length; }
        """)
        ctx.evaluateScript(InjectedScript.notifyTagsJS)
        ctx.evaluateScript("(function () {\n\(InjectedScript.notificationBridgeJS)\n})();")
        XCTAssertNil(ctx.exception, ctx.exception?.toString() ?? "")

        ctx.evaluateScript("""
        var hits = { onclick: 0, l1: 0, once: 0, show: 0, onclose1: 0, lclose1: 0, onclose2: 0, lclose2: 0 };
        var n1 = new window.Notification("An", { body: "Hi", tag: "thread-1" });
        n1.onclick = function () { hits.onclick++; };
        function l1() { hits.l1++; }
        n1.addEventListener("click", l1);
        n1.addEventListener("click", function () { hits.once++; }, { once: true });
        n1.addEventListener("show", function () { hits.show++; });
        n1.onclose = function () { hits.onclose1++; };
        n1.addEventListener("close", function () { hits.lclose1++; });

        // Fire async show
        while (timers.length) timers.shift()();

        // Click 1: onclick + l1 + once
        var act1a = window.__plumeActivateNotification(n1._id);
        // Click 2: onclick + l1 (once already removed)
        var act1b = window.__plumeActivateNotification(n1._id);
        // Remove l1, click 3: onclick only
        n1.removeEventListener("click", l1);
        var act1c = window.__plumeActivateNotification(n1._id);

        // Replacing same tag evicts n1 from live map immediately.
        var n2 = new window.Notification("An", { body: "Second", tag: "thread-1" });
        n2.onclose = function () { hits.onclose2++; };
        n2.addEventListener("close", function () { hits.lclose2++; });
        var act1AfterReplace = window.__plumeActivateNotification(n1._id);
        var act2BeforeClose = window.__plumeActivateNotification(n2._id);

        // Closing replaced n1 dispatches close locally without posting notifyClose.
        var closesBefore = posted.filter(function (p) { return p.ch === "notifyClose"; }).length;
        n1.close();
        var closesAfterN1 = posted.filter(function (p) { return p.ch === "notifyClose"; }).length;

        // Closing n2 posts notifyClose once and is idempotent on repeat close().
        n2.close();
        n2.close();
        var closesAfterN2 = posted.filter(function (p) { return p.ch === "notifyClose"; }).length;
        var act2AfterClose = window.__plumeActivateNotification(n2._id);
        """)
        XCTAssertNil(ctx.exception, ctx.exception?.toString() ?? "")

        XCTAssertEqual(ctx.evaluateScript("act1a")?.toBool(), true)
        XCTAssertEqual(ctx.evaluateScript("act1b")?.toBool(), true)
        XCTAssertEqual(ctx.evaluateScript("act1c")?.toBool(), true)
        XCTAssertEqual(ctx.evaluateScript("hits.show")?.toInt32(), 1)
        XCTAssertEqual(ctx.evaluateScript("hits.onclick")?.toInt32(), 3)
        XCTAssertEqual(ctx.evaluateScript("hits.l1")?.toInt32(), 2)
        XCTAssertEqual(ctx.evaluateScript("hits.once")?.toInt32(), 1)

        XCTAssertEqual(ctx.evaluateScript("act1AfterReplace")?.toBool(), false)
        XCTAssertEqual(ctx.evaluateScript("act2BeforeClose")?.toBool(), true)
        XCTAssertEqual(ctx.evaluateScript("closesBefore")?.toInt32(), 0)
        XCTAssertEqual(ctx.evaluateScript("closesAfterN1")?.toInt32(), 0)
        XCTAssertEqual(ctx.evaluateScript("hits.onclose1")?.toInt32(), 1)
        XCTAssertEqual(ctx.evaluateScript("hits.lclose1")?.toInt32(), 1)

        XCTAssertEqual(ctx.evaluateScript("closesAfterN2")?.toInt32(), 1)
        XCTAssertEqual(ctx.evaluateScript("hits.onclose2")?.toInt32(), 1)
        XCTAssertEqual(ctx.evaluateScript("hits.lclose2")?.toInt32(), 1)
        XCTAssertEqual(ctx.evaluateScript("act2AfterClose")?.toBool(), false)
    }
}
