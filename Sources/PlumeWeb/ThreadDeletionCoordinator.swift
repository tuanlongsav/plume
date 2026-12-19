import AppKit
import PlumeCore
import PlumeUI
import WebKit

/// Orchestrates Messenger's destructive delete-chat flow from the Conversation
/// menu, sidebar right-click menu, or bubble conversation picker.
final class ThreadDeletionCoordinator: NSObject {
    private weak var webView: WKWebView?
    private weak var pageBridge: MessengerPageBridge?
    /// The sidebar row a native right-click menu is currently open for.
    private var pendingRowDelete: (url: URL, name: String)?
    /// Prevents double-triggering the delete confirmation/flow while one is
    /// already fetching conversation metadata, confirming, or running.
    private var isDeleting = false

    func attach(webView: WKWebView, pageBridge: MessengerPageBridge) {
        self.webView = webView
        self.pageBridge = pageBridge
    }

    var canDeleteCurrentConversation: Bool { ThreadURL.isThread(webView?.url) }

    /// Menu path: delete the conversation that is open right now.
    func deleteCurrentConversation() {
        guard !isDeleting,
              let url = ThreadURL.canonical(from: webView?.url),
              let pageBridge
        else { return }
        isDeleting = true
        // The alert should name who is about to be deleted; the list knows.
        pageBridge.fetchConversations(limit: 80) { [weak self] convos in
            guard let self else { return }
            let id = ThreadURL.id(from: url)
            let name = convos.first { ThreadURL.id(from: $0.url) == id }?.name ?? ""
            self.presentConfirmationAndDelete(url: url, name: name, preferredSource: nil, completion: nil)
        }
    }

    /// Right-click on a row of Messenger's own sidebar (posted by the page).
    func handleRowMenu(_ body: [String: Any]) {
        guard let href = body["href"] as? String,
              let url = ThreadURL.canonical(from: URL(string: href)),
              let webView, let window = webView.window
        else { return }
        pendingRowDelete = (url, body["name"] as? String ?? "")
        let menu = NSMenu()
        menu.addItem(.deleteChat(target: self, action: #selector(deleteFromRowMenu)))
        let selected = menu.popUp(positioning: nil,
                                  at: webView.convert(window.mouseLocationOutsideOfEventStream, from: nil),
                                  in: webView)
        if !selected { pendingRowDelete = nil }
    }

    @objc private func deleteFromRowMenu() {
        guard let (url, name) = pendingRowDelete else { return }
        pendingRowDelete = nil
        confirmAndDeleteConversation(url: url, name: name)
    }

    /// Ask first — Messenger cannot restore a deleted chat — then run
    /// Messenger's own delete flow. `completion` gets true only when the
    /// conversation is really gone.
    /// `preferredSource`: the sidebar list (`groups`, `communities`,
    /// `community:<folder>`) the chat was read from, for when its row is not
    /// in the list on screen (the bubble picker lists every list at once).
    func confirmAndDeleteConversation(url: URL, name: String, preferredSource: String? = nil,
                                      completion: ((Bool) -> Void)? = nil) {
        guard !isDeleting else { completion?(false); return }
        isDeleting = true
        presentConfirmationAndDelete(url: url, name: name, preferredSource: preferredSource,
                                     completion: completion)
    }

    private func presentConfirmationAndDelete(url: URL, name: String, preferredSource: String?,
                                              completion: ((Bool) -> Void)?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = name.isEmpty
            ? L.t("Xoá đoạn chat này?", "Delete this chat?")
            : L.t("Xoá đoạn chat với “\(name)”?", "Delete the chat with “\(name)”?")
        alert.informativeText = L.t(
            "Toàn bộ tin nhắn trong đoạn chat sẽ bị xoá vĩnh viễn khỏi tài khoản của bạn. Không thể hoàn tác.",
            "Every message in this chat will be permanently deleted from your account. This can't be undone.")
        // Cancel first, so Return never deletes.
        alert.addButton(withTitle: L.t("Huỷ", "Cancel"))
        alert.addButton(withTitle: L.t("Xoá", "Delete")).hasDestructiveAction = true

        AlertPresenter.presentSheetOrModal(
            alert,
            preferredHost: webView?.window,
            holdOverlay: true,
            alwaysLiftFallback: true
        ) { [weak self] response in
            guard let self else { completion?(false); return }
            guard response == .alertSecondButtonReturn else {
                self.isDeleting = false
                completion?(false)
                return
            }
            self.runDelete(url: url, preferredSource: preferredSource, completion: completion)
        }
    }

    /// Only after the user confirmed. A row missing from the list on screen
    /// gets one more try in the list it was read from, which is shown for
    /// that and then put back to the inbox; the delete flow itself is
    /// unchanged (exact matches only, backs out when a step is missing).
    private func runDelete(url: URL, preferredSource: String?, completion: ((Bool) -> Void)?) {
        guard let pageBridge else {
            isDeleting = false
            completion?(false)
            return
        }
        let finish: (ThreadDeleteOutcome) -> Void = { [weak self] outcome in
            self?.isDeleting = false
            if let message = outcome.failureMessage { self?.showDeleteFailure(message) }
            completion?(outcome == .ok)
        }
        pageBridge.deleteThread(url: url) { [weak self, weak pageBridge] outcome in
            guard outcome == .noRow, let source = preferredSource, !source.isEmpty,
                  let self, let pageBridge else { finish(outcome); return }
            // Whatever was shown on the way (a route can stop half-way), the
            // sidebar is back on the inbox, and mounted, before anyone is
            // told: the bubbles read the list again as soon as this ends.
            let restore: (ThreadDeleteOutcome) -> Void = { [weak self, weak pageBridge] result in
                guard source != "all", let self, let pageBridge else { finish(result); return }
                self.showSidebar([["all"]], on: pageBridge) { _ in finish(result) }
            }
            self.showSidebar(Self.sidebarRoutes(to: source), on: pageBridge) { [weak pageBridge] shown in
                guard shown, let pageBridge else { restore(outcome); return }
                pageBridge.deleteThread(url: url, completion: restore)
            }
        }
    }

    /// The ways to show `source`, most direct first. The link to a
    /// community's folder exists only while the Communities tab is selected,
    /// so when the folder cannot be shown from the list on screen, that tab
    /// is shown first — and from another community's channel list, which
    /// has no tabs, the inbox before it.
    static func sidebarRoutes(to source: String) -> [[String]] {
        guard source.hasPrefix("community:") else { return [[source]] }
        return [[source], ["communities", source], ["all", "communities", source]]
    }

    /// Show the first of `routes` whose every list could be shown, waiting
    /// after each for its rows to mount; false when none could.
    private func showSidebar(_ routes: [[String]], on pageBridge: MessengerPageBridge,
                             completion: @escaping (Bool) -> Void) {
        guard let route = routes.first else { completion(false); return }
        let others = Array(routes.dropFirst())
        func step(_ pending: ArraySlice<String>) {
            guard let target = pending.first else { completion(true); return }
            pageBridge.switchSidebar(to: target) { [weak self, weak pageBridge] switched in
                guard let self, let pageBridge else { completion(false); return }
                guard switched else {
                    self.showSidebar(others, on: pageBridge, completion: completion)
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.mountDelay) {
                    step(pending.dropFirst())
                }
            }
        }
        step(route[...])
    }

    /// Long enough for React to mount the rows of the list just shown.
    private static let mountDelay: TimeInterval = 0.32

    private func showDeleteFailure(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L.t("Chưa xoá được đoạn chat", "Couldn't delete the chat")
        alert.informativeText = message
        AlertPresenter.presentSheetOrModal(
            alert,
            preferredHost: webView?.window,
            alwaysLiftFallback: true
        )
    }
}
