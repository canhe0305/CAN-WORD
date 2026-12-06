import AppKit
import QuartzCore

struct SidebarPageSummary: Hashable, Sendable {
    let pageIndex: Int
    let excerpt: String
}

struct SidebarOpenDocItem {
    weak var document: NSDocument?
    let title: String
    let isCurrent: Bool
    let isEdited: Bool
}

@MainActor
final class SidebarEdgeTriggerView: NSView {
    var onHoverIntentEntered: (() -> Void)?
    private var intentWorkItem: DispatchWorkItem?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        intentWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onHoverIntentEntered?()
        }
        intentWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    override func mouseExited(with event: NSEvent) {
        intentWorkItem?.cancel()
    }
}

/// Structurally integrated, native vibrancy left sidebar with 3 tabs: 文件 / 大纲 / 页面.
@MainActor
final class IntegratedSidebarView: NSVisualEffectView, NSTableViewDataSource, NSTableViewDelegate {
    static let expandedWidth: CGFloat = 236

    enum Tab: Int {
        case files = 0
        case outline = 1
        case pages = 2
    }

    var onSelectHeading: ((OutlineHeading) -> Void)?
    var onSelectPage: ((Int) -> Void)?
    var onSwitchDocument: ((NSDocument) -> Void)?
    var onCloseDocument: ((NSDocument) -> Void)?
    var onCloseOtherDocuments: ((NSDocument) -> Void)?
    var onOpenRecentURL: ((URL) -> Void)?
    var onNewDocument: (() -> Void)?
    var onOpenDocument: (() -> Void)?
    var onTogglePin: ((Bool) -> Void)?
    var onMouseExitedSidebar: (() -> Void)?
    var onMouseEnteredSidebar: (() -> Void)?

    private(set) var activeTab: Tab = .outline
    private(set) var isPinned = false

    private let contentContainer = NSView()
    private let tabControl = NSSegmentedControl(labels: ["文件", "大纲", "页面"], trackingMode: .selectOne, target: nil, action: nil)
    private let pinButton = NSButton()
    private let table = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let footerBar = NSView()

    private var headings = [OutlineHeading]()
    private var pages = [SidebarPageSummary]()
    private var openDocs = [SidebarOpenDocItem]()
    private var recentURLs = [URL]()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        self.material = .sidebar
        self.blendingMode = .withinWindow
        self.state = .followsWindowActiveState
        self.clipsToBounds = true
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        onMouseEnteredSidebar?()
    }

    override func mouseExited(with event: NSEvent) {
        onMouseExitedSidebar?()
    }

    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        pinButton.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: "固定侧栏")
        pinButton.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
        pinButton.toolTip = pinned ? "取消固定（移出自动收起）" : "固定侧栏常驻"
    }

    func selectTab(_ tab: Tab) {
        activeTab = tab
        tabControl.selectedSegment = tab.rawValue
        footerBar.isHidden = tab != .files
        reloadVisibleList()
    }

    func updateHeadings(_ list: [OutlineHeading]) {
        headings = list
        if activeTab == .outline { reloadVisibleList() }
    }

    func updatePages(_ list: [SidebarPageSummary]) {
        pages = list
        if activeTab == .pages { reloadVisibleList() }
    }

    func updateDocuments(open: [SidebarOpenDocItem], recent: [URL]) {
        openDocs = open
        recentURLs = recent
        if activeTab == .files { reloadVisibleList() }
    }

    private func reloadVisibleList() {
        switch activeTab {
        case .files:
            table.rowHeight = 32
            emptyLabel.stringValue = "暂无已打开文档"
            emptyLabel.isHidden = !(openDocs.isEmpty && recentURLs.isEmpty)
        case .outline:
            table.rowHeight = 28
            emptyLabel.stringValue = "暂无标题\n将段落设为「标题 1–3」自动生成大纲"
            emptyLabel.isHidden = !headings.isEmpty
        case .pages:
            table.rowHeight = 72
            emptyLabel.stringValue = "第 1 页"
            emptyLabel.isHidden = !pages.isEmpty
        }
        table.reloadData()
    }

    private func setupUI() {
        // Pin contentContainer to trailing edge with fixed 236pt width so sliding 0<->236 never squishes text!
        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentContainer)

        let rightSep = NSBox()
        rightSep.boxType = .separator
        rightSep.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rightSep)

        tabControl.target = self
        tabControl.action = #selector(onTabChanged(_:))
        tabControl.segmentStyle = .rounded
        tabControl.controlSize = .small
        tabControl.selectedSegment = activeTab.rawValue
        tabControl.segmentDistribution = .fillEqually
        tabControl.translatesAutoresizingMaskIntoConstraints = false

        pinButton.isBordered = false
        pinButton.bezelStyle = .accessoryBarAction
        pinButton.target = self
        pinButton.action = #selector(onPinClicked)
        pinButton.translatesAutoresizingMaskIntoConstraints = false
        setPinned(false)

        let headerSep = NSBox()
        headerSep.boxType = .separator
        headerSep.translatesAutoresizingMaskIntoConstraints = false

        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 28
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.style = .sourceList
        table.dataSource = self
        table.delegate = self
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SidebarCol"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = table

        emptyLabel.font = .systemFont(ofSize: 11.5)
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.maximumNumberOfLines = 3
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        // Footer quick actions for Files tab
        footerBar.translatesAutoresizingMaskIntoConstraints = false
        footerBar.isHidden = activeTab != .files
        let footerSep = NSBox()
        footerSep.boxType = .separator
        footerSep.translatesAutoresizingMaskIntoConstraints = false
        let newBtn = NSButton(title: "新建文档", image: NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: nil) ?? NSImage(), target: self, action: #selector(onNewClick))
        newBtn.imagePosition = .imageLeading
        newBtn.bezelStyle = .accessoryBarAction
        newBtn.controlSize = .small
        let openBtn = NSButton(title: "打开…", image: NSImage(systemSymbolName: "folder", accessibilityDescription: nil) ?? NSImage(), target: self, action: #selector(onOpenClick))
        openBtn.imagePosition = .imageLeading
        openBtn.bezelStyle = .accessoryBarAction
        openBtn.controlSize = .small
        let footerStack = NSStackView(views: [newBtn, NSView(), openBtn])
        footerStack.orientation = .horizontal
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerBar.addSubview(footerSep)
        footerBar.addSubview(footerStack)
        NSLayoutConstraint.activate([
            footerSep.topAnchor.constraint(equalTo: footerBar.topAnchor),
            footerSep.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor),
            footerSep.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor),
            footerStack.leadingAnchor.constraint(equalTo: footerBar.leadingAnchor, constant: 10),
            footerStack.trailingAnchor.constraint(equalTo: footerBar.trailingAnchor, constant: -10),
            footerStack.centerYAnchor.constraint(equalTo: footerBar.centerYAnchor)
        ])

        contentContainer.addSubview(tabControl)
        contentContainer.addSubview(pinButton)
        contentContainer.addSubview(headerSep)
        contentContainer.addSubview(scroll)
        contentContainer.addSubview(emptyLabel)
        contentContainer.addSubview(footerBar)

        NSLayoutConstraint.activate([
            contentContainer.topAnchor.constraint(equalTo: topAnchor),
            contentContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1),
            contentContainer.widthAnchor.constraint(equalToConstant: Self.expandedWidth - 1),

            rightSep.topAnchor.constraint(equalTo: topAnchor),
            rightSep.bottomAnchor.constraint(equalTo: bottomAnchor),
            rightSep.trailingAnchor.constraint(equalTo: trailingAnchor),
            rightSep.widthAnchor.constraint(equalToConstant: 1),

            tabControl.topAnchor.constraint(equalTo: contentContainer.topAnchor, constant: 10),
            tabControl.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 10),
            tabControl.trailingAnchor.constraint(equalTo: pinButton.leadingAnchor, constant: -6),

            pinButton.centerYAnchor.constraint(equalTo: tabControl.centerYAnchor),
            pinButton.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -8),
            pinButton.widthAnchor.constraint(equalToConstant: 22),
            pinButton.heightAnchor.constraint(equalToConstant: 22),

            headerSep.topAnchor.constraint(equalTo: tabControl.bottomAnchor, constant: 10),
            headerSep.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            headerSep.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: headerSep.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: footerBar.topAnchor),

            emptyLabel.topAnchor.constraint(equalTo: headerSep.bottomAnchor, constant: 28),
            emptyLabel.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor, constant: 16),
            emptyLabel.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor, constant: -16),

            footerBar.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            footerBar.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            footerBar.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
            footerBar.heightAnchor.constraint(equalToConstant: 36)
        ])
    }

    @objc private func onTabChanged(_ sender: NSSegmentedControl) {
        if let tab = Tab(rawValue: sender.selectedSegment) {
            selectTab(tab)
        }
    }

    @objc private func onPinClicked() {
        setPinned(!isPinned)
        onTogglePin?(isPinned)
    }

    @objc private func onNewClick() { onNewDocument?() }
    @objc private func onOpenClick() { onOpenDocument?() }

    // MARK: - NSTableViewDataSource / Delegate

    private enum FileRow {
        case sectionHeader(String)
        case openDoc(SidebarOpenDocItem)
        case recent(URL)
    }

    private func fileRows() -> [FileRow] {
        var rows = [FileRow]()
        if !openDocs.isEmpty {
            rows.append(.sectionHeader("已打开 (\(openDocs.count))"))
            rows.append(contentsOf: openDocs.map { .openDoc($0) })
        }
        let filteredRecent = recentURLs.prefix(8)
        if !filteredRecent.isEmpty {
            rows.append(.sectionHeader("最近文件"))
            rows.append(contentsOf: filteredRecent.map { .recent($0) })
        }
        return rows
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        switch activeTab {
        case .files: return fileRows().count
        case .outline: return headings.count
        case .pages: return pages.count
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if activeTab == .files {
            let rows = fileRows()
            if row < rows.count, case .sectionHeader = rows[row] { return false }
        }
        return true
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch activeTab {
        case .files:
            let rows = fileRows()
            if row < rows.count, case .sectionHeader = rows[row] { return 22 }
            return 30
        case .outline:
            return 28
        case .pages:
            return 74
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch activeTab {
        case .files:
            let rows = fileRows()
            guard row < rows.count else { return nil }
            switch rows[row] {
            case .sectionHeader(let title):
                let lbl = NSTextField(labelWithString: title)
                lbl.font = .systemFont(ofSize: 10.5, weight: .semibold)
                lbl.textColor = .tertiaryLabelColor
                lbl.translatesAutoresizingMaskIntoConstraints = false
                let wrap = NSView()
                wrap.addSubview(lbl)
                NSLayoutConstraint.activate([
                    lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 10),
                    lbl.centerYAnchor.constraint(equalTo: wrap.centerYAnchor)
                ])
                return wrap

            case .openDoc(let item):
                let wrap = NSView()
                wrap.wantsLayer = true
                if item.isCurrent {
                    wrap.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
                    wrap.layer?.cornerRadius = 5
                }
                let icon = NSImageView()
                icon.image = NSImage(systemSymbolName: "doc.text.fill", accessibilityDescription: nil)
                icon.contentTintColor = item.isCurrent ? .controlAccentColor : .secondaryLabelColor
                icon.translatesAutoresizingMaskIntoConstraints = false

                let titleText = item.isEdited ? "• \(item.title)" : item.title
                let lbl = NSTextField(labelWithString: titleText)
                lbl.lineBreakMode = .byTruncatingMiddle
                lbl.font = .systemFont(ofSize: 12, weight: item.isCurrent ? .semibold : .regular)
                lbl.textColor = item.isCurrent ? .labelColor : .secondaryLabelColor
                lbl.translatesAutoresizingMaskIntoConstraints = false

                let closeBtn = DocCloseActionButton(document: item.document) { [weak self] doc in
                    self?.onCloseDocument?(doc)
                }

                wrap.addSubview(icon)
                wrap.addSubview(lbl)
                wrap.addSubview(closeBtn)
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 10),
                    icon.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: 14),
                    icon.heightAnchor.constraint(equalToConstant: 14),
                    lbl.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                    lbl.trailingAnchor.constraint(equalTo: closeBtn.leadingAnchor, constant: -4),
                    lbl.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                    closeBtn.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -6),
                    closeBtn.centerYAnchor.constraint(equalTo: wrap.centerYAnchor)
                ])
                return wrap

            case .recent(let url):
                let wrap = NSView()
                let icon = NSImageView()
                icon.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
                icon.contentTintColor = .tertiaryLabelColor
                icon.translatesAutoresizingMaskIntoConstraints = false

                let lbl = NSTextField(labelWithString: url.lastPathComponent)
                lbl.lineBreakMode = .byTruncatingMiddle
                lbl.font = .systemFont(ofSize: 11.5)
                lbl.textColor = .secondaryLabelColor
                lbl.translatesAutoresizingMaskIntoConstraints = false

                wrap.addSubview(icon)
                wrap.addSubview(lbl)
                NSLayoutConstraint.activate([
                    icon.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 10),
                    icon.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                    icon.widthAnchor.constraint(equalToConstant: 13),
                    icon.heightAnchor.constraint(equalToConstant: 13),
                    lbl.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                    lbl.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -8),
                    lbl.centerYAnchor.constraint(equalTo: wrap.centerYAnchor)
                ])
                return wrap
            }

        case .outline:
            guard row < headings.count else { return nil }
            let item = headings[row]
            let cell = NSTextField(labelWithString: item.title)
            cell.lineBreakMode = .byTruncatingTail
            cell.font = item.level == 1 ? .systemFont(ofSize: 12.5, weight: .semibold) : .systemFont(ofSize: 12)
            cell.textColor = item.level == 1 ? .labelColor : .secondaryLabelColor
            let wrapper = NSView()
            cell.translatesAutoresizingMaskIntoConstraints = false
            wrapper.addSubview(cell)
            let indent = CGFloat(max(0, item.level - 1) * 12 + 10)
            NSLayoutConstraint.activate([
                cell.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor),
                cell.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: indent),
                cell.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -8)
            ])
            return wrapper

        case .pages:
            guard row < pages.count else { return nil }
            let summary = pages[row]
            let wrap = NSView()

            let miniPaper = NSView()
            miniPaper.wantsLayer = true
            miniPaper.layer?.backgroundColor = NSColor.white.cgColor
            miniPaper.layer?.cornerRadius = 3
            miniPaper.layer?.borderWidth = 0.75
            miniPaper.layer?.borderColor = NSColor.separatorColor.cgColor
            miniPaper.translatesAutoresizingMaskIntoConstraints = false

            let miniLines = NSTextField(wrappingLabelWithString: summary.excerpt.isEmpty ? "（空白页）" : summary.excerpt)
            miniLines.font = .systemFont(ofSize: 6.5)
            miniLines.textColor = NSColor(srgbRed: 0.25, green: 0.27, blue: 0.30, alpha: 1)
            miniLines.maximumNumberOfLines = 4
            miniLines.lineBreakMode = .byTruncatingTail
            miniLines.translatesAutoresizingMaskIntoConstraints = false
            miniPaper.addSubview(miniLines)

            let numLbl = NSTextField(labelWithString: "第 \(summary.pageIndex + 1) 页")
            numLbl.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
            numLbl.textColor = .labelColor
            numLbl.translatesAutoresizingMaskIntoConstraints = false

            let snippetLbl = NSTextField(labelWithString: summary.excerpt.isEmpty ? "A4 空白页" : summary.excerpt)
            snippetLbl.font = .systemFont(ofSize: 10.5)
            snippetLbl.textColor = .secondaryLabelColor
            snippetLbl.lineBreakMode = .byTruncatingTail
            snippetLbl.translatesAutoresizingMaskIntoConstraints = false

            wrap.addSubview(miniPaper)
            wrap.addSubview(numLbl)
            wrap.addSubview(snippetLbl)
            NSLayoutConstraint.activate([
                miniPaper.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 10),
                miniPaper.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                miniPaper.widthAnchor.constraint(equalToConstant: 44),
                miniPaper.heightAnchor.constraint(equalToConstant: 60),
                miniLines.topAnchor.constraint(equalTo: miniPaper.topAnchor, constant: 4),
                miniLines.leadingAnchor.constraint(equalTo: miniPaper.leadingAnchor, constant: 4),
                miniLines.trailingAnchor.constraint(equalTo: miniPaper.trailingAnchor, constant: -4),
                miniLines.bottomAnchor.constraint(lessThanOrEqualTo: miniPaper.bottomAnchor, constant: -4),

                numLbl.leadingAnchor.constraint(equalTo: miniPaper.trailingAnchor, constant: 10),
                numLbl.topAnchor.constraint(equalTo: miniPaper.topAnchor, constant: 10),
                numLbl.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -8),

                snippetLbl.leadingAnchor.constraint(equalTo: miniPaper.trailingAnchor, constant: 10),
                snippetLbl.topAnchor.constraint(equalTo: numLbl.bottomAnchor, constant: 4),
                snippetLbl.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -8)
            ])
            return wrap
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0 else { return }
        switch activeTab {
        case .files:
            let rows = fileRows()
            guard row < rows.count else { return }
            switch rows[row] {
            case .openDoc(let item):
                if let doc = item.document { onSwitchDocument?(doc) }
            case .recent(let url):
                onOpenRecentURL?(url)
            case .sectionHeader:
                break
            }
        case .outline:
            guard row < headings.count else { return }
            onSelectHeading?(headings[row])
        case .pages:
            guard row < pages.count else { return }
            onSelectPage?(pages[row].pageIndex)
        }
    }
}

extension IntegratedSidebarView: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard activeTab == .files else { return }
        let row = table.clickedRow
        let rows = fileRows()
        guard row >= 0, row < rows.count, case .openDoc(let item) = rows[row], let doc = item.document else { return }

        let closeItem = NSMenuItem(title: "关闭「\(item.title)」", action: #selector(onMenuCloseDoc(_:)), keyEquivalent: "")
        closeItem.target = self
        closeItem.representedObject = doc
        menu.addItem(closeItem)

        if openDocs.count > 1 {
            let closeOthers = NSMenuItem(title: "关闭其他文档", action: #selector(onMenuCloseOthers(_:)), keyEquivalent: "")
            closeOthers.target = self
            closeOthers.representedObject = doc
            menu.addItem(closeOthers)
        }
        if let url = doc.fileURL {
            menu.addItem(.separator())
            let reveal = NSMenuItem(title: "在访达中显示", action: #selector(onMenuRevealURL(_:)), keyEquivalent: "")
            reveal.target = self
            reveal.representedObject = url
            menu.addItem(reveal)
        }
    }

    @objc private func onMenuCloseDoc(_ sender: NSMenuItem) {
        if let doc = sender.representedObject as? NSDocument { onCloseDocument?(doc) }
    }

    @objc private func onMenuCloseOthers(_ sender: NSMenuItem) {
        if let doc = sender.representedObject as? NSDocument { onCloseOtherDocuments?(doc) }
    }

    @objc private func onMenuRevealURL(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}

@MainActor
final class DocCloseActionButton: NSButton {
    private weak var targetDocument: NSDocument?
    private let onClose: (NSDocument) -> Void

    init(document: NSDocument?, onClose: @escaping (NSDocument) -> Void) {
        self.targetDocument = document
        self.onClose = onClose
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        self.title = ""
        self.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭文档")
        self.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        self.contentTintColor = .tertiaryLabelColor
        self.isBordered = false
        self.bezelStyle = .accessoryBarAction
        self.toolTip = "关闭此文档"
        self.target = self
        self.action = #selector(clicked)
        self.translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 18).isActive = true
        heightAnchor.constraint(equalToConstant: 18).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { contentTintColor = .labelColor }
    override func mouseExited(with event: NSEvent) { contentTintColor = .tertiaryLabelColor }

    @objc private func clicked() {
        if let doc = targetDocument { onClose(doc) }
    }
}
