import AppKit

/// Sleek Word/OnlyOffice-style color button with a live color indicator bar underneath.
@MainActor
final class ColorSwatchRibbonButton: NSButton {
    var indicatorColor: NSColor {
        didSet { needsDisplay = true }
    }
    private let symbolText: String?
    private let sfSymbol: String?

    init(symbolText: String?, sfSymbol: String?, initialColor: NSColor, toolTip: String, target: AnyObject?, action: Selector?) {
        self.symbolText = symbolText
        self.sfSymbol = sfSymbol
        self.indicatorColor = initialColor
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 22))
        self.title = ""
        self.bezelStyle = .accessoryBarAction
        self.controlSize = .small
        self.toolTip = toolTip
        self.target = target
        self.action = action
        self.translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 32).isActive = true
        heightAnchor.constraint(equalToConstant: 21).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let b = bounds
        let textColor = NSColor.labelColor
        if let sym = symbolText {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .bold),
                .foregroundColor: textColor
            ]
            let sz = (sym as NSString).size(withAttributes: attrs)
            let pt = NSPoint(x: (b.width - sz.width) / 2 - 2.5, y: 1.5)
            (sym as NSString).draw(at: pt, withAttributes: attrs)
        } else if let name = sfSymbol,
                  let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
                .applying(.init(paletteColors: [textColor]))
            let tinted = img.withSymbolConfiguration(cfg) ?? img
            let rect = NSRect(x: (b.width - 12) / 2 - 2.5, y: 2.5, width: 12, height: 12)
            tinted.draw(in: rect)
        }
        // Small dropdown indicator on right
        let chevAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 7.5, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        ("▾" as NSString).draw(at: NSPoint(x: b.width - 9, y: 4), withAttributes: chevAttrs)

        // Color indicator bar along bottom (NSButton is flipped: larger y = bottom)
        let barRect = NSRect(x: 4.5, y: b.height - 5.5, width: b.width - 9, height: 3.5)
        let path = NSBezierPath(roundedRect: barRect, xRadius: 1.5, yRadius: 1.5)
        indicatorColor.setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }
}

/// Interactive 10x5 Office swatch palette + clear + dedicated RGB picker popover.
@MainActor
final class ColorPalettePopover: NSObject {
    private static let paletteHex: [[UInt32]] = [
        [0x111111, 0x333333, 0x666666, 0x999999, 0xCCCCCC, 0xE6E6E6, 0xF5F5F5, 0xFFFFFF, 0x1F4E79, 0x2E75B6],
        [0xC00000, 0xFF0000, 0xFFC000, 0xFFFF00, 0x92D050, 0x00B050, 0x00B0F0, 0x0070C0, 0x002060, 0x7030A0],
        [0xF2DCDB, 0xFCE4D6, 0xFFF2CC, 0xE2EFDA, 0xD9E1F2, 0xEDEDED, 0xDDEBF7, 0xE4DFEC, 0xFCE4EC, 0xE0F7FA],
        [0xE6B8B7, 0xF4B084, 0xFFD966, 0xA9D08E, 0x8EA9DB, 0xBFBFBF, 0x9BC2E6, 0xB4A7D6, 0xF48FB1, 0x80DEEA],
        [0x963634, 0xC65911, 0xBF8F00, 0x548235, 0x305496, 0x7F7F7F, 0x2F5597, 0x5B2C6F, 0xAD1457, 0x00838F]
    ]

    private let popover = NSPopover()
    private let onSelect: (NSColor?) -> Void
    private let allowsClear: Bool
    private let titleText: String

    init(title: String, allowsClear: Bool, onSelect: @escaping (NSColor?) -> Void) {
        self.titleText = title
        self.allowsClear = allowsClear
        self.onSelect = onSelect
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = buildController()
    }

    func show(relativeTo anchor: NSView) {
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    private func buildController() -> NSViewController {
        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 244, height: 192))

        let title = NSTextField(labelWithString: titleText)
        title.font = .systemFont(ofSize: 11.5, weight: .semibold)
        title.textColor = .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        let grid = NSStackView()
        grid.orientation = .vertical
        grid.spacing = 4
        grid.alignment = .leading
        grid.translatesAutoresizingMaskIntoConstraints = false

        for row in Self.paletteHex {
            let rowStack = NSStackView()
            rowStack.orientation = .horizontal
            rowStack.spacing = 4
            for hex in row {
                let color = colorFromHex(hex)
                let btn = SwatchCellButton(color: color) { [weak self] picked in
                    self?.popover.performClose(nil)
                    self?.onSelect(picked)
                }
                rowStack.addArrangedSubview(btn)
            }
            grid.addArrangedSubview(rowStack)
        }

        let clearTitle = allowsClear ? "清除底色" : "默认黑色"
        let clearBtn = NSButton(title: clearTitle, target: self, action: #selector(onClear))
        clearBtn.bezelStyle = .rounded
        clearBtn.controlSize = .small

        let customBtn = NSButton(title: "自定义 RGB…", target: self, action: #selector(onCustomRGB))
        customBtn.bezelStyle = .rounded
        customBtn.controlSize = .small

        let footer = NSStackView(views: [clearBtn, NSView(), customBtn])
        footer.orientation = .horizontal
        footer.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(title)
        root.addSubview(grid)
        root.addSubview(footer)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            grid.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            footer.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 10),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])
        vc.view = root
        return vc
    }

    @objc private func onClear() {
        popover.performClose(nil)
        onSelect(nil)
    }

    @objc private func onCustomRGB() {
        popover.performClose(nil)
        let panel = NSColorPanel.shared
        panel.showsAlpha = allowsClear
        panel.setTarget(self)
        panel.setAction(#selector(onColorPanelChanged(_:)))
        panel.orderFront(nil)
    }

    @objc private func onColorPanelChanged(_ panel: NSColorPanel) {
        onSelect(panel.color)
    }

    private func colorFromHex(_ hex: UInt32) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }
}

@MainActor
private final class SwatchCellButton: NSButton {
    private let swatchColor: NSColor
    private let onPick: (NSColor) -> Void

    init(color: NSColor, onPick: @escaping (NSColor) -> Void) {
        self.swatchColor = color
        self.onPick = onPick
        super.init(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        self.title = ""
        self.isBordered = false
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

    @objc private func clicked() { onPick(swatchColor) }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        swatchColor.setFill()
        path.fill()
        NSColor.separatorColor.withAlphaComponent(0.7).setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }
}

/// Interactive 8x8 visual table dimension selector popover.
@MainActor
final class TableGridPopover: NSObject {
    private let popover = NSPopover()
    private let onPick: (Int, Int) -> Void
    private let onCustom: () -> Void
    private let label = NSTextField(labelWithString: "悬停选择表格维度")

    init(onPick: @escaping (Int, Int) -> Void, onCustom: @escaping () -> Void) {
        self.onPick = onPick
        self.onCustom = onCustom
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = buildController()
    }

    func show(relativeTo anchor: NSView) {
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    private func buildController() -> NSViewController {
        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 204, height: 234))

        label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let canvas = TableGridCanvasView(rows: 8, cols: 8, onHover: { [weak self] r, c in
            self?.label.stringValue = r > 0 && c > 0 ? "插入 \(r) × \(c) 表格" : "悬停选择表格维度"
        }, onClick: { [weak self] r, c in
            self?.popover.performClose(nil)
            self?.onPick(r, c)
        })
        canvas.translatesAutoresizingMaskIntoConstraints = false

        let customBtn = NSButton(title: "自定义行列数…", target: self, action: #selector(onCustomClick))
        customBtn.bezelStyle = .rounded
        customBtn.controlSize = .small
        customBtn.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(label)
        root.addSubview(canvas)
        root.addSubview(customBtn)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            canvas.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8),
            canvas.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            canvas.widthAnchor.constraint(equalToConstant: 180),
            canvas.heightAnchor.constraint(equalToConstant: 162),
            customBtn.topAnchor.constraint(equalTo: canvas.bottomAnchor, constant: 8),
            customBtn.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            customBtn.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            customBtn.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])
        vc.view = root
        return vc
    }

    @objc private func onCustomClick() {
        popover.performClose(nil)
        onCustom()
    }
}

@MainActor
private final class TableGridCanvasView: NSView {
    private let rows: Int
    private let cols: Int
    private var hoverRow = 0
    private var hoverCol = 0
    private let onHover: (Int, Int) -> Void
    private let onClick: (Int, Int) -> Void

    override var isFlipped: Bool { true }

    init(rows: Int, cols: Int, onHover: @escaping (Int, Int) -> Void, onClick: @escaping (Int, Int) -> Void) {
        self.rows = rows
        self.cols = cols
        self.onHover = onHover
        self.onClick = onClick
        super.init(frame: .zero)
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
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let cellW = bounds.width / CGFloat(cols)
        let cellH = bounds.height / CGFloat(rows)
        let c = max(1, min(cols, Int(pt.x / cellW) + 1))
        let r = max(1, min(rows, Int(pt.y / cellH) + 1))
        if r != hoverRow || c != hoverCol {
            hoverRow = r
            hoverCol = c
            onHover(r, c)
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverRow = 0
        hoverCol = 0
        onHover(0, 0)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if hoverRow > 0 && hoverCol > 0 {
            onClick(hoverRow, hoverCol)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let cellW = bounds.width / CGFloat(cols)
        let cellH = bounds.height / CGFloat(rows)
        for r in 0..<rows {
            for c in 0..<cols {
                let rect = NSRect(x: CGFloat(c) * cellW + 1.5, y: CGFloat(r) * cellH + 1.5, width: cellW - 3, height: cellH - 3)
                let path = NSBezierPath(roundedRect: rect, xRadius: 2.5, yRadius: 2.5)
                let active = (r + 1) <= hoverRow && (c + 1) <= hoverCol
                if active {
                    NSColor.controlAccentColor.withAlphaComponent(0.28).setFill()
                    path.fill()
                    NSColor.controlAccentColor.setStroke()
                } else {
                    NSColor.controlBackgroundColor.withAlphaComponent(0.6).setFill()
                    path.fill()
                    NSColor.separatorColor.setStroke()
                }
                path.lineWidth = active ? 1.2 : 0.8
                path.stroke()
            }
        }
    }
}

/// Sleek anchored Export Popover replacing modal NSAlert.
@MainActor
final class ExportPopover: NSObject {
    private let popover = NSPopover()
    private let onChoose: (ExportFormatChoice) -> Void

    init(onChoose: @escaping (ExportFormatChoice) -> Void) {
        self.onChoose = onChoose
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = buildController()
    }

    func show(relativeTo anchor: NSView) {
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    private func buildController() -> NSViewController {
        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 296, height: 212))

        let title = NSTextField(labelWithString: "导出文档")
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = .labelColor
        title.translatesAutoresizingMaskIntoConstraints = false

        let cardDocx = ExportCardButton(
            icon: "doc.richtext",
            title: "Word 文档 (.docx)",
            subtitle: "Rust 进程内直出 · 保留字体、颜色、段落与图片"
        ) { [weak self] in
            self?.popover.performClose(nil)
            self?.onChoose(.docx)
        }
        let cardPDF = ExportCardButton(
            icon: "doc.viewfinder",
            title: "多页排版 PDF (.pdf)",
            subtitle: "按当前 A4 分页 1:1 矢量输出（含页眉页脚与手绘）"
        ) { [weak self] in
            self?.popover.performClose(nil)
            self?.onChoose(.pdf)
        }
        let cardMD = ExportCardButton(
            icon: "doc.plaintext",
            title: "原生 Markdown (.md)",
            subtitle: "输出 CAN WORD 纯文本源码"
        ) { [weak self] in
            self?.popover.performClose(nil)
            self?.onChoose(.markdown)
        }

        let stack = NSStackView(views: [cardDocx, cardPDF, cardMD])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(title)
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            stack.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12)
        ])
        vc.view = root
        return vc
    }
}

@MainActor
private final class ExportCardButton: NSView {
    private let onClick: () -> Void
    private var isHovered = false

    init(icon: String, title: String, subtitle: String, onClick: @escaping () -> Void) {
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 50).isActive = true
        widthAnchor.constraint(equalToConstant: 272).isActive = true

        let imgView = NSImageView()
        imgView.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        imgView.contentTintColor = .controlAccentColor
        imgView.translatesAutoresizingMaskIntoConstraints = false
        imgView.widthAnchor.constraint(equalToConstant: 22).isActive = true
        imgView.heightAnchor.constraint(equalToConstant: 22).isActive = true

        let titleLbl = NSTextField(labelWithString: title)
        titleLbl.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLbl.textColor = .labelColor

        let subLbl = NSTextField(labelWithString: subtitle)
        subLbl.font = .systemFont(ofSize: 10.5)
        subLbl.textColor = .secondaryLabelColor
        subLbl.lineBreakMode = .byTruncatingTail

        let textCol = NSStackView(views: [titleLbl, subLbl])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 2
        textCol.translatesAutoresizingMaskIntoConstraints = false

        addSubview(imgView)
        addSubview(textCol)
        NSLayoutConstraint.activate([
            imgView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            imgView.centerYAnchor.constraint(equalTo: centerYAnchor),
            textCol.leadingAnchor.constraint(equalTo: imgView.trailingAnchor, constant: 10),
            textCol.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textCol.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        if isHovered {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
        } else {
            layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.35).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.6).cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }
}

/// Instant Document Switcher Popover anchored to the top-left document title pill.
@MainActor
final class DocumentSwitcherPopover: NSObject {
    private let popover = NSPopover()
    private let openDocs: [SidebarOpenDocItem]
    private let recentURLs: [URL]
    private let onSwitch: (NSDocument) -> Void
    private let onClose: (NSDocument) -> Void
    private let onOpenURL: (URL) -> Void
    private let onNew: () -> Void
    private let onOpenPanel: () -> Void

    init(openDocs: [SidebarOpenDocItem],
         recentURLs: [URL],
         onSwitch: @escaping (NSDocument) -> Void,
         onClose: @escaping (NSDocument) -> Void,
         onOpenURL: @escaping (URL) -> Void,
         onNew: @escaping () -> Void,
         onOpenPanel: @escaping () -> Void) {
        self.openDocs = openDocs
        self.recentURLs = recentURLs
        self.onSwitch = onSwitch
        self.onClose = onClose
        self.onOpenURL = onOpenURL
        self.onNew = onNew
        self.onOpenPanel = onOpenPanel
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = buildController()
    }

    func show(relativeTo anchor: NSView) {
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    private func buildController() -> NSViewController {
        let vc = NSViewController()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        let header = NSTextField(labelWithString: "已打开文档")
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        stack.addArrangedSubview(header)

        for item in openDocs {
            let title = (item.isCurrent ? "✓ " : "   ") + (item.isEdited ? "• " : "") + item.title
            let btn = SwitcherRowButton(title: title, isCurrent: item.isCurrent, width: 226) { [weak self] in
                self?.popover.performClose(nil)
                if let doc = item.document { self?.onSwitch(doc) }
            }
            let closeBtn = DocCloseActionButton(document: item.document) { [weak self] doc in
                self?.popover.performClose(nil)
                self?.onClose(doc)
            }
            let row = NSStackView(views: [btn, closeBtn])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 4
            stack.addArrangedSubview(row)
        }

        if !recentURLs.isEmpty {
            let sep = NSBox()
            sep.boxType = .separator
            sep.translatesAutoresizingMaskIntoConstraints = false
            sep.widthAnchor.constraint(equalToConstant: 248).isActive = true
            stack.addArrangedSubview(sep)

            let recentHdr = NSTextField(labelWithString: "最近文件")
            recentHdr.font = .systemFont(ofSize: 11, weight: .semibold)
            recentHdr.textColor = .secondaryLabelColor
            stack.addArrangedSubview(recentHdr)

            for url in recentURLs.prefix(5) {
                let row = SwitcherRowButton(title: "   " + url.lastPathComponent, isCurrent: false) { [weak self] in
                    self?.popover.performClose(nil)
                    self?.onOpenURL(url)
                }
                stack.addArrangedSubview(row)
            }
        }

        let bottomSep = NSBox()
        bottomSep.boxType = .separator
        bottomSep.translatesAutoresizingMaskIntoConstraints = false
        bottomSep.widthAnchor.constraint(equalToConstant: 248).isActive = true
        stack.addArrangedSubview(bottomSep)

        let newBtn = NSButton(title: "新建文档 (⌘N)", target: self, action: #selector(onNewClick))
        newBtn.bezelStyle = .rounded
        newBtn.controlSize = .small
        let openBtn = NSButton(title: "打开文件… (⌘O)", target: self, action: #selector(onOpenClick))
        openBtn.bezelStyle = .rounded
        openBtn.controlSize = .small
        let actions = NSStackView(views: [newBtn, NSView(), openBtn])
        actions.orientation = .horizontal
        actions.translatesAutoresizingMaskIntoConstraints = false
        actions.widthAnchor.constraint(equalToConstant: 248).isActive = true
        stack.addArrangedSubview(actions)

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10)
        ])
        vc.view = root
        return vc
    }

    @objc private func onNewClick() {
        popover.performClose(nil)
        onNew()
    }

    @objc private func onOpenClick() {
        popover.performClose(nil)
        onOpenPanel()
    }
}

@MainActor
private final class SwitcherRowButton: NSButton {
    private let onPick: () -> Void

    init(title: String, isCurrent: Bool, width: CGFloat = 248, onPick: @escaping () -> Void) {
        self.onPick = onPick
        super.init(frame: .zero)
        self.title = title
        self.alignment = .left
        self.bezelStyle = .accessoryBarAction
        self.controlSize = .regular
        self.font = .systemFont(ofSize: 12, weight: isCurrent ? .semibold : .regular)
        self.target = self
        self.action = #selector(clicked)
        self.translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: 26).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func clicked() { onPick() }
}
