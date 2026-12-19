import Foundation
import PlumeCore
import QuartzCore
import WebKit

/// Abstraction over Messenger's live web view so `PlumeBubble` operates
/// without importing `PlumeWeb` or embedding raw JavaScript strings.
public protocol BubblePageBridge: AnyObject {
    var webView: WKWebView { get }
    func fetchConversations(limit: Int, completion: @escaping ([BubbleConversation]) -> Void)
    func expandConversationList(completion: @escaping () -> Void)
    func fetchConversationSnapshot(limit: Int, completion: @escaping (ConversationSnapshot?) -> Void)
    func switchSidebar(to target: String, completion: @escaping (Bool) -> Void)
    func deleteConversation(_ conversation: BubbleConversation, completion: @escaping (Bool) -> Void)
    func setCardThreadMode(active: Bool)
    func injectThreadHelpers(completion: @escaping () -> Void)
    func openThread(url: URL, force: Bool, preferredSource: String?, completion: @escaping (Bool) -> Void)
    func scrollToLatest(completion: @escaping (_ settled: Bool) -> Void)
    func hideSkipLinks()
    func detectTheater(completion: @escaping (Bool) -> Void)
}

/// Bubble mode's one view of the user's conversations: every list Messenger's
/// sidebar can show (the inbox, the Groups and Communities tabs, a community's
/// channels), read on demand and merged in a `UnifiedConversationStore`.
///
/// The page shows one list at a time, and bubble mode used to take whichever
/// it was for all of them: opening a community channel turned the sidebar
/// into that community's channel list, and every personal chat's bubble went.
/// Shared by the chain and the picker, so neither can undo the other.
final class BubbleConversationFeed {
    private let bridge: BubblePageBridge
    private(set) var store = UnifiedConversationStore()
    /// Bumped by every scan and by `cancelScan`; a step from an older scan
    /// finds it changed and stops, wherever it was.
    private var scanGeneration: UInt64 = 0
    private(set) var isScanning = false
    /// A refresh asked for mid-scan; one plain read once the scan is done.
    private var refreshAfterScan: Int?
    private var lastFullScan: CFTimeInterval = -.infinity

    /// After a read changed what the store holds.
    var onChange: () -> Void = {}

    /// Switching tabs re-renders Messenger's whole list; not on every message.
    static let fullScanInterval: CFTimeInterval = 4
    /// Long enough for React to mount the rows of the tab just clicked.
    static let mountDelay: TimeInterval = 0.32
    static let maxSideTabs = 2

    init(bridge: BubblePageBridge) {
        self.bridge = bridge
    }

    func seed(_ conversations: [BubbleConversation], pageURL: URL?) {
        guard let partition = UnifiedConversationStore.classify(
            conversations: conversations, activeTab: "", pageURL: pageURL) else { return }
        store.update(partition: partition, conversations: conversations)
    }

    func merged(limit: Int? = nil) -> [BubbleConversation] { store.merged(limit: limit) }
    func markRead(id: String) { store.markRead(id: id) }
    func remove(id: String) { store.remove(id: id) }
    func preferredSource(forID id: String) -> String? { store.preferredSource(forID: id) }

    /// `allowTabSwitch` only while nobody is looking at the page (the card is
    /// folded or shows the picker): a full scan at most every few seconds,
    /// otherwise a read of the list on screen.
    func refresh(limit: Int, allowTabSwitch: Bool) {
        if isScanning {
            refreshAfterScan = max(refreshAfterScan ?? 0, limit)
            return
        }
        if allowTabSwitch, CACurrentMediaTime() - lastFullScan >= Self.fullScanInterval {
            scan(limit: limit, includeGroups: false)
        } else {
            readCurrent(limit: limit)
        }
    }

    /// Read only the list on screen and file it where it belongs.
    func readCurrent(limit: Int, completion: (() -> Void)? = nil) {
        bridge.fetchConversationSnapshot(limit: limit) { [weak self] snap in
            guard let self else { return }
            if let snap, self.file(snap, batch: nil) { self.onChange() }
            completion?()
        }
    }

    @discardableResult
    private func file(_ snap: ConversationSnapshot, batch: UInt64?) -> Bool {
        guard !snap.items.isEmpty, let partition = snap.partition else { return false }
        store.update(partition: partition, conversations: snap.items, batchRevision: batch)
        return true
    }

    /// Read the list on screen, then the other lists the page offers, and
    /// end on the inbox. `completion` runs only if no newer scan or cancel
    /// overtook this one.
    func scan(limit: Int, includeGroups: Bool, completion: (() -> Void)? = nil) {
        scanGeneration &+= 1
        let gen = scanGeneration
        isScanning = true
        lastFullScan = CACurrentMediaTime()
        let batch = store.beginBatch()
        bridge.fetchConversationSnapshot(limit: limit) { [weak self] snap in
            guard let self, self.scanGeneration == gen else { return }
            guard let snap else { self.finishScan(completion); return }
            self.file(snap, batch: batch)
            let read: Set<String> = snap.activeTab.isEmpty ? [] : [snap.activeTab]
            let plan = UnifiedConversationStore.scanPlan(
                activeTab: snap.activeTab, availableTabs: snap.availableTabs,
                inCommunityFolder: snap.inCommunityFolder, includeGroups: includeGroups,
                maxSideTabs: Self.maxSideTabs)
            let sideUsed = plan.filter { $0 != "all" }.count
            self.step(plan, read: read, sideLeft: Self.maxSideTabs - sideUsed,
                      includeGroups: includeGroups, limit: limit, batch: batch, gen: gen,
                      completion: completion)
        }
    }

    private func step(_ pending: [String], read: Set<String>, sideLeft: Int, includeGroups: Bool,
                      limit: Int, batch: UInt64, gen: UInt64, completion: (() -> Void)?) {
        guard scanGeneration == gen else { return }
        guard let target = pending.first else { finishScan(completion); return }
        var rest = Array(pending.dropFirst())
        var read = read
        read.insert(target)
        bridge.switchSidebar(to: target) { [weak self] switched in
            guard let self, self.scanGeneration == gen else { return }
            guard switched else {
                self.step(rest, read: read, sideLeft: sideLeft, includeGroups: includeGroups,
                          limit: limit, batch: batch, gen: gen, completion: completion)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.mountDelay) { [weak self] in
                guard let self, self.scanGeneration == gen else { return }
                self.bridge.fetchConversationSnapshot(limit: limit) { [weak self] snap in
                    guard let self, self.scanGeneration == gen else { return }
                    var sideLeft = sideLeft
                    if let snap {
                        self.file(snap, batch: batch)
                        // Back from a community's channels, the inbox shows
                        // its tabs for the first time in this scan.
                        if target == "all", rest.isEmpty, sideLeft > 0 {
                            let more = UnifiedConversationStore.scanPlan(
                                activeTab: snap.activeTab, availableTabs: snap.availableTabs,
                                inCommunityFolder: false, includeGroups: includeGroups,
                                alreadyRead: read, maxSideTabs: sideLeft)
                                .filter { $0 != "all" }
                            if !more.isEmpty {
                                sideLeft -= more.count
                                rest = more + ["all"]
                            }
                        }
                    }
                    self.step(rest, read: read, sideLeft: sideLeft, includeGroups: includeGroups,
                              limit: limit, batch: batch, gen: gen, completion: completion)
                }
            }
        }
    }

    private func finishScan(_ completion: (() -> Void)?) {
        isScanning = false
        onChange()
        completion?()
        if let limit = refreshAfterScan {
            refreshAfterScan = nil
            readCurrent(limit: limit)
        }
    }

    /// Stop a scan in flight, e.g. because a thread is being opened and its
    /// own search must not have the sidebar switched under it.
    func cancelScan() {
        scanGeneration &+= 1
        isScanning = false
        refreshAfterScan = nil
    }

    /// Leaving bubble mode: the main window expects the whole inbox, not a
    /// tab a scan or a thread search left selected. A community's channel
    /// list is left alone: the page is on one of its channels, and the way
    /// back from there can be a navigation.
    func restoreInboxTab() {
        // Strong on purpose: this runs as bubble mode is torn down, and the
        // bridge goes with it; the closure is short-lived and owns no cycle.
        let bridge = self.bridge
        bridge.fetchConversationSnapshot(limit: 1) { snap in
            guard let snap, !snap.inCommunityFolder,
                  !snap.activeTab.isEmpty, snap.activeTab != "all" else { return }
            bridge.switchSidebar(to: "all") { _ in }
        }
    }
}
