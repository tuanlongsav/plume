import Foundation

extension InjectedScript {
    /// Which notification owns the banner of each tag. Native code keys a
    /// tagged banner on the tag alone (`NotificationID.identifier`), so a newer
    /// notification for the same conversation replaces the older banner; the
    /// older one's close() must then do nothing, as in the Notifications
    /// spec, or it takes the newer banner down. No DOM in here, so the tests
    /// run it in a bare JSContext.
    public static let notifyTagsJS = #"""
    (function (g) {
        var MAX = 500;   // the page may never call close()
        g.__plumeNotifyTags = function () {
            var owners = new Map();   // tag -> id of the notification showing it
            return {
                shown: function (tag, id) {
                    var key = String(tag || "");
                    if (!key) return undefined;
                    var prev = owners.get(key);
                    // Re-inserted, so Map order is least recently shown first.
                    owners.delete(key);
                    owners.set(key, id);
                    while (owners.size > MAX) owners.delete(owners.keys().next().value);
                    return prev;
                },
                // A tag no longer in the table closes as it always did.
                closes: function (tag, id) {
                    var key = String(tag || "");
                    if (!key) return true;
                    var owner = owners.get(key);
                    if (owner !== undefined && owner !== id) return false;
                    owners.delete(key);
                    return true;
                }
            };
        };
    })(typeof window !== "undefined" ? window : this);
    """#

    /// Reroutes the web `Notification` API to native macOS notifications and
    /// lets a native click reopen the right thread.
    static let notificationBridgeJS = #"""
        // --- Native notification bridge --------------------------------
        const live = new Map();   // id -> Notification instance
        const MAX_LIVE = 500;     // cap so a long session can't grow this forever
        const tags = window.__plumeNotifyTags();
        let seq = 0;

        const NativeNotification = function (title, options) {
            options = options || {};
            const id = ++seq;
            this._id = id;
            this._closed = false;
            this._listeners = { click: [], close: [], error: [], show: [] };
            this.title = title;
            this.body = options.body || "";
            this.icon = options.icon || "";
            this.tag = options.tag || "";
            this.data = options.data;
            this.onclick = null;
            this.onclose = null;
            this.onerror = null;
            this.onshow = null;
            const replaced = tags.shown(this.tag, id);
            if (replaced !== undefined && replaced !== id) {
                live.delete(replaced);
            }
            live.set(id, this);
            // Evict the oldest entries if the page never calls close().
            // Map preserves insertion order, so the first key is the oldest.
            while (live.size > MAX_LIVE) {
                const oldest = live.keys().next().value;
                if (oldest === undefined) break;
                live.delete(oldest);
            }
            post("notify", {
                id: id,
                title: String(title || ""),
                body: String(this.body || ""),
                // Native keys the banner on it, so a newer notification for
                // the same thread replaces the last one (and close() finds it).
                tag: String(this.tag || "")
            });
            // Fire onshow / show listeners after the caller has had a chance to
            // attach them (the spec delivers it asynchronously).
            const self = this;
            setTimeout(function () {
                if (!self._closed) self._dispatch("show");
            }, 0);
        };
        NativeNotification.prototype._dispatch = function (type) {
            const ev = {
                type: type,
                target: this,
                currentTarget: this,
                preventDefault: function () {},
                stopPropagation: function () {}
            };
            const handler = this["on" + type];
            if (typeof handler === "function") {
                try { handler.call(this, ev); } catch (e) {}
            }
            const list = this._listeners && this._listeners[type];
            if (!list || !list.length) return;
            const snapshot = list.slice();
            for (let i = 0; i < snapshot.length; i++) {
                const entry = snapshot[i];
                if (entry.once) this.removeEventListener(type, entry.fn);
                try { entry.fn.call(this, ev); } catch (e) {}
            }
        };
        NativeNotification.prototype.close = function () {
            if (this._closed) return;
            this._closed = true;
            live.delete(this._id);
            // A newer notification with this tag owns the banner now; still
            // dispatch the close event to this instance's listeners.
            if (tags.closes(this.tag, this._id)) {
                post("notifyClose", { id: this._id, tag: String(this.tag || "") });
            }
            this._dispatch("close");
        };
        NativeNotification.prototype.addEventListener = function (type, cb, opts) {
            if (typeof cb !== "function") return;
            const list = this._listeners && this._listeners[type];
            if (!list) return;
            for (let i = 0; i < list.length; i++) {
                if (list[i].fn === cb) return;
            }
            const once = !!(opts && typeof opts === "object" && opts.once);
            list.push({ fn: cb, once: once });
        };
        NativeNotification.prototype.removeEventListener = function (type, cb) {
            const list = this._listeners && this._listeners[type];
            if (!list) return;
            for (let i = list.length - 1; i >= 0; i--) {
                if (list[i].fn === cb) list.splice(i, 1);
            }
        };
        NativeNotification.requestPermission = function (cb) {
            const result = "granted";
            if (typeof cb === "function") cb(result);
            return Promise.resolve(result);
        };
        Object.defineProperty(NativeNotification, "permission", {
            get: function () { return "granted"; }
        });
        Object.defineProperty(NativeNotification, "maxActions", { get: function () { return 0; } });

        try {
            Object.defineProperty(window, "Notification", {
                configurable: true,
                writable: true,
                value: NativeNotification
            });
        } catch (e) {
            window.Notification = NativeNotification;
        }

        // Called by native when the user clicks a delivered notification.
        window.__plumeActivateNotification = function (id) {
            const n = live.get(id);
            if (!n) { return false; }
            try { window.focus(); } catch (e) {}
            n._dispatch("click");
            return true;
        };

    """#
}
