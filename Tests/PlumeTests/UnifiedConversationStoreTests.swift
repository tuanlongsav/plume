import XCTest
@testable import PlumeCore

/// Bubble mode lists personal chats, group chats and community channels as
/// one: the store keeps every list it has read, so opening a community
/// channel (which turns Messenger's sidebar into that community's channel
/// list) never takes the personal chats' bubbles away, and back.
final class UnifiedConversationStoreTests: XCTestCase {

    private let fb = "https://www.facebook.com/messages/"

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    /// 1970-01-01 15:00 UTC.
    private let t0 = Date(timeIntervalSince1970: 15 * 3600)

    private func chat(_ id: String, _ time: String = "", unread: Bool = false,
                      name: String? = nil, preview: String = "hi") -> BubbleConversation {
        BubbleConversation(url: URL(string: "\(fb)t/\(id)/")!, name: name ?? "P\(id)",
                           unread: unread, preview: preview, time: time)
    }

    private func channel(_ id: String, _ time: String = "", folder: String = "555",
                         unread: Bool = false) -> BubbleConversation {
        BubbleConversation(url: URL(string: "\(fb)c/\(folder)/t/\(id)/")!, name: "C\(id)",
                           unread: unread, preview: "yo", time: time)
    }

    private func ids(_ convos: [BubbleConversation]) -> [String] { convos.map(\.id) }

    // MARK: Recency

    func testRecencyReadsVietnameseAndEnglish() {
        func age(_ s: String) -> Int? { ConversationRecency.ageMinutes(from: s, now: t0, calendar: utc) }
        XCTAssertEqual(age("vừa xong"), 0)
        XCTAssertEqual(age("Vừa xong"), 0)
        XCTAssertEqual(age("now"), 0)
        XCTAssertEqual(age("Just now"), 0)
        XCTAssertEqual(age("30 giây"), 0)
        XCTAssertEqual(age("45s"), 0)
        XCTAssertEqual(age("5 phút"), 5)
        XCTAssertEqual(age("5m"), 5)
        XCTAssertEqual(age("12 min"), 12)
        XCTAssertEqual(age("2 giờ"), 120)
        XCTAssertEqual(age("3h"), 180)
        XCTAssertEqual(age("1 ngày"), 1_440)
        XCTAssertEqual(age("2d"), 2_880)
        XCTAssertEqual(age("1 tuần"), 10_080)
        XCTAssertEqual(age("3w"), 30_240)
        XCTAssertEqual(age("2 thg"), 86_400)
        XCTAssertEqual(age("1 tháng"), 43_200)
        XCTAssertEqual(age("4mo"), 172_800)
        XCTAssertEqual(age("1 năm"), 525_600)
        XCTAssertEqual(age("2y"), 1_051_200)
        XCTAssertEqual(age("5 phút trước"), 5)
        XCTAssertEqual(age("  7   PHÚT "), 7)
    }

    func testRecencyReadsClockTimes() {
        func age(_ s: String) -> Int? { ConversationRecency.ageMinutes(from: s, now: t0, calendar: utc) }
        XCTAssertEqual(age("14:05"), 55)
        XCTAssertEqual(age("15:00"), 0)
        XCTAssertEqual(age("9:30"), 330)
        // Still ahead of now: yesterday's.
        XCTAssertEqual(age("16:00"), 1_380)
        XCTAssertNil(age("25:00"))
        XCTAssertNil(age("14:5"))
    }

    func testRecencyRejectsWhatIsNotATimestamp() {
        for s in ["", "Trả lời?", "abc", "5 xyz", "Bạn: 5 phút", "m5", "5 phút nữa"] {
            XCTAssertNil(ConversationRecency.ageMinutes(from: s, now: t0, calendar: utc), s)
        }
    }

    // MARK: Classify

    func testClassify() {
        let personal = [chat("1"), channel("2")]
        let channels = [channel("2"), channel("3")]
        typealias S = UnifiedConversationStore
        XCTAssertEqual(S.classify(conversations: personal, activeTab: "communities", pageURL: nil), .communitiesTab)
        XCTAssertEqual(S.classify(conversations: personal, activeTab: "groups", pageURL: nil), .groupsTab)
        XCTAssertNil(S.classify(conversations: personal, activeTab: "unread", pageURL: nil))
        XCTAssertEqual(S.classify(conversations: personal, activeTab: "all", pageURL: nil), .inbox)
        XCTAssertEqual(S.classify(conversations: personal, activeTab: "", pageURL: nil), .inbox)
        XCTAssertEqual(S.classify(conversations: [], activeTab: "", pageURL: nil), .inbox)
        // Only channels: the sidebar is a community's folder.
        XCTAssertEqual(S.classify(conversations: channels, activeTab: "",
                                  pageURL: URL(string: "\(fb)c/999/t/1/")),
                       .communityFolder("999"))
        XCTAssertEqual(S.classify(conversations: channels, activeTab: "", pageURL: URL(string: "\(fb)t/1/")),
                       .communityFolder("555"))
        XCTAssertEqual(S.classify(conversations: [channel("2"), channel("3", folder: "777")], activeTab: "",
                                  pageURL: nil),
                       .communitiesTab)
    }

    func testPartitionSources() {
        XCTAssertEqual(ConversationPartition.inbox.source, "all")
        XCTAssertEqual(ConversationPartition.groupsTab.source, "groups")
        XCTAssertEqual(ConversationPartition.communitiesTab.source, "communities")
        XCTAssertEqual(ConversationPartition.communityFolder("555").source, "community:555")
    }

    // MARK: Merge

    func testMergeInterleavesByRecency() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox, conversations: [chat("a", "1 phút"), chat("b", "1 giờ")], now: t0)
        store.update(partition: .communityFolder("555"),
                     conversations: [channel("x", "5 phút"), channel("y", "2 ngày")], now: t0)
        XCTAssertEqual(ids(store.merged(now: t0, calendar: utc)), ["a", "x", "b", "y"])
        XCTAssertEqual(ids(store.merged(limit: 2, now: t0, calendar: utc)), ["a", "x"])
        XCTAssertEqual(store.merged(limit: 0, now: t0, calendar: utc), [])
    }

    // Equally recent: the inbox's row comes first.
    func testInboxWinsTies() {
        var store = UnifiedConversationStore()
        store.update(partition: .communitiesTab, conversations: [channel("x", "5m")], now: t0)
        store.update(partition: .inbox, conversations: [chat("a", "5 phút")], now: t0)
        XCTAssertEqual(ids(store.merged(now: t0, calendar: utc)), ["a", "x"])
    }

    // A timestamp keeps ageing after it was read.
    func testAgesCountFromWhenTheyWereRead() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox, conversations: [chat("a", "5 phút")], now: t0)
        let later = t0.addingTimeInterval(10 * 60)
        store.update(partition: .communityFolder("555"), conversations: [channel("x", "10 phút")], now: later)
        // a is 15 minutes old by now, x only 10.
        XCTAssertEqual(ids(store.merged(now: later, calendar: utc)), ["x", "a"])
    }

    // Rows without a readable timestamp keep Messenger's order in their list.
    func testMissingTimestampsKeepListOrder() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox,
                     conversations: [chat("a", "2 giờ"), chat("b"), chat("c", "5 phút"), chat("d")], now: t0)
        store.update(partition: .communityFolder("555"), conversations: [channel("x", "1 giờ")], now: t0)
        XCTAssertEqual(ids(store.merged(now: t0, calendar: utc)), ["x", "a", "b", "c", "d"])

        // A list with no clock at all stays in order near the top.
        var bare = UnifiedConversationStore()
        bare.update(partition: .inbox, conversations: [chat("a"), chat("b"), chat("c")], now: t0)
        bare.update(partition: .communityFolder("555"), conversations: [channel("x", "1 phút")], now: t0)
        XCTAssertEqual(ids(bare.merged(now: t0, calendar: utc)), ["a", "b", "x", "c"])
    }

    // MARK: Dedupe

    func testNewerReadWinsAcrossReads() {
        var store = UnifiedConversationStore()
        let id = "9001"
        store.update(partition: .communitiesTab,
                     conversations: [BubbleConversation(url: URL(string: "\(fb)c/555/t/\(id)/")!, name: "Kênh",
                                                        avatar: URL(string: "https://x/a.jpg"),
                                                        unread: true, preview: "cũ", time: "3 giờ")],
                     now: t0)
        store.update(partition: .inbox,
                     conversations: [BubbleConversation(url: URL(string: "\(fb)c/555/t/\(id)/")!, name: "Kênh",
                                                        unread: false, preview: "", time: "1 phút")],
                     now: t0)
        let merged = store.merged(now: t0, calendar: utc)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].unread, false)
        XCTAssertEqual(merged[0].time, "1 phút")
        XCTAssertEqual(merged[0].preview, "cũ")                    // blank filled from the older read
        XCTAssertEqual(merged[0].avatar, URL(string: "https://x/a.jpg"))
    }

    // One scan is one moment: the inbox's row leads, and either list saying
    // unread counts.
    func testSameBatchPrefersInboxAndKeepsUnread() {
        var store = UnifiedConversationStore()
        let batch = store.beginBatch()
        store.update(partition: .inbox, conversations: [chat("g", "", unread: false, name: "Nhóm A", preview: "")],
                     batchRevision: batch, now: t0)
        store.update(partition: .groupsTab, conversations: [chat("g", "2 phút", unread: true, name: "Nhóm A*")],
                     batchRevision: batch, now: t0)
        let merged = store.merged(now: t0, calendar: utc)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].name, "Nhóm A")
        XCTAssertTrue(merged[0].unread)
        XCTAssertEqual(merged[0].time, "2 phút")
        XCTAssertEqual(merged[0].preview, "hi")
    }

    // MARK: markRead / remove

    func testMarkReadClearsEveryPartition() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox, conversations: [chat("a", "1m", unread: true), chat("b", "2m", unread: true)])
        store.update(partition: .groupsTab, conversations: [chat("a", "1m", unread: true)])
        store.markRead(id: "a")
        XCTAssertFalse(store.conversations(in: .inbox)[0].unread)
        XCTAssertFalse(store.conversations(in: .groupsTab)[0].unread)
        XCTAssertTrue(store.conversations(in: .inbox)[1].unread)
        XCTAssertEqual(store.merged().filter(\.unread).map(\.id), ["b"])
    }

    func testRemoveDropsTheChatEverywhere() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox, conversations: [chat("a", "1m"), chat("b", "2m")])
        store.update(partition: .groupsTab, conversations: [chat("a", "1m")])
        store.remove(id: "a")
        XCTAssertEqual(ids(store.merged()), ["b"])
        XCTAssertNil(store.preferredSource(forID: "a"))
    }

    func testEmptyReadIsIgnored() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox, conversations: [chat("a", "1m")])
        store.update(partition: .inbox, conversations: [])
        XCTAssertEqual(ids(store.merged()), ["a"])
        XCTAssertFalse(store.isEmpty)
        XCTAssertTrue(UnifiedConversationStore().isEmpty)
    }

    // MARK: preferredSource

    func testPreferredSource() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox, conversations: [chat("a"), channel("shared")])
        store.update(partition: .communityFolder("555"), conversations: [channel("x"), channel("shared")])
        store.update(partition: .groupsTab, conversations: [chat("g")])
        XCTAssertEqual(store.preferredSource(forID: "a"), "all")
        XCTAssertEqual(store.preferredSource(forID: "shared"), "all")
        XCTAssertEqual(store.preferredSource(forID: "x"), "community:555")
        XCTAssertEqual(store.preferredSource(forID: "g"), "groups")
        XCTAssertNil(store.preferredSource(forID: "nope"))
    }

    // MARK: The bug this fixes

    // Opening a community channel turns the sidebar into that community's
    // channel list. The personal chats must stay; going back to the inbox
    // must not drop the channels either.
    func testOpeningACommunityKeepsPersonalChats() {
        var store = UnifiedConversationStore()
        let inbox = ConversationSnapshot(items: [chat("1", "2 phút"), chat("2", "1 giờ")], activeTab: "all",
                                         availableTabs: ["all", "unread", "groups", "communities"],
                                         pageURL: URL(string: "\(fb)t/1/"))
        store.update(partition: inbox.partition!, conversations: inbox.items, now: t0)

        let folder = ConversationSnapshot(items: [channel("9001", "vừa xong"), channel("9002", "3 ngày")],
                                          inCommunityFolder: true,
                                          pageURL: URL(string: "\(fb)c/555/t/9001/"))
        XCTAssertEqual(folder.partition, .communityFolder("555"))
        store.update(partition: folder.partition!, conversations: folder.items, now: t0)
        XCTAssertEqual(ids(store.merged(now: t0, calendar: utc)), ["9001", "1", "2", "9002"])

        // Back on the inbox, a read taken while the card hides the list: no
        // rendered lines, the whole row's text as its name, and short.
        let hidden = BubbleConversation(url: URL(string: "\(fb)t/1/")!, name: "P1 hi 2 phút", unread: true)
        store.update(partition: .inbox, conversations: [hidden], now: t0)
        let merged = store.merged(now: t0, calendar: utc)
        XCTAssertEqual(Set(ids(merged)), ["1", "2", "9001", "9002"])
        let one = merged.first { $0.id == "1" }!
        XCTAssertEqual(one.name, "P1")
        XCTAssertEqual(one.time, "2 phút")
        XCTAssertTrue(one.unread)
    }

    // A fresh read moves a chat up its list; rows the read did not reach stay.
    func testShortReadReordersWithoutDropping() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox, conversations: [chat("a", "1m"), chat("b", "2m"), chat("c", "3m")], now: t0)
        store.update(partition: .inbox, conversations: [chat("c", "vừa xong")], now: t0)
        XCTAssertEqual(ids(store.conversations(in: .inbox)), ["c", "a", "b"])
        XCTAssertEqual(ids(store.merged(now: t0, calendar: utc)), ["c", "a", "b"])
    }

    // "Load more" scrolls Messenger's virtualised list: the read may hold only
    // older rows now. It must not push them ahead of the newest chats.
    func testLoadMoreAppendsOlderRows() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox, conversations: [chat("a", "1 phút"), chat("b", "5 phút"),
                                                        chat("c", "1 giờ")], now: t0)
        store.update(partition: .inbox,
                     conversations: [chat("c", "1 giờ", unread: true), chat("d", "1 ngày"), chat("e", "2 ngày")],
                     appendingOlder: true, now: t0, calendar: utc)
        XCTAssertEqual(ids(store.conversations(in: .inbox)), ["a", "b", "c", "d", "e"])
        XCTAssertTrue(store.conversations(in: .inbox)[2].unread)       // refreshed in place
        XCTAssertEqual(ids(store.merged(now: t0, calendar: utc)), ["a", "b", "c", "d", "e"])
    }

    // Even without the flag, a read from further down a scrolled list keeps
    // the clearly newer rows already known in front of it.
    func testScrolledReadKeepsNewerRowsInFront() {
        var store = UnifiedConversationStore()
        store.update(partition: .inbox, conversations: [chat("a", "1 phút"), chat("b", "5 phút")], now: t0)
        store.update(partition: .inbox, conversations: [chat("d", "1 ngày"), chat("e", "2 ngày")],
                     now: t0, calendar: utc)
        XCTAssertEqual(ids(store.conversations(in: .inbox)), ["a", "b", "d", "e"])
        // A genuinely newer read still leads.
        store.update(partition: .inbox, conversations: [chat("e", "vừa xong")], now: t0, calendar: utc)
        XCTAssertEqual(ids(store.conversations(in: .inbox)), ["e", "a", "b", "d"])
    }

    // MARK: Scan plan

    func testScanPlan() {
        typealias S = UnifiedConversationStore
        let tabs = ["all", "unread", "groups", "communities"]
        // On the inbox with nothing more to read.
        XCTAssertEqual(S.scanPlan(activeTab: "all", availableTabs: ["all", "unread"],
                                  inCommunityFolder: false, includeGroups: true), [])
        // Communities always; Groups only when asked for, and then first:
        // reading Communities can end in a channel list, which has no tabs.
        XCTAssertEqual(S.scanPlan(activeTab: "all", availableTabs: tabs,
                                  inCommunityFolder: false, includeGroups: false), ["communities", "all"])
        XCTAssertEqual(S.scanPlan(activeTab: "all", availableTabs: tabs,
                                  inCommunityFolder: false, includeGroups: true),
                       ["groups", "communities", "all"])
        // No Communities tab: Groups stands in for it.
        XCTAssertEqual(S.scanPlan(activeTab: "all", availableTabs: ["all", "groups"],
                                  inCommunityFolder: false, includeGroups: false), ["groups", "all"])
        // Left on another tab: always back to the inbox.
        XCTAssertEqual(S.scanPlan(activeTab: "groups", availableTabs: tabs,
                                  inCommunityFolder: false, includeGroups: true), ["communities", "all"])
        XCTAssertEqual(S.scanPlan(activeTab: "unread", availableTabs: ["all", "unread"],
                                  inCommunityFolder: false, includeGroups: true), ["all"])
        // A community's channel list shows no tabs at all.
        XCTAssertEqual(S.scanPlan(activeTab: "", availableTabs: [],
                                  inCommunityFolder: true, includeGroups: true), ["all"])
        // Bounded (Communities is the one kept), and nothing read twice.
        XCTAssertEqual(S.scanPlan(activeTab: "all", availableTabs: tabs, inCommunityFolder: false,
                                  includeGroups: true, maxSideTabs: 1), ["communities", "all"])
        XCTAssertEqual(S.scanPlan(activeTab: "all", availableTabs: tabs, inCommunityFolder: false,
                                  includeGroups: true, alreadyRead: ["communities"]), ["groups", "all"])
    }

    // The Communities tab may list communities, not their channels: open a
    // few of their folders, back through the inbox and the tab in between
    // (a channel list links to neither the tab nor the next community). Not
    // when it already listed channels.
    func testCommunityFolderSteps() {
        typealias S = UnifiedConversationStore
        let folders = ConversationSnapshot(items: [], activeTab: "communities",
                                           communityFolders: ["1", "2", "2", "3", "4"])
        XCTAssertEqual(S.communityFolderSteps(after: folders),
                       ["community:1", "all", "communities", "community:2",
                        "all", "communities", "community:3"])
        XCTAssertEqual(S.communityFolderSteps(after: folders, maxFolders: 0), [])
        XCTAssertEqual(S.communityFolderSteps(after: folders, alreadyRead: ["community:1"], maxFolders: 1),
                       ["community:2"])
        let channels = ConversationSnapshot(items: [channel("9")], activeTab: "communities",
                                            communityFolders: ["1"])
        XCTAssertEqual(S.communityFolderSteps(after: channels), [])
        XCTAssertEqual(S.communityFolderSteps(after: ConversationSnapshot(items: [])), [])
    }

    // MARK: Snapshot decoding

    func testSnapshotDecodingIsLenient() throws {
        let json = """
        {"items":[{"href":"https://www.facebook.com/messages/c/555/t/9001/","name":"Kênh","time":"5m"},
                  {"name":"no href"},
                  {"href":"https://www.facebook.com/someone"}],
         "activeTab":"","inCommunityFolder":true,"communityFolders":["555",""],
         "url":"https://www.facebook.com/messages/c/555/t/9001/"}
        """
        let raw = try JSONDecoder().decode(ConversationSnapshot.Raw.self, from: Data(json.utf8))
        let snap = ConversationSnapshot(raw: raw)
        XCTAssertEqual(ids(snap.items), ["9001"])
        XCTAssertEqual(snap.availableTabs, [])
        XCTAssertTrue(snap.inCommunityFolder)
        XCTAssertEqual(snap.communityFolders, ["555"])
        XCTAssertEqual(snap.partition, .communityFolder("555"))
        // A page script older than `scrolledDown` does not send it.
        XCTAssertFalse(snap.scrolledDown)
        let scrolled = try JSONDecoder().decode(
            ConversationSnapshot.Raw.self, from: Data(#"{"items":[],"scrolledDown":true}"#.utf8))
        XCTAssertTrue(ConversationSnapshot(raw: scrolled).scrolledDown)
    }
}
