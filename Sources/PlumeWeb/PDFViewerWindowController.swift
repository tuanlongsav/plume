import AppKit
import PDFKit
import PlumeCore
import PlumeUI

/// PDFView that opens the in-window find bar on Cmd+F. Handling the key
/// equivalent locally — rather than via a global Edit▸Find menu item — keeps
/// the shortcut scoped to PDF windows and leaves the main Messenger window's
/// own Cmd+F behaviour untouched.
private final class FindablePDFView: PDFView {
    var onFind: (() -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "f" {
            onFind?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Find-bar container whose background follows the light/dark appearance.
/// A plain CGColor snapshot would not re-resolve when the theme changes.
private final class FindBarStack: NSStackView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
    }
    func applyBackground() {
        wantsLayer = true
        withEffectiveAppearance { layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor }
    }
}

/// A standalone native window that renders a downloaded PDF with PDFKit.
///
/// Usage from anywhere (e.g. after a WKDownload finishes):
///
///     PDFViewerWindowController.open(fileURL)
///
/// The controller keeps itself alive (see `registry`) so the caller does not
/// have to hold a reference; it releases on `windowWillClose`.
public final class PDFViewerWindowController: NSWindowController {

    // MARK: - Lifetime / manager pattern

    /// Owns every live viewer so ARC doesn't deallocate the window out from
    /// under the user. Controllers add themselves on load and remove
    /// themselves in `windowWillClose(_:)`. Nothing else retains them.
    private static var registry: [PDFViewerWindowController] = []

    /// Step applied between consecutive PDF windows (right and down, in pt).
    public static let cascadeOffset: CGFloat = 26

    /// The last window top-left we placed, used to cascade subsequent windows
    /// so two PDFs don't open exactly on top of each other.
    private static var lastCascadeTopLeft: NSPoint?

    /// Pure cascade placement: for the first window (`lastTopLeft == nil`)
    /// returns the window's true top-left (`minX`, `maxY`); for subsequent
    /// windows steps right and down by `cascadeOffset` in AppKit coordinates.
    public static func nextCascadeTopLeft(lastTopLeft: NSPoint?, windowFrame: NSRect) -> NSPoint {
        guard let last = lastTopLeft else {
            return NSPoint(x: windowFrame.minX, y: windowFrame.maxY)
        }
        return NSPoint(x: last.x + cascadeOffset, y: last.y - cascadeOffset)
    }

    /// Open (or, if already open for this file or attachment source, just
    /// focus) a viewer for `url`. Returns the controller in case the caller
    /// wants it; safe to ignore.
    @discardableResult
    public static func open(_ url: URL, sourceKey: String? = nil) -> PDFViewerWindowController {
        let canonical = url.standardizedFileURL
        // Re-focus an existing window for the same file or source attachment
        // instead of duplicating.
        if let existing = registry.first(where: {
            $0.fileURL.standardizedFileURL == canonical
                || (sourceKey != nil && $0.sourceKey == sourceKey)
        }) {
            if existing.fileURL.standardizedFileURL != canonical {
                removeTempDownloadIfCached(canonical)
            }
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.plumeActivate()
            return existing
        }

        let controller = PDFViewerWindowController(fileURL: url, sourceKey: sourceKey)
        registry.append(controller)
        controller.showWindow(nil)
        NSApp.plumeActivate()
        return controller
    }

    /// Per-download temp subfolder directly under `AttachmentDownloadManager.downloadsDir`,
    /// or nil when `fileURL` lives outside the throwaway cache.
    private static func tempDownloadParentIfCached(_ fileURL: URL) -> URL? {
        let cacheRoot = AttachmentDownloadManager.downloadsDir.standardizedFileURL.path
        let prefix = cacheRoot.hasSuffix("/") ? cacheRoot : cacheRoot + "/"
        let parent = fileURL.standardizedFileURL.deletingLastPathComponent()
        guard parent.path.hasPrefix(prefix),
              parent.deletingLastPathComponent().path == cacheRoot else {
            return nil
        }
        return parent
    }

    private static func removeTempDownloadIfCached(_ fileURL: URL) {
        guard let dir = tempDownloadParentIfCached(fileURL) else { return }
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: - Stored state

    public let fileURL: URL
    private let sourceKey: String?
    private let pdfView = FindablePDFView()

    /// Search field lives in a hidden accessory bar toggled by Cmd+F
    /// (via `FindablePDFView`) or the toolbar's Find button.
    private let findBar = FindBarStack()
    private let searchField = NSSearchField()
    private var findBarHeight: NSLayoutConstraint!
    private var searchMatches: [PDFSelection] = []
    private var currentMatchIndex = -1
    private var isSearching = false
    private var searchGeneration: UInt64 = 0
    /// Tracks background Save-a-Copy operations so `windowWillClose` defers
    /// deleting the cached temp PDF until copying finishes.
    private var pendingSaveCount = 0
    private var deferredCleanupDir: URL?

    // MARK: - Init

    public init(fileURL: URL, sourceKey: String? = nil) {
        self.fileURL = fileURL
        self.sourceKey = sourceKey

        // Sensible default size; centred-then-cascaded below.
        let content = NSRect(x: 0, y: 0, width: 800, height: 900)
        let window = NSWindow(
            contentRect: content,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = fileURL.lastPathComponent
        window.minSize = NSSize(width: 480, height: 480)
        window.tabbingMode = .disallowed          // each PDF is its own window
        window.isReleasedWhenClosed = false       // ARC + our registry own it

        super.init(window: window)

        window.delegate = self
        cascadeWindow(window)
        buildUI()
        loadDocument()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Window placement

    private func cascadeWindow(_ window: NSWindow) {
        if let last = Self.lastCascadeTopLeft {
            let target = Self.nextCascadeTopLeft(lastTopLeft: last, windowFrame: window.frame)
            _ = window.cascadeTopLeft(from: target)
            Self.lastCascadeTopLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        } else {
            window.center()
            Self.lastCascadeTopLeft = Self.nextCascadeTopLeft(lastTopLeft: nil, windowFrame: window.frame)
        }
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let window = window else { return }

        // --- PDFView configuration -----------------------------------------
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        pdfView.autoScales = true                       // fit width, reflow on resize
        pdfView.displayMode = .singlePageContinuous     // vertical scroll of all pages
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true               // gaps + shadow between pages
        pdfView.pageShadowsEnabled = true
        pdfView.backgroundColor = Theme.stateBackground // matches app light/dark surface
        // Pinch-to-zoom and the zoomIn/zoomOut actions are enabled by default;
        // we just bound the range so users can't zoom to uselessness.
        pdfView.maxScaleFactor = 6.0
        pdfView.minScaleFactor = 0.25
        pdfView.onFind = { [weak self] in self?.showFindBar() }   // Cmd+F

        // --- Toolbar --------------------------------------------------------
        let toolbar = NSToolbar(identifier: "PDFViewerToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbarStyle = .unified
        window.toolbar = toolbar

        // --- Find bar (hidden until Cmd+F) ----------------------------------
        buildFindBar()

        // --- Layout ---------------------------------------------------------
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(findBar)
        container.addSubview(pdfView)
        window.contentView = container

        findBarHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            findBar.topAnchor.constraint(equalTo: container.topAnchor),
            findBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            findBarHeight,

            pdfView.topAnchor.constraint(equalTo: findBar.bottomAnchor),
            pdfView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            pdfView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    private func buildFindBar() {
        findBar.orientation = .horizontal
        findBar.translatesAutoresizingMaskIntoConstraints = false
        findBar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        findBar.spacing = 8
        findBar.applyBackground()
        findBar.isHidden = true

        searchField.placeholderString = L.t("Tìm trong tài liệu", "Find in document")
        searchField.target = self
        searchField.action = #selector(performFind(_:))
        searchField.sendsSearchStringImmediately = false
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let prev = NSButton(image: NSImage(systemSymbolName: "chevron.up",
                                           accessibilityDescription: L.t("Kết quả trước", "Previous")) ?? NSImage(),
                            target: self, action: #selector(findPrevious))
        let next = NSButton(image: NSImage(systemSymbolName: "chevron.down",
                                           accessibilityDescription: L.t("Kết quả sau", "Next")) ?? NSImage(),
                            target: self, action: #selector(findNext))
        let done = NSButton(title: L.t("Xong", "Done"),
                            target: self, action: #selector(hideFindBar))
        for b in [prev, next] { b.bezelStyle = .push; b.setButtonType(.momentaryPushIn) }
        done.bezelStyle = .push

        findBar.addArrangedSubview(searchField)
        findBar.addArrangedSubview(prev)
        findBar.addArrangedSubview(next)
        findBar.addArrangedSubview(done)
    }

    // MARK: - Document loading & failure handling

    private func loadDocument() {
        // PDFDocument(url:) returns nil for missing/corrupt/encrypted-unreadable
        // files. We never force-unwrap it, so a bad file shows an inline message
        // instead of crashing.
        guard let document = PDFDocument(url: fileURL) else {
            showFailurePlaceholder()
            return
        }
        document.delegate = self
        pdfView.document = document
    }

    private func showFailurePlaceholder() {
        guard let container = window?.contentView else { return }
        pdfView.isHidden = true

        let label = NSTextField(labelWithString: L.t(
            "Không mở được PDF này.\nTệp có thể bị hỏng hoặc không phải PDF hợp lệ.",
            "Couldn't open this PDF.\nThe file may be corrupt or not a valid PDF."))
        label.alignment = .center
        label.maximumNumberOfLines = 0
        label.textColor = Theme.textSecondary
        label.font = .systemFont(ofSize: 13)
        label.translatesAutoresizingMaskIntoConstraints = false

        let reveal = NSButton(title: L.t("Hiện trong Finder", "Reveal in Finder"),
                              target: self, action: #selector(revealInFinder))
        reveal.bezelStyle = .push
        reveal.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(label)
        container.addSubview(reveal)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor, constant: -16),
            reveal.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            reveal.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 16),
        ])
    }

    // MARK: - Actions: Save a Copy

    @objc private func saveCopy(_ sender: Any?) {
        guard let window = window else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = fileURL.lastPathComponent
        panel.allowedContentTypes = [.pdf]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let dest = panel.url else { return }
            let source = self.fileURL
            self.pendingSaveCount += 1
            DispatchQueue.global(qos: .userInitiated).async {
                var copyError: Error?
                do {
                    let fm = FileManager.default
                    if fm.fileExists(atPath: dest.path) {
                        // Copy first, then swap it in: deleting the old file up
                        // front lost it whenever the copy then failed.
                        let scratch = try fm.url(for: .itemReplacementDirectory,
                                                 in: .userDomainMask,
                                                 appropriateFor: dest, create: true)
                        defer { try? fm.removeItem(at: scratch) }
                        let staged = scratch.appendingPathComponent(dest.lastPathComponent)
                        try fm.copyItem(at: source, to: staged)
                        _ = try fm.replaceItemAt(dest, withItemAt: staged)
                    } else {
                        try fm.copyItem(at: source, to: dest)
                    }
                } catch {
                    copyError = error
                }
                DispatchQueue.main.async {
                    self.pendingSaveCount -= 1
                    if self.pendingSaveCount == 0, let dir = self.deferredCleanupDir {
                        self.deferredCleanupDir = nil
                        DispatchQueue.global(qos: .utility).async {
                            try? FileManager.default.removeItem(at: dir)
                        }
                    }
                    if let copyError { self.showError(copyError) }
                }
            }
        }
    }

    // MARK: - Actions: Reveal in Finder

    @objc private func revealInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    // MARK: - Actions: Find

    /// Invoked by the toolbar's Find button. Cmd+F is handled locally by
    /// `FindablePDFView`; opens our in-window find bar.
    @objc public func performFindPanelAction(_ sender: Any?) {
        guard pdfView.document != nil, !pdfView.isHidden else { return }
        showFindBar()
    }

    private func showFindBar() {
        guard pdfView.document != nil, !pdfView.isHidden else { return }
        findBar.isHidden = false
        findBarHeight.constant = 40
        window?.makeFirstResponder(searchField)
    }

    @objc private func hideFindBar() {
        searchGeneration &+= 1
        isSearching = false
        pdfView.document?.cancelFindString()
        findBar.isHidden = true
        findBarHeight.constant = 0
        pdfView.highlightedSelections = nil
        searchMatches = []
        currentMatchIndex = -1
        window?.makeFirstResponder(pdfView)
    }

    @objc private func performFind(_ sender: Any?) {
        guard let document = pdfView.document else { return }
        let query = searchField.stringValue
        searchGeneration &+= 1
        isSearching = false
        document.cancelFindString()
        pdfView.highlightedSelections = nil
        searchMatches = []
        currentMatchIndex = -1

        guard !query.isEmpty else { return }
        // PDFKit's incremental async search keeps the main thread responsive
        // on large PDFs and delivers matches via `PDFDocumentDelegate`.
        isSearching = true
        document.beginFindString(query, withOptions: [.caseInsensitive])
    }

    @objc private func findNext() { advanceMatch(by: 1) }
    @objc private func findPrevious() { advanceMatch(by: -1) }

    private func advanceMatch(by delta: Int) {
        guard !searchMatches.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex + delta + searchMatches.count) % searchMatches.count
        let match = searchMatches[currentMatchIndex]
        pdfView.setCurrentSelection(match, animate: true)
        pdfView.scrollSelectionToVisible(nil)
    }

    // MARK: - Actions: Zoom (toolbar) — PDFView provides these for free

    @objc private func zoomIn(_ sender: Any?)  { pdfView.zoomIn(sender) }
    @objc private func zoomOut(_ sender: Any?) { pdfView.zoomOut(sender) }
    @objc private func actualSize(_ sender: Any?) {
        // autoScales must be off first, or setting scaleFactor is discarded
        // when PDFView re-fits to the view.
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
    }

    // MARK: - Error presentation

    private func showError(_ error: Error) {
        guard let window = window, window.isVisible else { NSAlert(error: error).runModal(); return }
        NSAlert(error: error).beginSheetModal(for: window)
    }
}

// MARK: - NSWindowDelegate (lifetime release)

extension PDFViewerWindowController: NSWindowDelegate {
    public func windowWillClose(_ notification: Notification) {
        searchGeneration &+= 1
        isSearching = false
        pdfView.document?.cancelFindString()
        pdfView.document?.delegate = nil
        // Drop our self-reference so ARC can deallocate the controller (and the
        // window it owns). This is what prevents the leak.
        Self.registry.removeAll { $0 === self }
        if Self.registry.isEmpty { Self.lastCascadeTopLeft = nil }
        // Clean up the per-download temp folder once the viewer closes (or
        // defer until any in-flight Save-a-Copy finishes).
        if let tempDir = Self.tempDownloadParentIfCached(fileURL) {
            if pendingSaveCount > 0 {
                deferredCleanupDir = tempDir
            } else {
                DispatchQueue.global(qos: .utility).async {
                    try? FileManager.default.removeItem(at: tempDir)
                }
            }
        }
    }
}

// MARK: - PDFDocumentDelegate (incremental async find)

extension PDFViewerWindowController: PDFDocumentDelegate {
    public func didMatchString(_ instance: PDFSelection) {
        let gen = searchGeneration
        let apply = { [weak self] in
            guard let self, self.isSearching, self.searchGeneration == gen else { return }
            self.searchMatches.append(instance)
            if self.searchMatches.count == 1 {
                self.pdfView.highlightedSelections = [instance]
                self.advanceMatch(by: 1)
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    public func documentDidEndDocumentFind(_ notification: Notification) {
        let gen = searchGeneration
        let apply = { [weak self] in
            guard let self, self.isSearching, self.searchGeneration == gen else { return }
            self.isSearching = false
            self.pdfView.highlightedSelections = self.searchMatches.isEmpty ? nil : self.searchMatches
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }
}

// MARK: - NSToolbarDelegate

extension PDFViewerWindowController: NSToolbarDelegate {

    private static let saveItemID   = NSToolbarItem.Identifier("pdf.saveCopy")
    private static let revealItemID = NSToolbarItem.Identifier("pdf.reveal")
    private static let findItemID   = NSToolbarItem.Identifier("pdf.find")
    private static let zoomItemID   = NSToolbarItem.Identifier("pdf.zoom")

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.zoomItemID, .flexibleSpace, Self.findItemID,
         Self.revealItemID, Self.saveItemID]
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space, .flexibleSpace]
    }

    public func toolbar(_ toolbar: NSToolbar,
                        itemForItemIdentifier id: NSToolbarItem.Identifier,
                        willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.saveItemID:
            return NSToolbarItem.plumeSymbolButton(
                id: id, symbol: "square.and.arrow.down",
                label: L.t("Lưu bản sao", "Save a Copy"),
                target: self, action: #selector(saveCopy(_:)))
        case Self.revealItemID:
            return NSToolbarItem.plumeSymbolButton(
                id: id, symbol: "folder",
                label: L.t("Hiện trong Finder", "Reveal in Finder"),
                target: self, action: #selector(revealInFinder(_:)))
        case Self.findItemID:
            return NSToolbarItem.plumeSymbolButton(
                id: id, symbol: "magnifyingglass",
                label: L.t("Tìm", "Find"),
                target: self, action: #selector(performFindPanelAction(_:)))
        case Self.zoomItemID:
            return zoomSegmentedItem(id)
        default:
            return nil
        }
    }

    private func zoomSegmentedItem(_ id: NSToolbarItem.Identifier) -> NSToolbarItem {
        let seg = NSSegmentedControl(labels: ["−", "1:1", "+"],
                                     trackingMode: .momentary,
                                     target: self, action: #selector(zoomSegmentChanged(_:)))
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = seg
        item.label = L.t("Thu phóng", "Zoom")
        return item
    }

    @objc private func zoomSegmentChanged(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 0: zoomOut(sender)
        case 1: actualSize(sender)
        default: zoomIn(sender)
        }
    }
}
