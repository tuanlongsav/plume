import Foundation

/// Which of Messenger's chat lists a snapshot was read from.
///
/// The page shows one list at a time: the inbox, a tab above it (Groups,
/// Communities), or — after a community channel is opened — that community's
/// own channel list. Bubble mode used to treat whatever list was showing as
/// "the conversations", so opening a channel swapped every personal chat out
/// of the chain. Each list is now filed under its own partition and the
/// bubbles show all of them merged.
public enum ConversationPartition: Hashable {
    case inbox
    case communitiesTab
    case groupsTab
    case communityFolder(String)

    /// Tie-break when two rows are equally recent: the inbox first.
    public var priority: Int {
        switch self {
        case .inbox: return 0
        case .groupsTab: return 1
        case .communitiesTab: return 2
        case .communityFolder: return 3
        }
    }

    /// The `__plumeSwitchSidebar` target that shows this list again.
    public var source: String {
        switch self {
        case .inbox: return "all"
        case .groupsTab: return "groups"
        case .communitiesTab: return "communities"
        case .communityFolder(let folder): return "community:" + folder
        }
    }

    fileprivate var sortName: String {
        if case .communityFolder(let folder) = self { return folder }
        return ""
    }
}

/// Reading Messenger's relative timestamps ("5 phút", "2h", "14:05", "3 thg")
/// as an age in minutes, so rows from different lists can be interleaved.
/// Coarse on purpose: the page itself only says "3 weeks".
public enum ConversationRecency {
    private static let unitMinutes: [String: Int] = [
        "s": 0, "sec": 0, "secs": 0, "giay": 0,
        "m": 1, "min": 1, "mins": 1, "phut": 1,
        "h": 60, "hr": 60, "hrs": 60, "gio": 60,
        "d": 1_440, "ngay": 1_440,
        "w": 10_080, "wk": 10_080, "wks": 10_080, "tuan": 10_080,
        "mo": 43_200, "thg": 43_200, "thang": 43_200,
        "y": 525_600, "yr": 525_600, "yrs": 525_600, "nam": 525_600,
    ]
    private static let justNow: Set<String> = ["vua xong", "now", "just now", "bay gio"]

    /// nil when `text` is not a timestamp this understands.
    public static func ageMinutes(from text: String, now: Date = Date(),
                                  calendar: Calendar = .current) -> Int? {
        let folded = text
            .folding(options: [.diacriticInsensitive, .caseInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        var s = folded
        for suffix in [" truoc", " ago"] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count))
        }
        guard !s.isEmpty else { return nil }
        if justNow.contains(s) { return 0 }

        // A clock time is today's, or yesterday's when it is still ahead of now.
        let clock = s.split(separator: ":", omittingEmptySubsequences: false)
        if clock.count == 2, clock[0].count <= 2, clock[1].count == 2,
           let h = Int(clock[0]), let m = Int(clock[1]), (0..<24).contains(h), (0..<60).contains(m) {
            let parts = calendar.dateComponents([.hour, .minute], from: now)
            let nowMinutes = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            let diff = nowMinutes - (h * 60 + m)
            return diff >= 0 ? diff : diff + 1_440
        }

        let digits = s.prefix(while: \.isNumber)
        guard !digits.isEmpty, let n = Int(digits) else { return nil }
        let unit = s.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
        guard let per = unitMinutes[unit] else { return nil }
        if per == 0 { return n / 60 }
        let (age, overflow) = n.multipliedReportingOverflow(by: per)
        return overflow ? Int.max / 2 : age
    }
}

/// Every chat list bubble mode has read, kept per partition and merged into
/// one newest-first list for the chain and the picker.
///
/// A partition only ever gains rows or has them reordered by a newer read;
/// rows leave it through `remove(id:)` (a deleted chat). A short read — the
/// card hides the list while it shows a thread, and Messenger's list is
/// virtualised — therefore never drops a conversation.
public struct UnifiedConversationStore {
    struct Item {
        var convo: BubbleConversation
        /// When the row's relative timestamp was read; its age keeps growing.
        var capturedAt: Date
        var revision: UInt64
        var batch: UInt64?
    }

    /// More than the picker ever asks for (`pickerMax`).
    public static let partitionCap = 240

    private var partitions: [ConversationPartition: [Item]] = [:]
    private var revision: UInt64 = 0
    private var batchCounter: UInt64 = 0

    public init() {}

    public var isEmpty: Bool { partitions.values.allSatisfy(\.isEmpty) }

    /// Partitions read so far, inbox first.
    public var partitionKeys: [ConversationPartition] { orderedKeys }

    public func conversations(in partition: ConversationPartition) -> [BubbleConversation] {
        (partitions[partition] ?? []).map(\.convo)
    }

    /// A token for one unified scan; reads filed under the same batch are
    /// one moment's view of the page and merge differently (see `merged`).
    public mutating func beginBatch() -> UInt64 {
        batchCounter &+= 1
        return batchCounter
    }

    /// Which partition a snapshot belongs to. nil for the Unread tab: its rows
    /// are a subset of the inbox, and filing them as the inbox would bury the
    /// read chats under them.
    public static func classify(conversations: [BubbleConversation], activeTab: String,
                                pageURL: URL?) -> ConversationPartition? {
        switch activeTab {
        case "communities": return .communitiesTab
        case "groups": return .groupsTab
        case "unread": return nil
        default: break
        }
        // Only a community's channels in the list: the sidebar is that
        // community's folder, not the inbox.
        if !conversations.isEmpty, conversations.allSatisfy({ ThreadURL.isCommunity($0.url) }) {
            if let folder = ThreadURL.communityFolder(from: pageURL) { return .communityFolder(folder) }
            let folders = Set(conversations.compactMap { ThreadURL.communityFolder(from: $0.url) })
            if folders.count == 1, let folder = folders.first { return .communityFolder(folder) }
            return .communitiesTab
        }
        return .inbox
    }

    /// The lists a unified scan reads after the one on screen, in order. The
    /// side tabs come first and the inbox ("all") last, so the scan always
    /// leaves the sidebar where the main window expects it. Communities is
    /// read whenever the page has it; Groups when asked for (opening the
    /// picker, entering bubble mode) or when there is no Communities tab, at
    /// most `maxSideTabs` of them. Groups goes first: reading Communities
    /// can end inside a community's channel list, which shows no tabs.
    /// Empty when the screen already showed the inbox and nothing else needs
    /// reading.
    public static func scanPlan(activeTab: String, availableTabs: [String],
                                inCommunityFolder: Bool, includeGroups: Bool,
                                alreadyRead: Set<String> = [], maxSideTabs: Int = 2) -> [String] {
        var side: [String] = []
        let hasCommunities = availableTabs.contains("communities")
        if hasCommunities, activeTab != "communities", !alreadyRead.contains("communities") {
            side.append("communities")
        }
        if availableTabs.contains("groups"), activeTab != "groups", !alreadyRead.contains("groups"),
           includeGroups || !hasCommunities {
            side.append("groups")
        }
        side = Array(side.prefix(max(0, maxSideTabs)))
        if side == ["communities", "groups"] { side = ["groups", "communities"] }
        let offInbox = inCommunityFolder || (!activeTab.isEmpty && activeTab != "all")
        guard !side.isEmpty || offInbox else { return [] }
        return side + ["all"]
    }

    /// After the Communities tab was read: the community folders to open, one
    /// by one, when the tab listed communities rather than their channels.
    /// None when it already showed channels (`/t/` rows were read). A
    /// community's channel list has no link to the next community, so between
    /// two folders the steps go back through the inbox to the Communities tab.
    public static func communityFolderSteps(after snapshot: ConversationSnapshot,
                                            alreadyRead: Set<String> = [],
                                            maxFolders: Int = 3) -> [String] {
        guard snapshot.items.isEmpty else { return [] }
        var out: [String] = []
        for folder in snapshot.communityFolders where !folder.isEmpty {
            let step = "community:" + folder
            if !alreadyRead.contains(step), !out.contains(step) { out.append(step) }
        }
        return Array(out.prefix(max(0, maxFolders))
            .map { [$0] }.joined(separator: ["all", "communities"]))
    }

    /// File a read of one list. Rows come in Messenger's order (newest
    /// first); rows the read did not reach stay behind them. An empty read
    /// says nothing about the list and is ignored.
    ///
    /// `appendingOlder`: the read follows a "load more" scroll, so Messenger's
    /// virtualised list may hold only older rows now. The known order stays,
    /// known rows are refreshed in place and only newly revealed rows are
    /// added, at the end. Otherwise the read leads — but a row already known
    /// to be clearly newer than the read's first row (the read came from
    /// further down a scrolled list) still stays in front of it.
    public mutating func update(partition: ConversationPartition,
                                conversations: [BubbleConversation],
                                batchRevision: UInt64? = nil,
                                appendingOlder: Bool = false,
                                now: Date = Date(),
                                calendar: Calendar = .current) {
        guard !conversations.isEmpty else { return }
        revision &+= 1
        let old = partitions[partition] ?? []
        var cached: [String: Item] = [:]
        for item in old where cached[item.convo.id] == nil { cached[item.convo.id] = item }

        var seen = Set<String>()
        var fresh: [Item] = []
        for convo in conversations where seen.insert(convo.id).inserted {
            var item = Item(convo: convo, capturedAt: now, revision: revision, batch: batchRevision)
            if let prev = cached[convo.id] { item = Self.carryOver(item, from: prev) }
            fresh.append(item)
        }

        let result: [Item]
        if appendingOlder {
            var byID: [String: Item] = [:]
            for item in fresh { byID[item.convo.id] = item }
            var placed = Set<String>()
            var kept: [Item] = []
            for item in old where placed.insert(item.convo.id).inserted {
                kept.append(byID[item.convo.id] ?? item)
            }
            result = kept + fresh.filter { !placed.contains($0.convo.id) }
        } else {
            let tail = old.filter { !seen.contains($0.convo.id) }
            if let lead = fresh.first, let leadAge = Self.age(of: lead, now: now, calendar: calendar) {
                // A minute of slack: two reads of "5 phút" a few seconds apart.
                let newer = tail.filter {
                    guard let a = Self.age(of: $0, now: now, calendar: calendar) else { return false }
                    return a + 1 < leadAge
                }
                let newerIDs = Set(newer.map(\.convo.id))
                result = newer + fresh + tail.filter { !newerIDs.contains($0.convo.id) }
            } else {
                result = fresh + tail
            }
        }
        partitions[partition] = Array(result.prefix(Self.partitionCap))
    }

    /// Minutes since a row's last message, counted to `now`; nil without a
    /// readable timestamp.
    private static func age(of item: Item, now: Date, calendar: Calendar) -> Int? {
        guard let age = ConversationRecency.ageMinutes(from: item.convo.time,
                                                       now: item.capturedAt, calendar: calendar)
        else { return nil }
        return age + max(0, Int(now.timeIntervalSince(item.capturedAt) / 60))
    }

    /// A row read while the list was hidden (the card shows a thread) has no
    /// rendered lines: no preview, no timestamp, and its whole text as its
    /// name. Its unread flag and position are still right; everything else
    /// comes from the last proper read.
    private static func carryOver(_ item: Item, from prev: Item) -> Item {
        var out = item
        let c = item.convo, p = prev.convo
        let rendered = !c.time.isEmpty || !c.preview.isEmpty
        let name = rendered || p.name == "Messenger" ? c.name : p.name
        var time = c.time
        if !rendered, !p.time.isEmpty {
            time = p.time
            out.capturedAt = prev.capturedAt
        }
        out.convo = BubbleConversation(url: c.url, name: name, avatar: c.avatar ?? p.avatar,
                                       unread: c.unread,
                                       preview: c.preview.isEmpty ? p.preview : c.preview,
                                       time: time)
        return out
    }

    /// The chat was just opened: no partition may bring its unread dot back.
    public mutating func markRead(id: String) {
        for key in Array(partitions.keys) {
            guard var items = partitions[key] else { continue }
            var changed = false
            for i in items.indices where items[i].convo.id == id && items[i].convo.unread {
                items[i].convo = items[i].convo.withUnread(false)
                changed = true
            }
            if changed { partitions[key] = items }
        }
    }

    /// The chat was deleted.
    public mutating func remove(id: String) {
        for key in Array(partitions.keys) {
            partitions[key]?.removeAll { $0.convo.id == id }
        }
    }

    /// The list to switch the page to when `id`'s row is not in the DOM.
    public func preferredSource(forID id: String) -> String? {
        for key in orderedKeys where partitions[key]?.contains(where: { $0.convo.id == id }) == true {
            return key.source
        }
        return nil
    }

    private struct Candidate {
        var convo: BubbleConversation
        var age: Int
        var priority: Int
        var index: Int
        var revision: UInt64
        var batch: UInt64?
        var sortName: String
    }

    /// Every partition interleaved newest first, each conversation once.
    public func merged(limit: Int? = nil, now: Date = Date(),
                       calendar: Calendar = .current) -> [BubbleConversation] {
        var best: [String: Candidate] = [:]
        for key in orderedKeys {
            guard let items = partitions[key], !items.isEmpty else { continue }
            let ages = Self.monotonicAges(items, now: now, calendar: calendar)
            for (i, item) in items.enumerated() {
                let cand = Candidate(convo: item.convo, age: ages[i], priority: key.priority,
                                     index: i, revision: item.revision, batch: item.batch,
                                     sortName: key.sortName)
                let id = item.convo.id
                best[id] = best[id].map { Self.resolve($0, cand) } ?? cand
            }
        }
        let sorted = best.values.sorted { a, b in
            if a.age != b.age { return a.age < b.age }
            if a.priority != b.priority { return a.priority < b.priority }
            if a.index != b.index { return a.index < b.index }
            if a.sortName != b.sortName { return a.sortName < b.sortName }
            return a.convo.id < b.convo.id
        }
        let out = sorted.map(\.convo)
        guard let limit else { return out }
        return Array(out.prefix(max(0, limit)))
    }

    /// Two reads of one conversation. Within one scan they are the same
    /// moment: the inbox's row leads, and either list saying unread counts.
    /// Across scans the newer read is the truth, with blanks filled in.
    private static func resolve(_ a: Candidate, _ b: Candidate) -> Candidate {
        if let ba = a.batch, ba == b.batch {
            var base = a.priority <= b.priority ? a : b
            let other = a.priority <= b.priority ? b : a
            base.convo = base.convo.withUnread(a.convo.unread || b.convo.unread).filled(from: other.convo)
            base.age = min(a.age, b.age)
            return base
        }
        let aWins = a.revision != b.revision ? a.revision > b.revision : a.priority <= b.priority
        var winner = aWins ? a : b
        let loser = aWins ? b : a
        winner.convo = winner.convo.filled(from: loser.convo)
        return winner
    }

    /// Ages in minutes, never decreasing down a partition: a row without a
    /// readable timestamp sits between its neighbours, and Messenger's own
    /// order within one list is never overturned.
    private static func monotonicAges(_ items: [Item], now: Date, calendar: Calendar) -> [Int] {
        let known: [Int?] = items.map { age(of: $0, now: now, calendar: calendar) }
        let anyKnown = known.contains { $0 != nil }
        var out: [Int] = []
        out.reserveCapacity(items.count)
        for i in items.indices {
            var v: Int
            if !anyKnown {
                v = i                       // no clock at all: keep them near the top, in order
            } else if let a = known[i] {
                v = a
            } else if let prev = out.last {
                v = prev
            } else if let next = known[(i + 1)...].compactMap({ $0 }).first {
                v = next
            } else {
                v = 0
            }
            if let prev = out.last { v = max(v, prev) }
            out.append(v)
        }
        return out
    }

    private var orderedKeys: [ConversationPartition] {
        partitions.keys.sorted {
            $0.priority != $1.priority ? $0.priority < $1.priority : $0.sortName < $1.sortName
        }
    }
}
