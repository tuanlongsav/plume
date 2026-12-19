import Foundation

/// One conversation the bubbles can represent. Built from an on-demand snapshot
/// of Messenger's list — deliberately no message text, only what a bubble needs.
public struct BubbleConversation: Equatable {
    public let url: URL
    public let name: String
    public let avatar: URL?
    public let unread: Bool
    public let preview: String
    public let time: String

    /// Compare conversations by this, not by `url`: the same thread can be
    /// listed under `/t/` and open under `/e2ee/t/`.
    public var id: String { ThreadURL.id(from: url) ?? url.absoluteString }

    /// Shown until (or instead of) the avatar image loads.
    public var initials: String {
        let parts = name.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first.map(String.init) }
        return letters.isEmpty ? "?" : letters.joined().uppercased()
    }

    /// Hand-written, because Swift's synthesised `Decodable` ignores stored
    /// property defaults: a single absent key threw, `fetchConversations`
    /// swallowed the error and returned nothing, and the whole bubble feature
    /// went quiet. Every field a future Messenger change might drop is optional
    /// here.
    public struct Raw: Decodable {
        public let href: String
        public let name: String
        public let avatar: String
        public let unread: Bool
        public let preview: String
        public let time: String

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            href = try c.decode(String.self, forKey: .href)
            name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
            avatar = (try? c.decodeIfPresent(String.self, forKey: .avatar)) ?? ""
            unread = (try? c.decodeIfPresent(Bool.self, forKey: .unread)) ?? false
            preview = (try? c.decodeIfPresent(String.self, forKey: .preview)) ?? ""
            time = (try? c.decodeIfPresent(String.self, forKey: .time)) ?? ""
        }

        enum CodingKeys: String, CodingKey {
            case href, name, avatar, unread, preview, time
        }
    }

    public init(url: URL, name: String, avatar: URL? = nil,
                unread: Bool = false, preview: String = "", time: String = "") {
        self.url = url
        self.name = name
        self.avatar = avatar
        self.unread = unread
        self.preview = preview
        self.time = time
    }

    /// A thread the chain has no head for — enough to put it in the card.
    public init(thread: URL) {
        url = thread
        name = "Messenger"
        avatar = nil
        unread = false
        preview = ""
        time = ""
    }

    /// The same conversation with its unread flag changed.
    public func withUnread(_ unread: Bool) -> BubbleConversation {
        BubbleConversation(url: url, name: name, avatar: avatar, unread: unread,
                           preview: preview, time: time)
    }

    /// The same conversation with blanks (avatar, preview, timestamp, a
    /// placeholder name) taken from another read of it.
    public func filled(from other: BubbleConversation) -> BubbleConversation {
        BubbleConversation(url: url,
                           name: name == "Messenger" && other.name != "Messenger" ? other.name : name,
                           avatar: avatar ?? other.avatar,
                           unread: unread,
                           preview: preview.isEmpty ? other.preview : preview,
                           time: time.isEmpty ? other.time : time)
    }

    public init?(raw: Raw) {
        guard let thread = ThreadURL.canonical(from: URL(string: raw.href)) else { return nil }
        url = thread
        name = raw.name.isEmpty ? "Messenger" : raw.name
        avatar = raw.avatar.isEmpty ? nil : URL(string: raw.avatar)
        unread = raw.unread
        preview = raw.preview
        time = raw.time
    }
}

/// One on-demand read of Messenger's chat list together with where the list
/// was: which tab above it was selected, which tabs it offered, and whether
/// it was a community's channel list rather than the inbox. Taken in a
/// single page call so the rows and their context cannot drift apart.
public struct ConversationSnapshot: Equatable {
    public let items: [BubbleConversation]
    /// `all`, `unread`, `groups`, `communities`, or empty when none was seen.
    public let activeTab: String
    public let availableTabs: [String]
    public let inCommunityFolder: Bool
    /// Communities the sidebar lists by folder (`c/<folder>/`), at most a few.
    public let communityFolders: [String]
    /// The list was scrolled away from its newest rows: the read starts
    /// further down, and its first row is not the newest chat.
    public let scrolledDown: Bool
    public let pageURL: URL?

    public init(items: [BubbleConversation], activeTab: String = "",
                availableTabs: [String] = [], inCommunityFolder: Bool = false,
                communityFolders: [String] = [], scrolledDown: Bool = false,
                pageURL: URL? = nil) {
        self.items = items
        self.activeTab = activeTab
        self.availableTabs = availableTabs
        self.inCommunityFolder = inCommunityFolder
        self.communityFolders = communityFolders
        self.scrolledDown = scrolledDown
        self.pageURL = pageURL
    }

    /// Lenient like `BubbleConversation.Raw`: one malformed row, or a key a
    /// future page script drops, must not empty the whole snapshot.
    public struct Raw: Decodable {
        public let items: [BubbleConversation.Raw]
        public let activeTab: String
        public let availableTabs: [String]
        public let inCommunityFolder: Bool
        public let communityFolders: [String]
        public let scrolledDown: Bool
        public let url: String

        private struct Lossy: Decodable {
            let raw: BubbleConversation.Raw?
            init(from decoder: Decoder) throws { raw = try? BubbleConversation.Raw(from: decoder) }
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            items = ((try? c.decodeIfPresent([Lossy].self, forKey: .items)) ?? []).compactMap(\.raw)
            activeTab = (try? c.decodeIfPresent(String.self, forKey: .activeTab)) ?? ""
            availableTabs = (try? c.decodeIfPresent([String].self, forKey: .availableTabs)) ?? []
            inCommunityFolder = (try? c.decodeIfPresent(Bool.self, forKey: .inCommunityFolder)) ?? false
            communityFolders = (try? c.decodeIfPresent([String].self, forKey: .communityFolders)) ?? []
            scrolledDown = (try? c.decodeIfPresent(Bool.self, forKey: .scrolledDown)) ?? false
            url = (try? c.decodeIfPresent(String.self, forKey: .url)) ?? ""
        }

        enum CodingKeys: String, CodingKey {
            case items, activeTab, availableTabs, inCommunityFolder, communityFolders, scrolledDown, url
        }
    }

    public init(raw: Raw) {
        self.init(items: raw.items.compactMap(BubbleConversation.init(raw:)),
                  activeTab: raw.activeTab,
                  availableTabs: raw.availableTabs,
                  inCommunityFolder: raw.inCommunityFolder,
                  communityFolders: raw.communityFolders.filter { !$0.isEmpty },
                  scrolledDown: raw.scrolledDown,
                  pageURL: URL(string: raw.url))
    }

    /// Where these rows belong in `UnifiedConversationStore`; nil when they
    /// belong nowhere (the Unread tab).
    public var partition: ConversationPartition? {
        UnifiedConversationStore.classify(conversations: items, activeTab: activeTab, pageURL: pageURL)
    }
}
