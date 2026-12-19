import AppKit
import WebKit
import XCTest
@testable import PlumeBubble
@testable import PlumeCore

/// A stand-in for Messenger's page: one sidebar that shows one list at a
/// time, and the rules for getting from one list to another.
private final class FakePage: BubblePageBridge {
    lazy var webView = WKWebView(frame: .zero)

    /// What the sidebar shows, as a `switchSidebar` target.
    var location = "all"
    var lists: [String: ConversationSnapshot] = [:]
    /// Like the real page: the inbox's tabs are gone inside a community's
    /// channel list, whose only way out is back to the chats; and a
    /// community's folder is linked only from the Communities tab.
    var canSwitch: (_ target: String, _ from: String) -> Bool = { target, from in
        if target == "all" { return true }
        if target.hasPrefix("community:") { return from == "communities" }
        return !from.hasPrefix("community:")
    }
    private(set) var switches: [String] = []

    /// Keep snapshot answers back until `releaseSnapshots`, each as the page
    /// was when it was asked.
    var holdSnapshots = false
    private var held: [() -> Void] = []
    private(set) var snapshotFetches = 0
    private(set) var expands = 0
    private(set) var cancelledOpens = 0
    private(set) var deletes: [(conversation: BubbleConversation, finish: (Bool) -> Void)] = []

    func releaseSnapshots() {
        let pending = held
        held = []
        pending.forEach { $0() }
    }

    func fetchConversations(limit: Int, completion: @escaping ([BubbleConversation]) -> Void) {
        completion(lists[location]?.items ?? [])
    }

    func expandConversationList(completion: @escaping () -> Void) {
        expands += 1
        completion()
    }

    func fetchConversationSnapshot(limit: Int, completion: @escaping (ConversationSnapshot?) -> Void) {
        snapshotFetches += 1
        let snap = lists[location]
        if holdSnapshots { held.append { completion(snap) } } else { completion(snap) }
    }

    func switchSidebar(to target: String, completion: @escaping (Bool) -> Void) {
        switches.append(target)
        let ok = canSwitch(target, location)
        if ok { location = target }
        completion(ok)
    }

    func deleteConversation(_ conversation: BubbleConversation, preferredSource: String?,
                            completion: @escaping (Bool) -> Void) {
        deletes.append((conversation, completion))
    }

    func setCardThreadMode(active: Bool) {}
    func injectThreadHelpers(completion: @escaping () -> Void) { completion() }
    func openThread(url: URL, force: Bool, preferredSource: String?, completion: @escaping (Bool) -> Void) {}
    func cancelOpenThread() { cancelledOpens += 1 }
    func scrollToLatest(completion: @escaping (_ settled: Bool) -> Void) { completion(true) }
    func hideSkipLinks() {}
    func detectTheater(completion: @escaping (Bool) -> Void) { completion(false) }
}

private let fb = "https://www.facebook.com/messages/"

private func chat(_ id: String, _ time: String = "") -> BubbleConversation {
    BubbleConversation(url: URL(string: "\(fb)t/\(id)/")!, name: "P\(id)", preview: "hi", time: time)
}

private func channel(_ id: String, folder: String) -> BubbleConversation {
    BubbleConversation(url: URL(string: "\(fb)c/\(folder)/t/\(id)/")!, name: "C\(id)", preview: "yo")
}

private let inboxTabs = ["all", "unread", "groups", "communities"]

private func inbox(_ items: [BubbleConversation], scrolledDown: Bool = false) -> ConversationSnapshot {
    ConversationSnapshot(items: items, activeTab: "all", availableTabs: inboxTabs,
                         scrolledDown: scrolledDown)
}

/// Bubble mode reads Messenger's lists by switching the one sidebar between
/// them, while a thread open and the delete flow drive that same sidebar.
final class BubbleConversationFeedTests: XCTestCase {

    private var page: FakePage!
    private var feed: BubbleConversationFeed!

    override func setUp() {
        super.setUp()
        page = FakePage()
        feed = BubbleConversationFeed(bridge: page, mountDelay: 0)
    }

    private func ids(_ convos: [BubbleConversation]) -> [String] { convos.map(\.id) }

    // MARK: Delete against scans and reads

    // The delete flow takes its row going away as the chat deleted: a scan
    // switching lists under it must stop, and none may start until it ends.
    func testDeleteStopsTheScanAndHoldsOthersOff() {
        page.lists["all"] = inbox([chat("a"), chat("b")])
        page.holdSnapshots = true
        feed.scan(limit: 10, includeGroups: true)
        XCTAssertTrue(feed.isScanning)

        feed.beginDelete()
        XCTAssertFalse(feed.isScanning)
        page.releaseSnapshots()                     // the stopped scan's first read
        XCTAssertEqual(page.switches, [])
        XCTAssertTrue(feed.store.isEmpty)

        var completed = false
        feed.scan(limit: 10, includeGroups: true) { completed = true }
        feed.refresh(limit: 10, allowTabSwitch: true)
        XCTAssertFalse(feed.isScanning)
        XCTAssertEqual(page.snapshotFetches, 1)

        // A second delete asked for meanwhile is refused at once; its end
        // must not unlock the first.
        feed.beginDelete()
        XCTAssertFalse(feed.endDelete())
        XCTAssertTrue(feed.isDeleting)
        feed.refresh(limit: 10, allowTabSwitch: true)
        XCTAssertEqual(page.snapshotFetches, 1)

        page.holdSnapshots = false
        XCTAssertTrue(feed.endDelete())             // a scan was cut
        XCTAssertFalse(feed.isDeleting)
        XCTAssertFalse(completed)
        // The refresh kept for the end: one plain read, no tab switched.
        XCTAssertEqual(page.snapshotFetches, 2)
        XCTAssertEqual(page.switches, [])
        XCTAssertEqual(ids(feed.merged()), ["a", "b"])
        // The cut scan may have left a tab selected: the next refresh is a
        // full scan although the last one started a moment ago.
        feed.refresh(limit: 10, allowTabSwitch: true)
        XCTAssertTrue(feed.isScanning)
        XCTAssertEqual(page.switches, ["communities"])
        feed.cancelScan()
    }

    func testDeleteWithoutAScanCutsNothing() {
        page.lists["all"] = inbox([chat("a")])
        feed.beginDelete()
        XCTAssertFalse(feed.endDelete())
        XCTAssertEqual(page.snapshotFetches, 0)
        XCTAssertFalse(feed.endDelete())            // unbalanced: no effect
        XCTAssertFalse(feed.isDeleting)
    }

    // A read or a scan step taken while the chat was still listed lands
    // after it was deleted: it must not bring the chat back.
    func testRemoveDropsReadsAlreadyInFlight() {
        page.lists["all"] = inbox([chat("a"), chat("b")])
        feed.seed([chat("a"), chat("b")], activeTab: "all", pageURL: nil)
        page.holdSnapshots = true

        feed.readCurrent(limit: 10)
        feed.remove(id: "a")
        page.releaseSnapshots()
        XCTAssertEqual(ids(feed.merged()), ["b"])

        feed.scan(limit: 10, includeGroups: true)
        feed.remove(id: "b")
        XCTAssertFalse(feed.isScanning)
        page.releaseSnapshots()
        XCTAssertTrue(feed.store.isEmpty)
        XCTAssertEqual(page.switches, [])

        // A read asked for after the delete is the page as it is now.
        page.holdSnapshots = false
        page.lists["all"] = inbox([chat("c")])
        feed.readCurrent(limit: 10)
        XCTAssertEqual(ids(feed.merged()), ["c"])
    }

    // MARK: Scan order

    // Groups while the inbox's tabs are still there; then each community's
    // folder, back through the inbox and the Communities tab in between,
    // since a channel list links to neither; and the inbox last.
    func testScanReadsEveryCommunityFolderAndEndsOnTheInbox() {
        page.lists["all"] = inbox([chat("a")])
        page.lists["groups"] = ConversationSnapshot(items: [chat("g")], activeTab: "groups",
                                                    availableTabs: inboxTabs)
        page.lists["communities"] = ConversationSnapshot(items: [], activeTab: "communities",
                                                         availableTabs: inboxTabs,
                                                         communityFolders: ["1", "2"])
        page.lists["community:1"] = ConversationSnapshot(items: [channel("x", folder: "1")],
                                                         inCommunityFolder: true)
        page.lists["community:2"] = ConversationSnapshot(items: [channel("y", folder: "2")],
                                                         inCommunityFolder: true)
        let done = expectation(description: "scan")
        feed.scan(limit: 10, includeGroups: true) { done.fulfill() }
        wait(for: [done], timeout: 5)

        XCTAssertEqual(page.switches, ["groups", "communities", "community:1",
                                       "all", "communities", "community:2", "all"])
        XCTAssertEqual(page.location, "all")
        XCTAssertEqual(Set(ids(feed.merged())), ["a", "g", "x", "y"])
        XCTAssertEqual(ids(feed.store.conversations(in: .communityFolder("2"))), ["y"])
        XCTAssertEqual(feed.preferredSource(forID: "y"), "community:2")
    }

    // A folder that cannot be opened is passed over; the way back is walked
    // once per folder, and the Communities tab adds its folders only once.
    func testScanPassesOverAFolderItCannotOpen() {
        page.lists["all"] = inbox([chat("a")])
        page.lists["communities"] = ConversationSnapshot(items: [], activeTab: "communities",
                                                         availableTabs: inboxTabs,
                                                         communityFolders: ["1", "2"])
        page.lists["community:2"] = ConversationSnapshot(items: [channel("y", folder: "2")],
                                                         inCommunityFolder: true)
        page.canSwitch = { target, from in
            if target == "community:1" { return false }
            if target.hasPrefix("community:") { return from == "communities" }
            return target == "all" || !from.hasPrefix("community:")
        }
        let done = expectation(description: "scan")
        feed.scan(limit: 10, includeGroups: false) { done.fulfill() }
        wait(for: [done], timeout: 5)

        XCTAssertEqual(page.switches, ["communities", "community:1",
                                       "all", "communities", "community:2", "all"])
        XCTAssertEqual(Set(ids(feed.merged())), ["a", "y"])
    }

    // MARK: A list left scrolled down

    // The rows mounted in a scrolled list are older ones: they join the end
    // instead of leading the chats already known.
    func testScrolledReadDoesNotLead() {
        feed.seed([chat("a", "1 phút"), chat("b", "5 phút")], activeTab: "all", pageURL: nil)
        page.lists["all"] = inbox([chat("c", "vừa xong"), chat("d", "2 ngày")], scrolledDown: true)
        feed.readCurrent(limit: 10)
        XCTAssertEqual(ids(feed.store.conversations(in: .inbox)), ["a", "b", "c", "d"])

        page.lists["all"] = inbox([chat("d", "vừa xong"), chat("a", "2 phút")])
        feed.readCurrent(limit: 10)
        XCTAssertEqual(ids(feed.store.conversations(in: .inbox)), ["d", "a", "b", "c"])
    }
}

/// The picker and the card share that one sidebar too: what the card starts
/// (an open, a scan, a "load more" read) must not outlive the showing that
/// asked for it. No window is shown: the card is never ordered in here.
final class BubblePickerRaceTests: XCTestCase {

    private var page: FakePage!
    private var feed: BubbleConversationFeed!
    private var coordinator: BubbleCardCoordinator!
    private var removedHeads: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipIf(NSScreen.screens.isEmpty, "the card is sized from a display")
        page = FakePage()
        page.lists["all"] = ConversationSnapshot(items: [chat("a"), chat("b")], activeTab: "all",
                                                 availableTabs: ["all", "unread"])
        feed = BubbleConversationFeed(bridge: page, mountDelay: 0)
        let screens = ScreenResolver()
        coordinator = BubbleCardCoordinator(pageBridge: page, feed: feed,
                                            physics: BubbleChainPhysics(screens: screens),
                                            screens: screens)
        removedHeads = []
        coordinator.onRemoveConversationHead = { [weak self] id in self?.removedHeads.append(id) }
    }

    override func tearDown() {
        coordinator?.dismiss()
        coordinator = nil
        super.tearDown()
    }

    private var list: ConversationListView? {
        coordinator.card.contentView?.subviews.compactMap { $0 as? ConversationListView }.first
    }

    private func pause(_ seconds: TimeInterval) {
        let waited = expectation(description: "pause")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { waited.fulfill() }
        wait(for: [waited], timeout: seconds + 5)
    }

    func testShowingThePickerCancelsAnOpenStillSearching() {
        coordinator.open(nil, toggle: false)
        XCTAssertTrue(coordinator.showingPicker)
        XCTAssertNotNil(list)
        XCTAssertEqual(page.cancelledOpens, 1)
        XCTAssertEqual(page.snapshotFetches, 1)     // its scan of the lists
    }

    // "Load more" reads the list a beat after scrolling it. The picker was
    // put away and shown again within that beat: the read belongs to the
    // old showing and must not cut into the new one's paging and scan.
    func testLoadMoreReadDoesNotOutliveItsShowing() {
        coordinator.open(nil, toggle: false)
        list?.onLoadMore?()
        XCTAssertEqual(page.expands, 1)

        coordinator.collapse()
        page.holdSnapshots = true                   // the new showing's scan stays in flight
        coordinator.open(nil, toggle: false)
        let fetches = page.snapshotFetches
        XCTAssertTrue(feed.isScanning)

        pause(BubbleCardCoordinator.pickerMountDelay + 0.15)
        XCTAssertEqual(page.snapshotFetches, fetches)
        XCTAssertTrue(feed.isScanning)
    }

    // In the same showing the read does follow.
    func testLoadMoreReadsAfterTheScroll() {
        coordinator.open(nil, toggle: false)
        let fetches = page.snapshotFetches
        list?.onLoadMore?()
        pause(BubbleCardCoordinator.pickerMountDelay + 0.15)
        XCTAssertEqual(page.snapshotFetches, fetches + 1)
    }

    // Deleting from the picker: the scan it started is stopped before the
    // confirmation is even up, and what that scan had asked the page cannot
    // bring the chat back.
    func testDeleteFromThePickerLocksTheFeed() throws {
        page.lists["all"] = ConversationSnapshot(items: [chat("a"), chat("b")], activeTab: "all",
                                                 availableTabs: inboxTabs)
        feed.seed([chat("a"), chat("b")], activeTab: "all", pageURL: nil)
        page.holdSnapshots = true
        coordinator.open(nil, toggle: false)
        XCTAssertTrue(feed.isScanning)
        let opensCancelled = page.cancelledOpens

        list?.onDelete?(chat("a"))
        XCTAssertEqual(page.cancelledOpens, opensCancelled + 1)
        XCTAssertTrue(feed.isDeleting)
        XCTAssertFalse(feed.isScanning)
        XCTAssertEqual(page.deletes.count, 1)
        page.releaseSnapshots()
        XCTAssertEqual(page.switches, [])
        list?.onLoadMore?()                         // would scroll the row away
        XCTAssertEqual(page.expands, 0)

        try XCTUnwrap(page.deletes.first).finish(true)
        XCTAssertFalse(feed.isDeleting)
        XCTAssertEqual(removedHeads, ["a"])
        XCTAssertEqual(feed.merged().map(\.id), ["b"])
        XCTAssertEqual(page.switches, [])           // no re-read right after a delete
    }

    // The user backed out of the confirmation: the scan the delete stopped
    // starts over, so the picker is not left half read.
    func testCancelledDeleteScansAgain() throws {
        page.lists["all"] = ConversationSnapshot(items: [chat("a"), chat("b")], activeTab: "all",
                                                 availableTabs: inboxTabs)
        page.holdSnapshots = true
        coordinator.open(nil, toggle: false)
        list?.onDelete?(chat("a"))
        page.releaseSnapshots()
        let fetches = page.snapshotFetches

        try XCTUnwrap(page.deletes.first).finish(false)
        XCTAssertFalse(feed.isDeleting)
        XCTAssertEqual(removedHeads, [])
        XCTAssertTrue(feed.isScanning)
        XCTAssertEqual(page.snapshotFetches, fetches + 1)
    }
}
