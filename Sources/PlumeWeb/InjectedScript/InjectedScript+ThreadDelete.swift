import Foundation

extension InjectedScript {
    /// Label matching for the delete-chat flow. No DOM in here, so the tests
    /// can run it in a bare JSContext. Exact (accent-folded) labels only: a
    /// destructive flow must never click something that merely looks close.
    public static let deleteMatchJS = #"""
    (function (g) {
        \#(InjectedScript.normJS)
        var DELETE = ["delete chat", "xoa doan chat",
                      "delete conversation", "xoa cuoc tro chuyen"];
        g.__plumeDeleteMatch = {
            threadId: function (href) {
                var m = /\/t\/([^\/?#]+)/.exec(String(href || ""));
                return m ? m[1] : "";
            },
            // The row's "⋯" button: "Menu", "More options for An",
            // "Tùy chọn khác cho An".
            isMenuButton: function (label) {
                var n = norm(label);
                return n === "menu" || n.indexOf("more options") === 0
                    || n.indexOf("tuy chon khac") === 0;
            },
            isDeleteItem: function (label) { return DELETE.indexOf(norm(label)) !== -1; },
            // The dialog's button repeats the item, or is a bare "Delete".
            isConfirm: function (label) {
                var n = norm(label);
                return n === "delete" || n === "xoa" || DELETE.indexOf(n) !== -1;
            }
        };
    })(typeof window !== "undefined" ? window : this);
    """#

    /// Body for `callAsyncJavaScript` (argument: `href`). Drives Messenger's
    /// own flow — row "⋯" → "Delete chat" → confirm — and resolves to a
    /// `ThreadDeleteOutcome` raw value. Role/label hooks only. A step that
    /// doesn't find its exact control backs out with Escape and clicks nothing
    /// else.
    public static let deleteThreadJS = deleteMatchJS + listRowsJS + #"""
    var M = window.__plumeDeleteMatch;
    var id = M.threadId(href);
    if (!id) return "no-row";

    function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
    async function until(fn, ms) {
        var end = Date.now() + ms;
        for (;;) {
            var v = fn();
            if (v) return v;
            if (Date.now() >= end) return null;
            await sleep(60);
        }
    }
    function label(el) {
        var lines = plumeRowLines(el);
        return lines[0] || el.getAttribute("aria-label") || "";
    }
    function isVisible(el) {
        try {
            var r = el.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
        } catch (e) { return false; }
    }
    function snapshot(selector, itemSelector) {
        var list = document.querySelectorAll(selector);
        var snap = [];
        for (var i = 0; i < list.length; i++) {
            var el = list[i];
            snap.push({
                el: el,
                visible: isVisible(el),
                items: itemSelector ? el.querySelectorAll(itemSelector).length : 0
            });
        }
        return snap;
    }
    // Prefer newly mounted nodes, but also catch reused React portals that were
    // empty/hidden before the click and became populated/visible after it.
    function fresh(selector, before, itemSelector) {
        var now = document.querySelectorAll(selector);
        var added = [], revealed = [];
        for (var i = 0; i < now.length; i++) {
            var el = now[i], prev = null;
            for (var j = 0; j < before.length; j++) {
                if (before[j].el === el) { prev = before[j]; break; }
            }
            if (!prev) {
                added.push(el);
            } else if ((!prev.visible && isVisible(el))
                || (itemSelector && prev.items === 0 && el.querySelectorAll(itemSelector).length > 0)) {
                revealed.push(el);
            }
        }
        return added.length ? added : revealed;
    }
    function backOut() {
        try {
            (document.activeElement || document.body).dispatchEvent(new KeyboardEvent(
                "keydown", { key: "Escape", code: "Escape", keyCode: 27, which: 27,
                             bubbles: true, cancelable: true }));
        } catch (e) {}
    }
    function findRow() {
        var rows = plumeListRows();
        for (var i = 0; i < rows.length; i++) {
            var link = rows[i].querySelector('a[role="link"][href]');
            if (link && M.threadId(link.href) === id) return rows[i];
        }
        return null;
    }

    var row = findRow();
    if (!row) return "no-row";
    try { row.scrollIntoView({ block: "nearest" }); } catch (e) {}

    // The "⋯" button is only mounted while the row is hovered.
    var hoverTarget = row.querySelector('a[role="link"]') || row;
    ["pointerover", "pointerenter", "mouseover", "mouseenter", "mousemove"].forEach(function (t) {
        try {
            hoverTarget.dispatchEvent(new MouseEvent(t,
                { bubbles: true, cancelable: true, view: window }));
        } catch (e) {}
    });
    var button = await until(function () {
        var c = row.querySelectorAll('[role="button"][aria-label], [aria-haspopup="menu"]');
        for (var i = 0; i < c.length; i++) {
            if (M.isMenuButton(c[i].getAttribute("aria-label"))) return c[i];
        }
        var pop = row.querySelectorAll('[aria-haspopup="menu"]');
        return pop.length === 1 ? pop[0] : null;
    }, 2000);
    if (!button) return "no-menu";

    var menusBefore = snapshot('[role="menu"]', '[role="menuitem"]');
    // The wait above let the page move on: Messenger's virtualised list may
    // have unmounted the row, or handed it to another chat (a list switched,
    // a new message reordering it). Its menu is then another chat's menu.
    var rowLink = row.isConnected ? row.querySelector('a[role="link"][href]') : null;
    if (!rowLink || M.threadId(rowLink.href) !== id) return "no-row";
    button.click();
    var item = await until(function () {
        var menus = fresh('[role="menu"]', menusBefore, '[role="menuitem"]');
        for (var m = 0; m < menus.length; m++) {
            var items = menus[m].querySelectorAll('[role="menuitem"]');
            for (var i = 0; i < items.length; i++) {
                if (M.isDeleteItem(label(items[i]))) return items[i];
            }
        }
        return null;
    }, 2500);
    if (!item) { backOut(); return "no-item"; }

    var dialogsBefore = snapshot('[role="dialog"], [role="alertdialog"]', '[role="button"], button');
    item.click();
    var confirm = await until(function () {
        var dialogs = fresh('[role="dialog"], [role="alertdialog"]', dialogsBefore, '[role="button"], button');
        for (var d = 0; d < dialogs.length; d++) {
            var buttons = dialogs[d].querySelectorAll('[role="button"], button');
            for (var i = 0; i < buttons.length; i++) {
                if (buttons[i].getAttribute("aria-disabled") === "true") continue;
                if (M.isConfirm(label(buttons[i]))) return buttons[i];
            }
        }
        return null;
    }, 3000);
    if (!confirm) { backOut(); return "no-confirm"; }

    confirm.click();
    var gone = await until(function () { return !findRow(); }, 6000);
    return gone ? "ok" : "timeout";
    """#
}
