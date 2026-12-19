import Foundation

extension InjectedScript {
    /// Recognising Messenger's own "New message" control. No DOM in here, so
    /// the tests run it in a bare JSContext. By its link target first (`/new`
    /// on messenger.com, `/messages/new` on facebook.com), then by its exact,
    /// accent-folded label; "Tin nhắn mới" is also the label of the "jump to
    /// new messages" pill, which `newMessage()` excludes by looking only
    /// outside the open conversation.
    public static let newMessageMatchJS = #"""
    (function (g) {
        \#(InjectedScript.normJS)
        var LABELS = ["new message", "tin nhan moi"];
        g.__plumeNewMessage = {
            isComposePath: function (path) {
                var p = String(path || "").replace(/\/+$/, "");
                return p === "/new" || p === "/messages/new";
            },
            isComposeLabel: function (label) { return LABELS.indexOf(norm(label)) !== -1; }
        };
    })(typeof window !== "undefined" ? window : this);
    """#

    /// Recognising the controls above Messenger's chat list: its tabs ("All",
    /// "Unread", "Groups", "Communities") and the way back to the chats from a
    /// community's channel list. No DOM in here, so the tests run it in a bare
    /// JSContext. Exact, accent-folded labels only: "Nhóm" must never match a
    /// chat named "Nhóm bạn thân".
    public static let inboxNavMatchJS = #"""
    (function (g) {
        \#(InjectedScript.normJS)
        var KINDS = ["all", "unread", "groups", "communities", "chatsNav"];
        var LABELS = {
            all: ["all", "tat ca", "inbox", "hop thu"],
            unread: ["unread", "chua doc"],
            groups: ["groups", "nhom"],
            communities: ["communities", "cong dong"],
            chatsNav: ["chats", "doan chat", "back to chats", "quay lai doan chat", "inbox", "hop thu"]
        };
        g.__plumeInboxNavLabels = {
            kindOf: function (label) {
                var n = norm(label);
                for (var i = 0; i < KINDS.length; i++) {
                    if (LABELS[KINDS[i]].indexOf(n) !== -1) return KINDS[i];
                }
                return "";
            },
            is: function (label, kind) {
                return !!LABELS[kind] && LABELS[kind].indexOf(norm(label)) !== -1;
            }
        };
    })(typeof window !== "undefined" ? window : this);
    """#

    /// Reading and switching which list the sidebar shows, for bubble mode's
    /// unified scan and for opening a chat whose row is in another list. On
    /// demand only. Looks in the navigation landmarks, never in the open
    /// conversation, the top bar or the rows themselves, and only at exact
    /// labels; a tab already selected is not clicked again, and a control
    /// that is a link is clicked only when it stays on the site. Part of
    /// `threadHelpersJS`, so a page whose document-start script predates it
    /// gets it with the helpers.
    public static let sidebarNavJS = #"""
    (function () {
        function folderOfPath(path) {
            var m = /^\/(?:messages\/)?c\/([^\/?#]+)/.exec(String(path || ""));
            return m ? m[1] : "";
        }
        // Same site only: a link out of Messenger is never one to click.
        function pathOf(el) {
            var href = el.getAttribute && el.getAttribute("href");
            if (!href) return "";
            try {
                var u = new URL(href, location.href);
                if (u.protocol !== location.protocol || u.host !== location.host) return "";
                return u.pathname;
            } catch (e) { return ""; }
        }
        function outside(el) {
            return !el.closest('[role="main"]') && !el.closest('[role="banner"]');
        }
        function navControls() {
            var out = [], seen = new Set();
            var navs = document.querySelectorAll('[role="navigation"]');
            for (var n = 0; n < navs.length; n++) {
                var els = navs[n].querySelectorAll(
                    '[role="tab"], [role="button"], [role="radio"], [role="link"], a, button');
                for (var i = 0; i < els.length; i++) {
                    var el = els[i];
                    if (!outside(el) || el.closest('[role="grid"]') || el.closest('[role="row"]')) continue;
                    var li = el.closest('[role="listitem"]');
                    if (li && li.querySelector('a[href*="/t/"]')) continue;   // a channel row
                    if (!seen.has(el)) { seen.add(el); out.push(el); }
                }
            }
            return out;
        }
        function labelOf(el) {
            return String(el.getAttribute("aria-label") || el.textContent || "");
        }
        function kindOf(L, el) {
            var label = labelOf(el);
            return label.length > 30 ? "" : L.kindOf(label);
        }
        // A labelled control that is a link (`<a href>`): its label alone
        // does not make it safe to click. Controls without a link are.
        function staysOnSite(el) {
            var href = el.getAttribute && el.getAttribute("href");
            return !href || pathOf(el) !== "";
        }
        // Whether the chat list is scrolled away from its newest rows (the
        // picker's "load more", the user in the main window): the rows
        // mounted then are older ones. The same scroll area
        // `__plumeExpandConvList` moves.
        function listScrolledDown() {
            try {
                var seed = plumeListRows()[0];
                var el = seed && seed.parentElement;
                for (var d = 0; d < 14 && el; d++, el = el.parentElement) {
                    if (!(el.scrollHeight > el.clientHeight + 40)) continue;
                    return el.scrollTop > 40;
                }
            } catch (e) {}
            return false;
        }
        function isOn(el) {
            return el.getAttribute("aria-selected") === "true" ||
                   el.getAttribute("aria-pressed") === "true" ||
                   el.getAttribute("aria-checked") === "true" ||
                   el.getAttribute("aria-current") === "page";
        }
        var TABS = ["all", "unread", "groups", "communities"];
        // Communities listed by their folder (`c/<folder>/`), not yet by
        // their channels: what a scan must open to read those channels.
        function communityFolders(max) {
            var out = [];
            var links = document.querySelectorAll('[role="navigation"] a[href]');
            for (var i = 0; i < links.length && out.length < max; i++) {
                if (!outside(links[i])) continue;
                var p = pathOf(links[i]), f = folderOfPath(p);
                if (f && p.indexOf("/t/") === -1 && out.indexOf(f) === -1) out.push(f);
            }
            return out;
        }

        window.__plumeSidebarState = function () {
            var st = { activeTab: "", availableTabs: [], inCommunityFolder: false,
                       communityFolders: [], scrolledDown: false, url: String(location.href) };
            try {
                st.scrolledDown = listScrolledDown();
                var L = window.__plumeInboxNavLabels;
                if (!L) return st;
                var els = navControls();
                for (var i = 0; i < els.length; i++) {
                    var k = kindOf(L, els[i]);
                    if (TABS.indexOf(k) === -1 || !staysOnSite(els[i])) continue;
                    if (st.availableTabs.indexOf(k) === -1) st.availableTabs.push(k);
                    if (!st.activeTab && isOn(els[i])) st.activeTab = k;
                }
                st.inCommunityFolder = !!folderOfPath(location.pathname) &&
                    st.availableTabs.indexOf("all") === -1;
                st.communityFolders = communityFolders(3);
            } catch (e) {}
            return st;
        };

        // `target`: "all", "unread", "groups", "communities", "chats" or
        // "community:<folder>". True when the sidebar shows it or a click to
        // show it was made; false when there is nothing to click.
        window.__plumeSwitchSidebar = function (target) {
            try {
                var L = window.__plumeInboxNavLabels;
                if (!L) return false;
                target = String(target || "");
                var i, el;
                if (target.indexOf("community:") === 0) {
                    var folder = target.slice(10);
                    if (!folder) return false;
                    if (folderOfPath(location.pathname) === folder) return true;
                    // The community itself is a row of the Communities list.
                    var links = document.querySelectorAll('[role="navigation"] a[href]');
                    for (i = 0; i < links.length; i++) {
                        var p = pathOf(links[i]);
                        if (outside(links[i]) && folderOfPath(p) === folder && p.indexOf("/t/") === -1) {
                            links[i].click();
                            return true;
                        }
                    }
                    return false;
                }
                var els = navControls();
                if (target !== "chats") {
                    for (i = 0; i < els.length; i++) {
                        if (kindOf(L, els[i]) !== target || !staysOnSite(els[i])) continue;
                        if (!isOn(els[i])) els[i].click();
                        return true;
                    }
                    if (target !== "all") return false;
                }
                // No inbox tabs: the sidebar is a community's channel list.
                // Its own way back to the chats, and nothing else — on the
                // inbox a link to the messages root would open a chat.
                if (target === "all" && !folderOfPath(location.pathname)) return false;
                for (i = 0; i < els.length; i++) {
                    el = els[i];
                    var label = labelOf(el);
                    if (label.length <= 30 && L.is(label, "chatsNav") && staysOnSite(el)) {
                        el.click();
                        return true;
                    }
                }
                for (i = 0; i < els.length; i++) {
                    var path = pathOf(els[i]);
                    if (path === "/messages" || path === "/messages/" ||
                        (path === "/" && /messenger\.com$/.test(location.hostname))) {
                        els[i].click();
                        return true;
                    }
                }
            } catch (e) {}
            return false;
        };
    })();
    """#

    /// Conversation keyboard navigation (adapted from Caprine browser.ts,
    /// MIT © Sindre Sorhus). Role-based selectors avoid Meta's hashed class
    /// churn; conversation-list rows live OUTSIDE the open thread ([role=main]).
    static let conversationNavJS = #"""
        // --- Conversation navigation (adapted from Caprine browser.ts,
        //     MIT © Sindre Sorhus). Role-based selectors avoid Meta's hashed
        //     class churn; conversation-list rows live OUTSIDE the open thread
        //     ([role=main]). No-ops harmlessly if the DOM shifts. -------------
        window.__plumeConv = (function () {
            function rows() { return plumeListRows(); }
            function click(row) {
                if (!row) return false;
                var link = row.querySelector('[role="link"]') ||
                           row.querySelector('[role="gridcell"]') || row;
                link.click();
                return true;
            }
            function selectedIndex() {
                var r = rows();
                for (var i = 0; i < r.length; i++) {
                    if (r[i].querySelector('[aria-current="page"]')) return i;
                }
                return -1;
            }
            return {
                jumpTo: function (n) { return click(rows()[n - 1]); },
                next: function () {
                    var r = rows(); if (!r.length) return false;
                    var i = selectedIndex();
                    return click(r[(i + 1 + r.length) % r.length] || r[0]);
                },
                prev: function () {
                    var r = rows(); if (!r.length) return false;
                    var i = selectedIndex();
                    if (i < 0) return click(r[0]);   // mirror next() from no selection
                    return click(r[(i - 1 + r.length) % r.length]);
                },
                nextUnread: function () {
                    var r = rows(); if (!r.length) return false;
                    var start = Math.max(0, selectedIndex());
                    for (var s = 1; s <= r.length; s++) {
                        var idx = (start + s) % r.length;
                        if (plumeRowUnread(r[idx])) return click(r[idx]);
                    }
                    return false;
                },
                // Messenger's own compose control, in the chat list's
                // navigation and never inside the open conversation or the
                // top bar. Clicked, not loaded: a page load would empty the
                // list. False when it is not there; native code decides.
                newMessage: function () {
                    var M = window.__plumeNewMessage;
                    if (!M) return false;
                    var first = rows()[0];
                    var scope = (first && first.closest('[role="navigation"]')) || document;
                    function outside(el) {
                        return !el.closest('[role="main"]') && !el.closest('[role="banner"]');
                    }
                    var links = scope.querySelectorAll('a[href]');
                    for (var i = 0; i < links.length; i++) {
                        var path = "";
                        try { path = new URL(links[i].href, location.href).pathname; } catch (e) { continue; }
                        if (outside(links[i]) && M.isComposePath(path)) { links[i].click(); return true; }
                    }
                    var labelled = scope.querySelectorAll('[role="button"][aria-label], a[aria-label]');
                    for (var j = 0; j < labelled.length; j++) {
                        if (outside(labelled[j]) && M.isComposeLabel(labelled[j].getAttribute("aria-label"))) {
                            labelled[j].click();
                            return true;
                        }
                    }
                    return false;
                },
                // The chat list's own search, not "Search Facebook" in the
                // top bar, which comes first in the document on facebook.com.
                find: function () {
                    var r = rows()[0];
                    var nav = r && r.closest('[role="navigation"]');
                    var el = nav && nav.querySelector('[type="search"]');
                    if (!el) {
                        var all = document.querySelectorAll('[type="search"]');
                        for (var i = 0; i < all.length && !el; i++) {
                            if (!all[i].closest('[role="banner"]')) el = all[i];
                        }
                    }
                    if (el) { el.focus(); return true; }
                    return false;
                }
            };
        })();

    """#

    /// On-demand inbox snapshot, virtualised list expander, facebook.com unread
    /// counter, and sidebar right-click hook.
    static let conversationSnapshotJS = #"""
        // --- Conversation list snapshot (chat bubbles) -----------------
        // Read ON DEMAND only — never an observer — so it costs nothing while
        // idle. Role/attr hooks only, so Meta's hashed class churn cannot break
        // it.
        //
        // NOTE ON WHAT THIS READS: name, avatar, unread flag, the last
        // message's first 80 characters, and the relative timestamp. The
        // preview IS message content: it is shown in the picker and searched
        // there, and it never leaves the machine. Collapsed bubbles still show
        // no message text — that is what the chat heads are for.
        function plumeRowName(firstLine, link) {
            // Fall back to the link's accessible name when innerText is empty
            // (virtualised row); for a 1:1 chat the first comma-segment is the name.
            var raw = firstLine || ((link && link.getAttribute('aria-label')) || '').split(',')[0];
            return String(raw || '').trim().slice(0, 60);
        }

        window.__plumeConvList = function (limit) {
            var out = [];
            try {
                var rows = plumeListRows();
                for (var i = 0; i < rows.length && out.length < limit; i++) {
                    var r = rows[i];
                    var link = r.querySelector('a[role="link"][href]');
                    var img = r.querySelector('img');
                    // Read the row's own lines rather than slicing the
                    // aria-label at its first comma: a group thread is named
                    // "An, Bình, Chi", so that split named the bubble "An" and
                    // left the rest of the group's name standing in for the
                    // last message.
                    var label = "", preview = "", time = "";
                    try {
                        var t = plumeRowLines(r);
                        label = t[0] || "";
                        var rest = t.slice(1);
                        preview = (rest[0] || "").slice(0, 80);
                        // The timestamp is the last SHORT line that reads as a
                        // duration or a clock time. Matching on shape, not on
                        // position: some rows end with a suggested reply
                        // ("Trả lời?"), which is not a timestamp.
                        var stampish = /^(\d{1,2}:\d{2}|vừa xong|now|just now|\d+\s*(giây|phút|giờ|ngày|tuần|tháng|năm|thg|s|m|h|d|w|mo|y))$/i;
                        for (var k = rest.length - 1; k >= 0; k--) {
                            var cand = rest[k];
                            if (cand !== preview && cand.length <= 14 && stampish.test(cand)) {
                                time = cand; break;
                            }
                        }
                    } catch (e) {}
                    label = plumeRowName(label, link);

                    var unread = plumeRowUnread(r, preview);
                    out.push({
                        href: link.href,
                        name: label,
                        preview: preview,
                        time: time,
                        avatar: img ? img.src : "",
                        unread: unread
                    });
                }
            } catch (e) { /* DOM shifted — return whatever we got */ }
            return JSON.stringify(out);
        };

        // Nudge Messenger's virtualised inbox so older threads enter the DOM
        // before the next `__plumeConvList` snapshot. Returns true when the
        // scroll position actually moved (more history may still be available).
        window.__plumeExpandConvList = function () {
            try {
                var seed = plumeListRows()[0];
                if (!seed) return false;
                var el = seed.parentElement;
                for (var d = 0; d < 14 && el; d++, el = el.parentElement) {
                    if (el.scrollHeight <= el.clientHeight + 40) continue;
                    var before = el.scrollTop;
                    var step = Math.max(el.clientHeight * 0.95, 560);
                    el.scrollTop = Math.min(el.scrollTop + step, el.scrollHeight);
                    return el.scrollTop > before + 1;
                }
            } catch (e) {}
            return false;
        };

        // The list and where it is, in one call: the rows alone cannot say
        // whether they are the inbox, a tab of it, or a community's channels.
        window.__plumeConvSnapshot = function (limit) {
            var st = { activeTab: "", availableTabs: [], inCommunityFolder: false,
                       communityFolders: [], scrolledDown: false, url: "" };
            try { if (window.__plumeSidebarState) st = window.__plumeSidebarState(); } catch (e) {}
            var items = [];
            try { items = JSON.parse(window.__plumeConvList(limit)); } catch (e) {}
            return JSON.stringify({
                items: items,
                activeTab: st.activeTab || "",
                availableTabs: st.availableTabs || [],
                inCommunityFolder: !!st.inCommunityFolder,
                communityFolders: st.communityFolders || [],
                scrolledDown: !!st.scrolledDown,
                url: st.url || String(location.href)
            });
        };

        // Unread chats in the list, for the Dock badge on facebook.com, whose
        // title count also takes in notifications Plume cannot clear. -1 when
        // the list cannot be read, so native code keeps the badge it has.
        window.__plumeUnreadCount = function () {
            try {
                var rows = plumeListRows(), n = 0;
                if (!rows.length) {
                    // Empty: either no chats, or the inbox is not in the DOM
                    // (card-thread clip / SPA settle). Only trust zero when the
                    // list grid is still mounted — otherwise a transient miss
                    // blanked the Dock badge on every new message while the
                    // bubble card was open.
                    return document.querySelector('[role="navigation"] [role="grid"]')
                        ? 0 : -1;
                }
                for (var i = 0; i < rows.length; i++) if (plumeRowUnread(rows[i])) n++;
                return n;
            } catch (e) { return -1; }
        };

        // --- Right-click a sidebar row → native menu (delete chat) ------
        // Only rows of the conversation list; a right-click anywhere else
        // keeps WebKit's own menu.
        document.addEventListener("contextmenu", function (e) {
            try {
                // Popup windows (calls, etc.) never open the sidebar delete menu;
                // leave WebKit's native context menu intact there.
                if (window.opener != null) return;
                var row = e.target && e.target.closest &&
                    e.target.closest('[role="row"], [role="listitem"]');
                if (!row || plumeListRows().indexOf(row) === -1) return;
                var link = row.querySelector('a[role="link"][href]');
                var name = plumeRowName(plumeRowLines(row)[0], link);
                e.preventDefault();
                e.stopPropagation();
                post("rowMenu", { href: link.href, name: name });
            } catch (err) {}
        }, true);
    """#
}
