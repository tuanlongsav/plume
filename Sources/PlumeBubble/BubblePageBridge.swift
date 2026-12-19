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
    /// Asks first. `preferredSource`: the sidebar list to try when the row
    /// is not in the one on screen.
    func deleteConversation(_ conversation: BubbleConversation, preferredSource: String?,
                            completion: @escaping (Bool) -> Void)
    func setCardThreadMode(active: Bool)
    func injectThreadHelpers(completion: @escaping () -> Void)
    func openThread(url: URL, force: Bool, preferredSource: String?, completion: @escaping (Bool) -> Void)
    /// Make an `openThread` still searching the page give up.
    func cancelOpenThread()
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
    /// Bumped whenever the store is changed by hand (`markRead`, `remove`)
    /// or a scan starts or stops: a plain read already in flight then is
    /// older than that change and must not undo it.
    private var readGeneration: UInt64 = 0
    /// From `beginDelete` to `endDelete`: Messenger's own delete flow owns
    /// the sidebar. A scan switching lists under it would take the row away
    /// mid-flow, and the flow reads a row that is gone as a chat deleted.
    /// Counted: a second delete asked for meanwhile is refused at once, and
    /// its end must not unlock the first.
    private var deletesInFlight = 0
    var isDeleting: Bool { deletesInFlight > 0 }
    /// A scan was stopped or turned away for a delete; see `endDelete`.
    private var scanCutByDelete = false

    /// After a read changed what the store holds.
    var onChange: () -> Void = {}

    /// Switching tabs re-renders Messenger's whole list; not on every message.
    static let fullScanInterval: CFTimeInterval = 4
    /// Long enough for React to mount the rows of the tab just clicked.
    static let mountDelay: TimeInterval = 0.32
    static let maxSideTabs = 2
    /// Communities opened one by one when their tab lists only folders.
    static let maxFolders = 3

    private let mountDelay: TimeInterval

    init(bridge: BubblePageBridge, mountDelay: TimeInterval = BubbleConversationFeed.mountDelay) {
        self.bridge = bridge
        self.mountDelay = mountDelay
    }

    func seed(_ conversations: [BubbleConversation], activeTab: String, pageURL: URL?) {
        guard let partition = UnifiedConversationStore.classify(
            conversations: conversations, activeTab: activeTab, pageURL: pageURL) else { return }
        store.update(partition: partition, conversations: conversations)
    }

    func merged(limit: Int? = nil) -> [BubbleConversation] { store.merged(limit: limit) }
    func markRead(id: String) {
        readGeneration &+= 1
        store.markRead(id: id)
    }
    /// A scan step or a plain read already in flight was taken while the
    /// chat was still listed and would file it back: both are dropped.
    func remove(id: String) {
        cancelScan()
        store.remove(id: id)
    }
    func preferredSource(forID id: String) -> String? { store.preferredSource(forID: id) }

    /// `allowTabSwitch` only while nobody is looking at the page (the card is
    /// folded or shows the picker): a full scan at most every few seconds,
    /// otherwise a read of the list on screen.
    func refresh(limit: Int, allowTabSwitch: Bool) {
        if isScanning || isDeleting {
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
    /// `appendingOlder`: the read follows a "load more" scroll (see
    /// `UnifiedConversationStore.update`).
    func readCurrent(limit: Int, appendingOlder: Bool = false, completion: (() -> Void)? = nil) {
        let gen = readGeneration
        bridge.fetchConversationSnapshot(limit: limit) { [weak self] snap in
            guard let self else { return }
            if self.readGeneration == gen, let snap,
               self.file(snap, batch: nil, appendingOlder: appendingOlder) {
                self.onChange()
            }
            completion?()
        }
    }

    /// `target`: the sidebar list a scan step switched to. A community's
    /// folder is filed as that folder even if the page's URL has not caught
    /// up with the click yet.
    @discardableResult
    private func file(_ snap: ConversationSnapshot, batch: UInt64?,
                      appendingOlder: Bool = false, target: String? = nil) -> Bool {
        guard !snap.items.isEmpty else { return false }
        var partition = snap.partition
        if let target, target.hasPrefix("community:") {
            let folder = String(target.dropFirst("community:".count))
            if snap.items.allSatisfy({ ThreadURL.communityFolder(from: $0.url) == folder }) {
                partition = .communityFolder(folder)
            }
        }
        guard let partition else { return false }
        // A list left scrolled down (the picker's "load more", the user in
        // the main window) starts at older rows: they must not lead.
        store.update(partition: partition, conversations: snap.items, batchRevision: batch,
                     appendingOlder: appendingOlder || snap.scrolledDown)
        return true
    }

    /// Read the list on screen, then the other lists the page offers, and
    /// end on the inbox. `completion` runs only if no newer scan or cancel
    /// overtook this one, and never for a scan asked for during a delete.
    func scan(limit: Int, includeGroups: Bool, completion: (() -> Void)? = nil) {
        guard !isDeleting else { scanCutByDelete = true; return }
        scanGeneration &+= 1
        readGeneration &+= 1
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
        bridge.switchSidebar(to: target) { [weak self] switched in
            guard let self, self.scanGeneration == gen else { return }
            // A list that could not be shown was not read: it stays out of
            // `read`, so a later plan may still reach it another way.
            guard switched else {
                self.step(rest, read: read, sideLeft: sideLeft, includeGroups: includeGroups,
                          limit: limit, batch: batch, gen: gen, completion: completion)
                return
            }
            // Between two community folders the scan passes the Communities
            // tab again; only its first read may add folders to open.
            let firstRead = !read.contains(target)
            let read = read.union([target])
            DispatchQueue.main.asyncAfter(deadline: .now() + self.mountDelay) { [weak self] in
                guard let self, self.scanGeneration == gen else { return }
                self.bridge.fetchConversationSnapshot(limit: limit) { [weak self] snap in
                    guard let self, self.scanGeneration == gen else { return }
                    var sideLeft = sideLeft
                    if let snap {
                        self.file(snap, batch: batch, target: target)
                        // The Communities tab may list communities, not their
                        // channels: open a few of them, then on to the rest
                        // (which always ends on the inbox).
                        if target == "communities", firstRead {
                            rest = UnifiedConversationStore.communityFolderSteps(
                                after: snap, alreadyRead: read, maxFolders: Self.maxFolders) + rest
                        }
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
        readGeneration &+= 1
        isScanning = false
        refreshAfterScan = nil
    }

    /// A chat is about to be deleted (the confirmation included): stop the
    /// scan in flight and start no other until `endDelete`. A `refresh`
    /// meanwhile is kept for then; plain reads still go through.
    func beginDelete() {
        deletesInFlight += 1
        guard deletesInFlight == 1 else { return }
        scanCutByDelete = isScanning
        cancelScan()
    }

    /// The delete ended, either way. True when a scan was stopped or turned
    /// away for it: the lists are then not all up to date, the sidebar may
    /// be on the tab that scan had reached, and the next refresh is a full
    /// scan, which ends on the inbox. (After a chat was removed the kept
    /// refresh is gone too: see `remove`.)
    @discardableResult
    func endDelete() -> Bool {
        guard isDeleting else { return false }
        deletesInFlight -= 1
        guard !isDeleting else { return false }
        let cut = scanCutByDelete
        scanCutByDelete = false
        if cut { lastFullScan = -.infinity }
        if let limit = refreshAfterScan {
            refreshAfterScan = nil
            readCurrent(limit: limit)
        }
        return cut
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
