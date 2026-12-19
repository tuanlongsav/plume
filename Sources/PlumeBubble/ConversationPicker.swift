import AppKit
import PlumeCore
import PlumeUI

/// One row of the app chip's list, built to the same metrics Messenger uses in
/// its own sidebar: a 56pt avatar, a 72pt row, and the timestamp inline after
/// the preview rather than in a column of its own.
final class ConversationRow: NSView {
    let conversation: BubbleConversation
    var onPick: ((BubbleConversation) -> Void)?
    /// Right-click → "Delete Chat…". No menu at all while this is nil.
    var onDelete: ((BubbleConversation) -> Void)?
    private let avatarView = NSImageView()
    private let initialsLabel = NSTextField(labelWithString: "")
    private let dot = NSView()
    private var highlighted = false

    init(conversation: BubbleConversation) {
        self.conversation = conversation
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8

        avatarView.wantsLayer = true
        avatarView.layer?.cornerRadius = 28
        avatarView.layer?.masksToBounds = true
        avatarView.imageScaling = .scaleAxesIndependently
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(avatarView)

        initialsLabel.stringValue = conversation.initials
        initialsLabel.font = .systemFont(ofSize: 18, weight: .semibold)
        initialsLabel.alignment = .center
        initialsLabel.textColor = .secondaryLabelColor
        initialsLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(initialsLabel)

        let name = NSTextField(labelWithString: conversation.name)
        name.font = .systemFont(ofSize: 15, weight: conversation.unread ? .semibold : .regular)
        name.lineBreakMode = .byTruncatingTail
        name.translatesAutoresizingMaskIntoConstraints = false
        addSubview(name)

        // One line, the way Messenger writes it: "Bạn: Ko, up fw bản mới… · 1 giờ".
        var second = conversation.preview
        if !conversation.time.isEmpty {
            second = second.isEmpty ? conversation.time : "\(second) · \(conversation.time)"
        }
        let detail = NSTextField(labelWithString: second)
        detail.font = .systemFont(ofSize: 13, weight: conversation.unread ? .medium : .regular)
        detail.textColor = conversation.unread ? .labelColor : .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.translatesAutoresizingMaskIntoConstraints = false
        addSubview(detail)

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        dot.isHidden = !conversation.unread
        dot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dot)

        refreshColors()

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 72),
            avatarView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            avatarView.centerYAnchor.constraint(equalTo: centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 56),
            avatarView.heightAnchor.constraint(equalToConstant: 56),
            initialsLabel.centerXAnchor.constraint(equalTo: avatarView.centerXAnchor),
            initialsLabel.centerYAnchor.constraint(equalTo: avatarView.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 10),
            dot.heightAnchor.constraint(equalToConstant: 10),
            dot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 12),
            name.trailingAnchor.constraint(equalTo: dot.leadingAnchor, constant: -10),
            name.bottomAnchor.constraint(equalTo: centerYAnchor, constant: -1),
            detail.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: dot.leadingAnchor, constant: -10),
            detail.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),
        ])
        loadAvatar()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func loadAvatar() {
        guard let url = conversation.avatar else { return }
        AvatarCache.load(url) { [weak self] image in
            guard let self else { return }
            self.avatarView.image = image
            self.initialsLabel.isHidden = true
        }
    }

    override func mouseUp(with event: NSEvent) { onPick?(conversation) }

    override func rightMouseDown(with event: NSEvent) {
        guard onDelete != nil else { super.rightMouseDown(with: event); return }
        let menu = NSMenu()
        // The card floats at the overlay tier; a plain menu opens beneath it.
        menu.delegate = ChipMenuLift.shared
        menu.addItem(.deleteChat(target: self, action: #selector(deleteTapped)))
        menu.popUp(positioning: nil, at: convert(event.locationInWindow, from: nil), in: self)
    }

    @objc private func deleteTapped() { onDelete?(conversation) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    private func refreshColors() {
        withEffectiveAppearance {
            dot.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            applyHighlightColor()
        }
    }

    private func applyHighlightColor() {
        // Never assign nil — on a layer-backed view that can leave the previous
        // fill composited as a translucent smear while scrolling.
        layer?.backgroundColor = highlighted
            ? NSColor.labelColor.withAlphaComponent(0.08).cgColor
            : NSColor.clear.cgColor
    }

    /// List-owned hover: rows do not track enter/exit themselves. Scrolling
    /// moves rows under a still cursor without those events, which left a
    /// stale highlight ("ghost") on the wrong row.
    func setHighlighted(_ on: Bool) {
        guard on != highlighted else { return }
        highlighted = on
        withEffectiveAppearance { applyHighlightColor() }
    }
}

/// Top-down coordinates. An NSScrollView's document view is bottom-up by
/// default, which stacks rows from the bottom and opens the list at its end.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The app chip's picker: Messenger's own sidebar, rebuilt natively.
///
/// Native rather than borrowed, because navigating the card to messenger.com
/// immediately redirects into the most recent conversation — the list never
/// actually appears. Laid out to match the real thing: a heading, a search
/// field, then 72pt rows.
final class ConversationListView: NSView {
    var onPick: ((BubbleConversation) -> Void)?
    /// Right-click → "Delete Chat…" on a row.
    var onDelete: ((BubbleConversation) -> Void)?
    /// Footer action: ask the controller for an older page of the inbox.
    var onLoadMore: (() -> Void)?
    /// A tab was picked; the controller switches Messenger's own list to it.
    var onFilterChange: ((InboxFilter) -> Void)?
    private(set) var filter: InboxFilter = .all
    private let stack = NSStackView()
    private let search = NSSearchField()
    private let tabs = NSSegmentedControl(
        labels: [L.t("Tất cả", "All"), L.t("Chưa đọc", "Unread"), L.t("Nhóm", "Groups")],
        trackingMode: .selectOne, target: nil, action: nil)
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    /// The page has no tab for the current filter. Unread then narrows the
    /// snapshot here instead; Groups has nothing to narrow by and says so.
    private var filterUnavailable = false
    /// False between a tab change and its first snapshot, so the empty note
    /// does not flash over a list that is still on its way.
    private var loaded = false
    private weak var scroll: NSScrollView?
    private var all: [BubbleConversation] = []
    private var rowsByID: [String: ConversationRow] = [:]
    private var hoverTracker: NSTrackingArea?
    private var canLoadMore = false
    private var loadMoreBusy = false
    private let loadMoreButton = NSButton()
    private let loadMoreWrap = NSView()
    private var renderGeneration = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let backdrop = NSVisualEffectView()
        backdrop.material = .sidebar
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)

        let title = NSTextField(labelWithString: L.t("Đoạn chat", "Chats"))
        title.font = .systemFont(ofSize: 24, weight: .bold)
        title.translatesAutoresizingMaskIntoConstraints = false
        addSubview(title)

        search.placeholderString = L.t("Tìm kiếm trên Messenger", "Search Messenger")
        search.font = .systemFont(ofSize: 13)
        search.focusRingType = .none
        search.target = self
        search.action = #selector(filterChanged)
        search.sendsWholeSearchString = false
        search.sendsSearchStringImmediately = true
        search.translatesAutoresizingMaskIntoConstraints = false
        addSubview(search)

        tabs.segmentStyle = .capsule
        tabs.segmentDistribution = .fillEqually
        tabs.controlSize = .regular
        tabs.selectedSegment = 0
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tabs)

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        self.scroll = scroll
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 8, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        loadMoreButton.bezelStyle = .flexiblePush
        loadMoreButton.isBordered = true
        loadMoreButton.font = .systemFont(ofSize: 13, weight: .semibold)
        loadMoreButton.target = self
        loadMoreButton.action = #selector(loadMoreTapped)
        loadMoreButton.translatesAutoresizingMaskIntoConstraints = false
        loadMoreButton.setButtonType(.momentaryPushIn)
        loadMoreButton.controlSize = .regular
        loadMoreWrap.translatesAutoresizingMaskIntoConstraints = false
        loadMoreWrap.addSubview(loadMoreButton)
        NSLayoutConstraint.activate([
            loadMoreWrap.heightAnchor.constraint(equalToConstant: 52),
            loadMoreButton.centerXAnchor.constraint(equalTo: loadMoreWrap.centerXAnchor),
            loadMoreButton.centerYAnchor.constraint(equalTo: loadMoreWrap.centerYAnchor),
            loadMoreButton.leadingAnchor.constraint(greaterThanOrEqualTo: loadMoreWrap.leadingAnchor, constant: 16),
            loadMoreButton.trailingAnchor.constraint(lessThanOrEqualTo: loadMoreWrap.trailingAnchor, constant: -16),
            loadMoreButton.heightAnchor.constraint(equalToConstant: 32),
        ])
        let clip = FlippedView()
        clip.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(stack)
        scroll.documentView = clip
        addSubview(scroll)
        addSubview(emptyLabel)

        // Hover is owned here (not per-row tracking). Scrolling under a still
        // cursor never fires mouseExited on the old row; clip bounds + live
        // scroll + mouseMoved all re-resolve the lit row from the pointer.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollClipMoved),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollClipMoved),
            name: NSScrollView.didLiveScrollNotification, object: scroll)

        NSLayoutConstraint.activate(
            backdrop.pinEdges(to: self) + stack.pinEdges(to: clip) + [
                title.topAnchor.constraint(equalTo: topAnchor, constant: 14),
                title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
                search.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 12),
                search.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
                search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
                search.heightAnchor.constraint(equalToConstant: 32),
                tabs.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
                tabs.leadingAnchor.constraint(equalTo: search.leadingAnchor),
                tabs.trailingAnchor.constraint(equalTo: search.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
                emptyLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 28),
                emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
                emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
                scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
                clip.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            ]
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracker { removeTrackingArea(hoverTracker) }
        let t = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(t)
        hoverTracker = t
    }

    override func mouseMoved(with event: NSEvent) { syncRowHighlights() }
    override func mouseEntered(with event: NSEvent) { syncRowHighlights() }
    override func mouseExited(with event: NSEvent) { clearRowHighlights() }

    func set(_ conversations: [BubbleConversation],
             canLoadMore: Bool = false,
             preserveScroll: Bool = false) {
        all = conversations
        loaded = true
        self.canLoadMore = canLoadMore
        let currentByID = Dictionary(conversations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rowsByID = rowsByID.filter { id, row in currentByID[id] == row.conversation }
        render(preserveScroll: preserveScroll)
    }

    func setLoadMoreBusy(_ busy: Bool) {
        loadMoreBusy = busy
        refreshLoadMoreTitle()
    }

    @objc private func filterChanged() { render(preserveScroll: true) }

    @objc private func tabChanged() {
        let picked = InboxFilter.allCases[max(0, min(tabs.selectedSegment, InboxFilter.allCases.count - 1))]
        guard picked != filter else { return }
        selectFilter(picked)
        onFilterChange?(picked)
    }

    /// Show `filter` as the current tab without asking the controller to
    /// switch; the old tab's rows go until the new snapshot arrives.
    func selectFilter(_ filter: InboxFilter) {
        self.filter = filter
        tabs.selectedSegment = InboxFilter.allCases.firstIndex(of: filter) ?? 0
        filterUnavailable = false
        loaded = false
        all = []
        canLoadMore = false
        render(preserveScroll: false)
    }

    /// Whether Messenger had a tab for the current filter.
    func setFilterAvailable(_ available: Bool) {
        guard filterUnavailable == available else { return }
        filterUnavailable = !available
        render(preserveScroll: true)
    }

    @objc private func loadMoreTapped() {
        guard canLoadMore, !loadMoreBusy else { return }
        onLoadMore?()
    }

    private func refreshLoadMoreTitle() {
        let title = loadMoreBusy
            ? L.t("Đang tải…", "Loading…")
            : L.t("Xem thêm đoạn chat…", "Load more chats…")
        loadMoreButton.title = title
        loadMoreButton.isEnabled = canLoadMore && !loadMoreBusy
        loadMoreButton.alphaValue = loadMoreBusy ? 0.55 : 1
    }

    private func render(preserveScroll: Bool = false) {
        let savedY = scroll?.contentView.bounds.origin.y ?? 0
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let filtering = !q.isEmpty
        var base = all
        if filterUnavailable {
            switch filter {
            case .all: break
            case .unread: base = all.filter(\.unread)
            case .groups: base = []
            }
        }
        let shown = filtering ? base.filter {
            $0.name.lowercased().contains(q) || $0.preview.lowercased().contains(q)
        } : base
        updateEmptyNote(isEmpty: shown.isEmpty, searching: filtering)

        clearRowHighlights()
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        var usedIDs = Set<String>()
        for convo in shown {
            let row: ConversationRow
            if usedIDs.insert(convo.id).inserted,
               let cached = rowsByID[convo.id],
               cached.conversation == convo {
                row = cached
            } else {
                let created = ConversationRow(conversation: convo)
                created.onPick = { [weak self] c in self?.onPick?(c) }
                created.onDelete = { [weak self] c in self?.onDelete?(c) }
                if rowsByID[convo.id] == nil {
                    rowsByID[convo.id] = created
                }
                row = created
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        // Footer only on the unfiltered inbox — search already narrows `all`.
        if canLoadMore, !filtering, !(filterUnavailable && filter != .all) {
            refreshLoadMoreTitle()
            stack.addArrangedSubview(loadMoreWrap)
            loadMoreWrap.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        renderGeneration &+= 1
        let generation = renderGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.renderGeneration == generation else { return }
            if preserveScroll {
                self.scroll?.documentView?.scroll(NSPoint(x: 0, y: savedY))
            } else {
                self.scroll?.documentView?.scroll(.zero)
            }
            if let scroll = self.scroll {
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            self.syncRowHighlights()
        }
    }

    private func updateEmptyNote(isEmpty: Bool, searching: Bool) {
        guard loaded, isEmpty else { emptyLabel.isHidden = true; return }
        if filterUnavailable, filter == .groups {
            emptyLabel.stringValue = L.t("Không tìm thấy mục Nhóm của Messenger.",
                                         "Couldn't find Messenger's Groups tab.")
        } else if searching {
            emptyLabel.stringValue = L.t("Không có đoạn chat nào khớp.", "No matching chats.")
        } else {
            switch filter {
            case .all: emptyLabel.stringValue = L.t("Chưa có đoạn chat nào.", "No chats yet.")
            case .unread: emptyLabel.stringValue = L.t("Không có đoạn chat chưa đọc.", "No unread chats.")
            case .groups: emptyLabel.stringValue = L.t("Không có đoạn chat nhóm nào.", "No group chats.")
            }
        }
        emptyLabel.isHidden = false
    }

    @objc private func scrollClipMoved() { syncRowHighlights() }

    private func clearRowHighlights() {
        stack.arrangedSubviews
            .compactMap { $0 as? ConversationRow }
            .forEach { $0.setHighlighted(false) }
    }

    private func syncRowHighlights() {
        guard let window else { clearRowHighlights(); return }
        let winP = window.mouseLocationOutsideOfEventStream
        let clip = scroll?.contentView
        for case let row as ConversationRow in stack.arrangedSubviews {
            let p = row.convert(winP, from: nil)
            var on = row.bounds.contains(p)
            if on, let clip {
                let inClip = clip.convert(winP, from: nil)
                on = clip.bounds.contains(inClip)
                let rowInClip = row.convert(row.bounds, to: clip)
                on = on && rowInClip.intersects(clip.bounds)
            }
            row.setHighlighted(on)
        }
    }
}
