import AppKit

@MainActor
protocol OnlyOfficeRibbonDelegate: AnyObject {
    func ribbonNewDocument()
    func ribbonOpenDocument()

    func ribbonUndo()
    func ribbonRedo()
    func ribbonCut()
    func ribbonCopy()
    func ribbonPaste()
    func ribbonToggleFormatPainter()
    func ribbonFindReplace()

    func ribbonApplyHeadingPreset(_ index: Int)
    func ribbonChangeFontFamily(_ familyName: String?)
    func ribbonChangeFontSize(_ size: CGFloat)
    func ribbonIncreaseFontSize()
    func ribbonDecreaseFontSize()
    func ribbonChangeCase(_ index: Int)
    func ribbonToggleBold()
    func ribbonToggleItalic()
    func ribbonToggleUnderline()
    func ribbonToggleStrike()
    func ribbonToggleSuperscript()
    func ribbonToggleSubscript()
    func ribbonApplyTextColor(_ color: NSColor)
    func ribbonApplyHighlight(_ color: NSColor?)
    func ribbonClearFormatting()

    func ribbonMakeBulletList()
    func ribbonMakeNumberList()
    func ribbonMakeTodoList()
    func ribbonDecreaseIndent()
    func ribbonIncreaseIndent()
    func ribbonAlign(_ alignment: NSTextAlignment)
    func ribbonChangeLineSpacing(_ index: Int)
    func ribbonPreviewLineSpacing(_ index: Int)
    func ribbonChangeParagraphSpacing(_ index: Int)
    func ribbonPreviewParagraphSpacing(_ index: Int)
    func ribbonEndSpacingPreview()
    func ribbonToggleFormattingMarks()
    func ribbonApplyParagraphShading()

    func ribbonInsertBlankPage()
    func ribbonInsertPageBreak()
    func ribbonInsertTable(rows: Int, cols: Int)
    func ribbonInsertCustomTable()
    func ribbonAppendTableRow()
    func ribbonDeleteTableRow()
    func ribbonInsertTableColumn()
    func ribbonInsertImage()
    func ribbonResizeSelectedImage(fraction: CGFloat)
    func ribbonSetTextWrap(side: String)
    func ribbonInsertLink()
    func ribbonEditHeaderFooter()
    func ribbonInsertPageNumber()
    func ribbonInsertTextBox()
    func ribbonInsertQuoteBlock()
    func ribbonInsertCodeBlock()
    func ribbonInsertHorizontalRule()
    func ribbonInsertEquation()
    func ribbonInsertSymbol(_ symbol: String)
    func ribbonInsertDateTime()

    func ribbonSelectDrawTool(_ tool: DrawingTool)
    func ribbonClearDrawings()

    func ribbonChangePaperSize(_ index: Int)
    func ribbonToggleOrientation()
    func ribbonChangePageMargins(_ index: Int)
    func ribbonChangePaperTint(_ index: Int)
    func ribbonSetIndentCm(left: Double?, right: Double?)
    func ribbonSetParagraphSpacingCm(before: Double?, after: Double?)
    func ribbonSetWatermark()

    func ribbonInsertTOC()
    func ribbonUpdateTOC()
    func ribbonInsertFootnote()
    func ribbonInsertBookmark()
    func ribbonInsertCaption(kind: String)

    func ribbonToggleTrackChanges()
    func ribbonAcceptAllChanges()
    func ribbonInsertComment()
    func ribbonNextComment()
    func ribbonClearAllComments()

    func ribbonToggleReadOnly()
    func ribbonRedactSelection()
    func ribbonInspectSecurity()

    func ribbonShowWordCount()
    func ribbonToggleSpellCheck()

    func ribbonRunPlugin(_ manifest: CanWordPluginManifest)
    func ribbonOpenPluginsFolder()
    func ribbonRefreshPlugins()
}

@MainActor
final class OnlyOfficeRibbonView: NSView, NSMenuDelegate {
    weak var delegate: OnlyOfficeRibbonDelegate?
    private weak var titlebarSegmented: NSSegmentedControl?
    private var tabPanels = [NSView]()
    private(set) var formatPainterButton: NSButton?
    private(set) var formattingMarksButton: NSButton?
    private(set) var trackChangesButton: NSButton?
    private(set) var readOnlyButton: NSButton?
    private(set) var fontPopup: NSPopUpButton?
    private(set) var sizeCombo: NSComboBox?
    private(set) var boldButton: NSButton?
    private(set) var italicButton: NSButton?
    private(set) var underlineButton: NSButton?
    private(set) var strikeButton: NSButton?
    private(set) var textColorButton: ColorSwatchRibbonButton?
    private(set) var highlightColorButton: ColorSwatchRibbonButton?
    private var activePopover: AnyObject?
    private weak var lineSpacingMenu: NSMenu?
    private weak var paraSpacingMenu: NSMenu?
    private var imgWidthLabel: NSTextField?
    private var pluginsStack: NSStackView?
    private var leftIndentField: NSTextField?
    private var rightIndentField: NSTextField?
    private var spaceBeforeField: NSTextField?
    private var spaceAfterField: NSTextField?
    private let fontFamilies: [String]

    init(fontLabels: [String], sizeLabels: [String], delegate: OnlyOfficeRibbonDelegate) {
        self.delegate = delegate
        self.fontFamilies = fontLabels
        super.init(frame: .zero)
        self.wantsLayer = true
        self.translatesAutoresizingMaskIntoConstraints = false
        setupUI(fontLabels: fontLabels, sizeLabels: sizeLabels)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = OnlyOfficeTheme.ribbonBg(effectiveAppearance).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static let tabTitles = ["文件", "开始", "插入", "绘图", "布局", "引用", "协作", "保护", "视图", "插件"]

    func makeTitlebarTabControl() -> NSSegmentedControl {
        let seg = NSSegmentedControl(
            labels: Self.tabTitles,
            trackingMode: .selectOne,
            target: self,
            action: #selector(onTitlebarSegment(_:))
        )
        seg.segmentStyle = .texturedRounded
        seg.controlSize = .regular
        seg.font = .systemFont(ofSize: 12, weight: .medium)
        seg.selectedSegment = 1
        for i in 0..<Self.tabTitles.count {
            seg.setWidth(42, forSegment: i)
        }
        self.titlebarSegmented = seg
        return seg
    }

    private func setupUI(fontLabels: [String], sizeLabels: [String]) {
        let host = NSView()
        host.translatesAutoresizingMaskIntoConstraints = false

        let panels = [
            makeFileTab(),
            makeHomeTab(fontLabels: fontLabels, sizeLabels: sizeLabels),
            makeInsertTab(),
            makeDrawTab(),
            makeLayoutTab(),
            makeReferencesTab(),
            makeCollaborationTab(),
            makeProtectionTab(),
            makeViewTab(),
            makePluginsTab()
        ]
        tabPanels = panels
        for (idx, panel) in panels.enumerated() {
            panel.translatesAutoresizingMaskIntoConstraints = false
            panel.isHidden = idx != 1
            host.addSubview(panel)
            NSLayoutConstraint.activate([
                panel.topAnchor.constraint(equalTo: host.topAnchor),
                panel.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                panel.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                panel.trailingAnchor.constraint(equalTo: host.trailingAnchor)
            ])
        }

        let sep = NSView()
        sep.wantsLayer = true
        sep.layer?.backgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.08).cgColor
        sep.translatesAutoresizingMaskIntoConstraints = false

        addSubview(host)
        addSubview(sep)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            host.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            host.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            host.bottomAnchor.constraint(equalTo: sep.topAnchor, constant: -2),
            sep.leadingAnchor.constraint(equalTo: leadingAnchor),
            sep.trailingAnchor.constraint(equalTo: trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: bottomAnchor),
            sep.heightAnchor.constraint(equalToConstant: 1)
        ])
    }

    @objc private func onTitlebarSegment(_ sender: NSSegmentedControl) {
        selectTabIndex(sender.selectedSegment)
    }

    func selectTabIndex(_ target: Int) {
        guard target >= 0, target < tabPanels.count else { return }
        titlebarSegmented?.selectedSegment = target
        for (idx, panel) in tabPanels.enumerated() {
            panel.isHidden = idx != target
        }
        if target != 3 {
            delegate?.ribbonSelectDrawTool(.select)
        }
    }

    func setFormatPainterActive(_ active: Bool) { formatPainterButton?.state = active ? .on : .off }
    func setFormattingMarksActive(_ active: Bool) { formattingMarksButton?.state = active ? .on : .off }
    func setTrackChangesActive(_ active: Bool) { trackChangesButton?.state = active ? .on : .off }
    func setReadOnlyActive(_ active: Bool) { readOnlyButton?.state = active ? .on : .off }

    func reloadPlugins(_ plugins: [CanWordPluginManifest]) {
        guard let stack = pluginsStack else { return }
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let g1 = twoRows(
            top: [labeledBtn("刷新插件", "arrow.clockwise", #selector(onRefreshPlugins))],
            bottom: [labeledBtn("打开插件目录", "folder", #selector(onOpenPluginsFolder))]
        )
        stack.addArrangedSubview(g1)
        stack.addArrangedSubview(tallSep())
        for plugin in plugins {
            let btn = PluginButton(title: plugin.name, manifest: plugin, target: self, action: #selector(onRunPlugin(_:)))
            btn.toolTip = plugin.description ?? plugin.command
            stack.addArrangedSubview(btn)
        }
    }

    private func makeFileTab() -> NSView {
        let g1 = twoRows(
            top: [labeledBtn("新建空白文档 (⌘N)", "doc.badge.plus", #selector(onNew))],
            bottom: [labeledBtn("打开 Word / Markdown… (⌘O)", "folder", #selector(onOpen))]
        )
        let stack = NSStackView(views: [g1])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return scrollableRow(stack, height: 64)
    }

    private func makeHomeTab(fontLabels: [String], sizeLabels: [String]) -> NSView {
        let pasteBtn = labeledBtn("粘贴", "doc.on.clipboard", #selector(onPaste))
        let undoBtn = iconBtn("arrow.uturn.backward", #selector(onUndo), "撤销 (⌘Z)")
        let redoBtn = iconBtn("arrow.uturn.forward", #selector(onRedo), "重做 (⌘⇧Z)")
        let cutBtn = iconBtn("scissors", #selector(onCut), "剪切 (⌘X)")
        let copyBtn = iconBtn("doc.on.doc", #selector(onCopy), "复制 (⌘C)")
        let painterBtn = iconBtn("paintbrush", #selector(onFormatPainter), "格式刷")
        painterBtn.setButtonType(.pushOnPushOff)
        self.formatPainterButton = painterBtn
        let clipCol = twoRows(top: [pasteBtn, undoBtn, redoBtn], bottom: [cutBtn, copyBtn, painterBtn])

        let fontBtn = popup(fontLabels, #selector(onFont(_:)))
        fontBtn.translatesAutoresizingMaskIntoConstraints = false
        fontBtn.widthAnchor.constraint(equalToConstant: 148).isActive = true
        self.fontPopup = fontBtn

        let sizeBox = NSComboBox()
        sizeBox.isEditable = true
        sizeBox.completes = true
        sizeBox.controlSize = .small
        sizeBox.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        sizeBox.addItems(withObjectValues: sizeLabels)
        sizeBox.stringValue = "12"
        sizeBox.target = self
        sizeBox.action = #selector(onSizeCombo(_:))
        sizeBox.translatesAutoresizingMaskIntoConstraints = false
        sizeBox.widthAnchor.constraint(equalToConstant: 56).isActive = true
        self.sizeCombo = sizeBox

        let growBtn = textBtn("A↑", #selector(onGrow), "增大字号")
        let shrinkBtn = textBtn("A↓", #selector(onShrink), "减小字号")
        let casePopup = pullDown(["Aa", "全部大写", "全部小写", "首字母大写"], #selector(onCase(_:)))

        let boldBtn = toggleTextBtn("B", #selector(onBold), "加粗 (⌘B)", weight: .bold)
        let italicBtn = toggleTextBtn("I", #selector(onItalic), "斜体 (⌘I)", italic: true)
        let underBtn = toggleTextBtn("U", #selector(onUnderline), "下划线 (⌘U)")
        let strikeBtn = toggleTextBtn("S", #selector(onStrike), "删除线")
        self.boldButton = boldBtn
        self.italicButton = italicBtn
        self.underlineButton = underBtn
        self.strikeButton = strikeBtn

        let supBtn = textBtn("X²", #selector(onSup), "上标")
        let subBtn = textBtn("X₂", #selector(onSub), "下标")

        let hlBtn = ColorSwatchRibbonButton(
            symbolText: nil,
            sfSymbol: "highlighter",
            initialColor: NSColor.systemYellow.withAlphaComponent(0.7),
            toolTip: "文字底色 / 高亮色 (独立调色板)",
            target: self,
            action: #selector(onHighlightPopover(_:))
        )
        self.highlightColorButton = hlBtn

        let fgBtn = ColorSwatchRibbonButton(
            symbolText: "A",
            sfSymbol: nil,
            initialColor: RichMarkdownCodec.paperTextColor,
            toolTip: "文字颜色 (独立调色板)",
            target: self,
            action: #selector(onTextColorPopover(_:))
        )
        self.textColorButton = fgBtn

        let clearBtn = iconBtn("eraser", #selector(onClear), "清除格式")

        let fontCol = twoRows(
            top: [fontBtn, sizeBox, growBtn, shrinkBtn, casePopup],
            bottom: [boldBtn, italicBtn, underBtn, strikeBtn, supBtn, subBtn, hlBtn, fgBtn, clearBtn]
        )

        let bulletBtn = iconBtn("list.bullet", #selector(onBullet), "项目符号")
        let numberBtn = iconBtn("list.number", #selector(onNumber), "编号列表")
        let todoBtn = iconBtn("checklist", #selector(onTodo), "待办列表")
        let outdentBtn = iconBtn("decrease.indent", #selector(onOutdent), "减少缩进")
        let indentBtn = iconBtn("increase.indent", #selector(onIndent), "增加缩进")
        let spacingPopup = pullDown(["行距", "1.0 倍", "1.15 倍", "1.38 倍", "1.5 倍", "2.0 倍"], #selector(onSpacing(_:)))
        spacingPopup.menu?.delegate = self
        self.lineSpacingMenu = spacingPopup.menu
        let marksBtn = textBtn("¶", #selector(onFormattingMarks), "显示/隐藏编辑标记")
        marksBtn.setButtonType(.pushOnPushOff)
        self.formattingMarksButton = marksBtn

        let alignL = iconBtn("text.alignleft", #selector(onAlignL), "左对齐")
        let alignC = iconBtn("text.aligncenter", #selector(onAlignC), "居中对齐")
        let alignR = iconBtn("text.alignright", #selector(onAlignR), "右对齐")
        let alignJ = iconBtn("text.justify", #selector(onAlignJ), "两端对齐")
        let paraSpacingPopup = pullDown(["段距", "紧凑 (2pt)", "常规 (6pt)", "宽松 (12pt)", "大段距 (18pt)"], #selector(onParaSpacing(_:)))
        paraSpacingPopup.menu?.delegate = self
        self.paraSpacingMenu = paraSpacingPopup.menu
        let shadingBtn = iconBtn("rectangle.inset.filled", #selector(onShading), "段落底纹")

        let paraCol = twoRows(
            top: [bulletBtn, numberBtn, todoBtn, outdentBtn, indentBtn, spacingPopup, marksBtn],
            bottom: [alignL, alignC, alignR, alignJ, paraSpacingPopup, shadingBtn]
        )

        let styleCards = makeStyleGallery()
        let findBtn = labeledBtn("查找替换", "magnifyingglass", #selector(onFind))

        let main = NSStackView(views: [
            clipCol, tallSep(),
            fontCol, tallSep(),
            paraCol, tallSep(),
            styleCards, tallSep(),
            findBtn
        ])
        main.orientation = .horizontal
        main.spacing = 6
        main.alignment = .centerY
        return scrollableRow(main, height: 64)
    }

    private func makeInsertTab() -> NSView {
        let g1 = twoRows(
            top: [labeledBtn("空白页", "doc.badge.plus", #selector(onBlankPage))],
            bottom: [labeledBtn("分页符", "doc.text.below.ecg", #selector(onPageBreak))]
        )

        let g2 = twoRows(
            top: [labeledBtn("插入表格 ▾", "tablecells", #selector(onTableGridPopover(_:))),
                  labeledBtn("追加行", "plus.rectangle", #selector(onAppendRow))],
            bottom: [labeledBtn("插入列", "rectangle.split.2x1", #selector(onInsertCol)),
                     labeledBtn("删除行", "minus.rectangle", #selector(onDeleteRow))]
        )

        let imgSlider = NSSlider(value: 0.75, minValue: 0.15, maxValue: 1.0, target: self, action: #selector(onImgSlider(_:)))
        imgSlider.controlSize = .small
        imgSlider.translatesAutoresizingMaskIntoConstraints = false
        imgSlider.widthAnchor.constraint(equalToConstant: 82).isActive = true
        let imgVal = cmLabel("75%")
        self.imgWidthLabel = imgVal
        let wrapSeg = NSSegmentedControl(labels: ["行内", "左环绕", "右环绕"], trackingMode: .selectOne, target: self, action: #selector(onWrap(_:)))
        wrapSeg.selectedSegment = 0
        wrapSeg.controlSize = .small
        let g3 = twoRows(
            top: [labeledBtn("插入图片", "photo.badge.plus", #selector(onImage)), cmLabel("宽"), imgSlider, imgVal],
            bottom: [cmLabel("环绕"), wrapSeg]
        )

        let g4 = twoRows(
            top: [labeledBtn("超链接", "link", #selector(onLink)),
                  labeledBtn("页眉", "rectangle.topthird.inset.filled", #selector(onHeaderFooter))],
            bottom: [labeledBtn("文本框", "textbox", #selector(onTextBox)),
                     labeledBtn("页码", "number.square", #selector(onPageNumber))]
        )

        let g5 = twoRows(
            top: [labeledBtn("引用块", "text.quote", #selector(onQuote)),
                  labeledBtn("代码块", "chevron.left.forwardslash.chevron.right", #selector(onCodeBlock))],
            bottom: [labeledBtn("分割线", "minus", #selector(onHR)),
                     labeledBtn("日期星期", "calendar.badge.clock", #selector(onDate))]
        )

        let symPopup = pullDown(["符号 Ω", "→", "←", "↔", "±", "×", "÷", "≈", "≠", "≤", "≥", "∑", "∏", "∞", "°", "©", "®", "™", "§", "¶", "•"], #selector(onSymbol(_:)))
        let g6 = twoRows(
            top: [labeledBtn("公式 √x", "x.squareroot", #selector(onEquation))],
            bottom: [symPopup]
        )

        let stack = NSStackView(views: [g1, tallSep(), g2, tallSep(), g3, tallSep(), g4, tallSep(), g5, tallSep(), g6])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return scrollableRow(stack, height: 64)
    }

    private func makeDrawTab() -> NSView {
        let g1 = twoRows(
            top: [labeledBtn("选择/打字", "cursorarrow", #selector(onDrawSelect))],
            bottom: [labeledBtn("橡皮擦", "eraser", #selector(onDrawEraser))]
        )
        let penWell = NSColorWell(style: .minimal)
        penWell.color = .systemBlue
        penWell.target = self
        penWell.action = #selector(onDrawCustomColor(_:))
        penWell.toolTip = "自定义画笔颜色"
        penWell.translatesAutoresizingMaskIntoConstraints = false
        penWell.widthAnchor.constraint(equalToConstant: 26).isActive = true
        penWell.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let g2 = twoRows(
            top: [labeledBtn("绿笔", "pencil.tip", #selector(onDrawGreen)),
                  labeledBtn("红笔", "pencil.tip", #selector(onDrawRed))],
            bottom: [labeledBtn("荧光笔", "highlighter", #selector(onDrawHighlighter)), cmLabel("笔色"), penWell]
        )
        let stack = NSStackView(views: [g1, tallSep(), g2, tallSep(), labeledBtn("清空手绘", "trash", #selector(onDrawClear))])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return scrollableRow(stack, height: 64)
    }

    private func makeLayoutTab() -> NSView {
        let paperPopup = popup(["纸张: A4", "纸张: Letter", "纸张: A5", "纸张: B5"], #selector(onPaper(_:)))
        let marginPopup = popup(["页边距: 常规", "页边距: 窄", "页边距: 适中", "页边距: 宽"], #selector(onMargins(_:)))
        let orientBtn = labeledBtn("横/纵向", "rectangle.portrait.rotate", #selector(onOrient))
        let tintPopup = popup(["纸张: 纯白", "纸张: 暖黄", "纸张: 豆沙绿"], #selector(onTint(_:)))
        let g1 = twoRows(top: [paperPopup, marginPopup], bottom: [orientBtn, tintPopup])

        let leftField = cmField("0.00", #selector(onIndentCmChanged))
        let rightField = cmField("0.00", #selector(onIndentCmChanged))
        self.leftIndentField = leftField
        self.rightIndentField = rightField
        let indentCol = twoRows(top: [cmLabel("左缩进 cm"), leftField], bottom: [cmLabel("右缩进 cm"), rightField])

        let beforeField = cmField("0.00", #selector(onSpacingCmChanged))
        let afterField = cmField("0.21", #selector(onSpacingCmChanged))
        self.spaceBeforeField = beforeField
        self.spaceAfterField = afterField
        let spacingCol = twoRows(top: [cmLabel("段前 cm"), beforeField], bottom: [cmLabel("段后 cm"), afterField])

        let g3 = twoRows(top: [labeledBtn("页面水印", "drop", #selector(onWatermark))], bottom: [])
        let stack = NSStackView(views: [g1, tallSep(), indentCol, spacingCol, tallSep(), g3])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return scrollableRow(stack, height: 64)
    }

    private func makeReferencesTab() -> NSView {
        let g1 = twoRows(
            top: [labeledBtn("插入目录", "list.bullet.indent", #selector(onTOC))],
            bottom: [labeledBtn("更新目录", "arrow.triangle.2.circlepath", #selector(onUpdateTOC))]
        )
        let g2 = twoRows(
            top: [labeledBtn("插入脚注", "note.text", #selector(onFootnote))],
            bottom: [labeledBtn("插入书签", "bookmark", #selector(onBookmark))]
        )
        let g3 = twoRows(
            top: [labeledBtn("图题注", "photo.on.rectangle", #selector(onCaptionFig))],
            bottom: [labeledBtn("表题注", "tablecells", #selector(onCaptionTbl))]
        )
        let stack = NSStackView(views: [g1, tallSep(), g2, tallSep(), g3])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return scrollableRow(stack, height: 64)
    }

    private func makeCollaborationTab() -> NSView {
        let trackBtn = labeledBtn("修订模式", "pencil.and.outline", #selector(onTrackChanges))
        trackBtn.setButtonType(.pushOnPushOff)
        self.trackChangesButton = trackBtn
        let g1 = twoRows(
            top: [trackBtn],
            bottom: [labeledBtn("接受所有修订", "checkmark.circle", #selector(onAcceptChanges))]
        )
        let g2 = twoRows(
            top: [labeledBtn("添加批注", "text.bubble", #selector(onComment)),
                  labeledBtn("定位下条批注", "arrow.down.circle", #selector(onNextComment))],
            bottom: [labeledBtn("清除批注标记", "trash", #selector(onClearComments))]
        )
        let stack = NSStackView(views: [g1, tallSep(), g2])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return scrollableRow(stack, height: 64)
    }

    private func makeProtectionTab() -> NSView {
        let readOnlyBtn = labeledBtn("只读锁定", "lock", #selector(onReadOnly))
        readOnlyBtn.setButtonType(.pushOnPushOff)
        self.readOnlyButton = readOnlyBtn
        let g1 = twoRows(
            top: [readOnlyBtn, labeledBtn("选区脱敏 (████)", "eye.slash", #selector(onRedact))],
            bottom: [labeledBtn("文档安全检查", "checkmark.shield", #selector(onInspectSecurity))]
        )
        let stack = NSStackView(views: [g1])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return scrollableRow(stack, height: 64)
    }

    private func makeViewTab() -> NSView {
        let g1 = twoRows(
            top: [labeledBtn("字数与 Rust 内核统计", "character.cursor.ibeam", #selector(onWordCount))],
            bottom: [labeledBtn("拼写检查开关", "textformat.abc.dottedunderline", #selector(onSpellCheck))]
        )
        let stack = NSStackView(views: [g1])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        return scrollableRow(stack, height: 64)
    }

    private func makePluginsTab() -> NSView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        self.pluginsStack = stack
        reloadPlugins(PluginManager.shared.loadManifests())
        return scrollableRow(stack, height: 64)
    }

    private func makeStyleGallery() -> NSView {
        let items: [(title: String, tag: Int, font: NSFont)] = [
            ("正文", 0, .systemFont(ofSize: 12.5, weight: .regular)),
            ("无间距", 5, .systemFont(ofSize: 12, weight: .regular)),
            ("标题 1", 1, .systemFont(ofSize: 15, weight: .bold)),
            ("标题 2", 2, .systemFont(ofSize: 13.5, weight: .semibold)),
            ("标题 3", 3, .systemFont(ofSize: 12.5, weight: .semibold)),
            ("引用", 4, NSFontManager.shared.convert(.systemFont(ofSize: 12), toHaveTrait: .italicFontMask))
        ]
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 4
        for item in items {
            let card = StyleCardButton(title: item.title, target: self, action: #selector(onStyleCard(_:)))
            card.tag = item.tag
            card.font = item.font
            card.bezelStyle = .shadowlessSquare
            card.isBordered = false
            card.wantsLayer = true
            card.translatesAutoresizingMaskIntoConstraints = false
            card.widthAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
            card.heightAnchor.constraint(equalToConstant: 44).isActive = true
            stack.addArrangedSubview(card)
        }
        return stack
    }

    private func twoRows(top: [NSView], bottom: [NSView]) -> NSView {
        let r1 = NSStackView(views: top)
        r1.orientation = .horizontal
        r1.spacing = 4
        r1.alignment = .centerY
        let r2 = NSStackView(views: bottom)
        r2.orientation = .horizontal
        r2.spacing = 4
        r2.alignment = .centerY
        let col = NSStackView(views: bottom.isEmpty ? [r1] : [r1, r2])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 4
        return col
    }

    private func scrollableRow(_ stack: NSStackView, height: CGFloat) -> NSView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        stack.translatesAutoresizingMaskIntoConstraints = false
        let clip = NSView()
        clip.translatesAutoresizingMaskIntoConstraints = false
        clip.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: clip.centerYAnchor),
            clip.heightAnchor.constraint(equalToConstant: height)
        ])
        scroll.documentView = clip
        return scroll
    }

    private func cmLabel(_ text: String) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = .systemFont(ofSize: 10.5)
        lbl.textColor = .secondaryLabelColor
        return lbl
    }

    private func cmField(_ initial: String, _ action: Selector) -> NSTextField {
        let field = NSTextField(string: initial)
        field.controlSize = .small
        field.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        field.target = self
        field.action = action
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 52).isActive = true
        return field
    }

    private func iconBtn(_ symbol: String, _ action: Selector, _ tip: String) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage()
        let btn = NSButton(image: img, target: self, action: action)
        btn.bezelStyle = .accessoryBarAction
        btn.controlSize = .small
        btn.toolTip = tip
        return btn
    }

    private func toggleTextBtn(_ title: String, _ action: Selector, _ tip: String,
                               weight: NSFont.Weight = .regular, italic: Bool = false) -> NSButton {
        let btn = textBtn(title, action, tip, weight: weight, italic: italic)
        btn.setButtonType(.pushOnPushOff)
        return btn
    }

    private func textBtn(_ title: String, _ action: Selector, _ tip: String,
                         weight: NSFont.Weight = .regular, italic: Bool = false) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        var font = NSFont.systemFont(ofSize: 11.5, weight: weight)
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        btn.font = font
        btn.bezelStyle = .accessoryBarAction
        btn.controlSize = .small
        btn.toolTip = tip
        return btn
    }

    private func labeledBtn(_ title: String, _ symbol: String, _ action: Selector) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage()
        let btn = NSButton(title: title, image: img, target: self, action: action)
        btn.bezelStyle = .accessoryBarAction
        btn.controlSize = .small
        btn.imagePosition = .imageLeading
        return btn
    }

    private func popup(_ items: [String], _ action: Selector) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.addItems(withTitles: items)
        p.controlSize = .small
        p.target = self
        p.action = action
        return p
    }

    private func pullDown(_ items: [String], _ action: Selector) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: true)
        p.addItems(withTitles: items)
        p.controlSize = .small
        p.target = self
        p.action = action
        return p
    }

    private func tallSep() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 1).isActive = true
        box.heightAnchor.constraint(equalToConstant: 48).isActive = true
        return box
    }

    @objc private func onNew() { delegate?.ribbonNewDocument() }
    @objc private func onOpen() { delegate?.ribbonOpenDocument() }
    @objc private func onUndo() { delegate?.ribbonUndo() }
    @objc private func onRedo() { delegate?.ribbonRedo() }
    @objc private func onCut() { delegate?.ribbonCut() }
    @objc private func onCopy() { delegate?.ribbonCopy() }
    @objc private func onPaste() { delegate?.ribbonPaste() }
    @objc private func onFormatPainter() { delegate?.ribbonToggleFormatPainter() }
    @objc private func onFind() { delegate?.ribbonFindReplace() }

    @objc private func onStyleCard(_ s: NSButton) { delegate?.ribbonApplyHeadingPreset(s.tag) }
    @objc private func onFont(_ s: NSPopUpButton) {
        let idx = s.indexOfSelectedItem
        delegate?.ribbonChangeFontFamily(idx > 0 && idx < fontFamilies.count ? fontFamilies[idx] : nil)
    }
    @objc private func onSizeCombo(_ s: NSComboBox) {
        if let val = Double(s.stringValue.trimmingCharacters(in: .whitespaces)), val >= 6, val <= 144 {
            delegate?.ribbonChangeFontSize(CGFloat(val))
        }
    }
    @objc private func onGrow() { delegate?.ribbonIncreaseFontSize() }
    @objc private func onShrink() { delegate?.ribbonDecreaseFontSize() }
    @objc private func onCase(_ s: NSPopUpButton) { delegate?.ribbonChangeCase(s.indexOfSelectedItem) }
    @objc private func onBold() { delegate?.ribbonToggleBold() }
    @objc private func onItalic() { delegate?.ribbonToggleItalic() }
    @objc private func onUnderline() { delegate?.ribbonToggleUnderline() }
    @objc private func onStrike() { delegate?.ribbonToggleStrike() }
    @objc private func onSup() { delegate?.ribbonToggleSuperscript() }
    @objc private func onSub() { delegate?.ribbonToggleSubscript() }
    @objc private func onTextColorPopover(_ sender: ColorSwatchRibbonButton) {
        let pop = ColorPalettePopover(title: "文字颜色", allowsClear: false) { [weak self, weak sender] picked in
            let finalColor = picked ?? RichMarkdownCodec.paperTextColor
            sender?.indicatorColor = finalColor
            self?.delegate?.ribbonApplyTextColor(finalColor)
        }
        activePopover = pop
        pop.show(relativeTo: sender)
    }

    @objc private func onHighlightPopover(_ sender: ColorSwatchRibbonButton) {
        let pop = ColorPalettePopover(title: "文字底色（高亮）", allowsClear: true) { [weak self, weak sender] picked in
            if let picked {
                let base = picked.usingColorSpace(.sRGB) ?? picked
                let translucent = base.alphaComponent > 0.6 ? base.withAlphaComponent(0.38) : base
                sender?.indicatorColor = base.withAlphaComponent(0.85)
                self?.delegate?.ribbonApplyHighlight(translucent)
            } else {
                sender?.indicatorColor = .clear
                self?.delegate?.ribbonApplyHighlight(nil)
            }
        }
        activePopover = pop
        pop.show(relativeTo: sender)
    }
    @objc private func onClear() { delegate?.ribbonClearFormatting() }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard let item else { return }
        let idx = menu.index(of: item)
        guard idx >= 1 else { return }
        if menu === lineSpacingMenu {
            delegate?.ribbonPreviewLineSpacing(idx)
        } else if menu === paraSpacingMenu {
            delegate?.ribbonPreviewParagraphSpacing(idx)
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === lineSpacingMenu || menu === paraSpacingMenu {
            delegate?.ribbonEndSpacingPreview()
        }
    }

    @objc private func onBullet() { delegate?.ribbonMakeBulletList() }
    @objc private func onNumber() { delegate?.ribbonMakeNumberList() }
    @objc private func onTodo() { delegate?.ribbonMakeTodoList() }
    @objc private func onOutdent() { delegate?.ribbonDecreaseIndent() }
    @objc private func onIndent() { delegate?.ribbonIncreaseIndent() }
    @objc private func onAlignL() { delegate?.ribbonAlign(.left) }
    @objc private func onAlignC() { delegate?.ribbonAlign(.center) }
    @objc private func onAlignR() { delegate?.ribbonAlign(.right) }
    @objc private func onAlignJ() { delegate?.ribbonAlign(.justified) }
    @objc private func onSpacing(_ s: NSPopUpButton) { delegate?.ribbonChangeLineSpacing(s.indexOfSelectedItem) }
    @objc private func onParaSpacing(_ s: NSPopUpButton) { delegate?.ribbonChangeParagraphSpacing(s.indexOfSelectedItem) }
    @objc private func onFormattingMarks() { delegate?.ribbonToggleFormattingMarks() }
    @objc private func onShading() { delegate?.ribbonApplyParagraphShading() }

    @objc private func onBlankPage() { delegate?.ribbonInsertBlankPage() }
    @objc private func onPageBreak() { delegate?.ribbonInsertPageBreak() }
    @objc private func onTableGridPopover(_ sender: NSButton) {
        let pop = TableGridPopover(onPick: { [weak self] rows, cols in
            self?.delegate?.ribbonInsertTable(rows: rows, cols: cols)
        }, onCustom: { [weak self] in
            self?.delegate?.ribbonInsertCustomTable()
        })
        activePopover = pop
        pop.show(relativeTo: sender)
    }
    @objc private func onAppendRow() { delegate?.ribbonAppendTableRow() }
    @objc private func onDeleteRow() { delegate?.ribbonDeleteTableRow() }
    @objc private func onInsertCol() { delegate?.ribbonInsertTableColumn() }
    @objc private func onImage() { delegate?.ribbonInsertImage() }
    @objc private func onImgSlider(_ s: NSSlider) {
        let f = CGFloat(s.doubleValue)
        imgWidthLabel?.stringValue = "\(Int((f * 100).rounded()))%"
        delegate?.ribbonResizeSelectedImage(fraction: f)
    }
    @objc private func onWrap(_ s: NSSegmentedControl) {
        let sides = ["inline", "left", "right"]
        if s.selectedSegment >= 0 && s.selectedSegment < sides.count {
            delegate?.ribbonSetTextWrap(side: sides[s.selectedSegment])
        }
    }
    @objc private func onLink() { delegate?.ribbonInsertLink() }
    @objc private func onHeaderFooter() { delegate?.ribbonEditHeaderFooter() }
    @objc private func onPageNumber() { delegate?.ribbonInsertPageNumber() }
    @objc private func onTextBox() { delegate?.ribbonInsertTextBox() }
    @objc private func onQuote() { delegate?.ribbonInsertQuoteBlock() }
    @objc private func onCodeBlock() { delegate?.ribbonInsertCodeBlock() }
    @objc private func onHR() { delegate?.ribbonInsertHorizontalRule() }
    @objc private func onEquation() { delegate?.ribbonInsertEquation() }
    @objc private func onSymbol(_ s: NSPopUpButton) {
        if s.indexOfSelectedItem > 0, let title = s.selectedItem?.title {
            delegate?.ribbonInsertSymbol(title)
        }
    }
    @objc private func onDate() { delegate?.ribbonInsertDateTime() }

    @objc private func onDrawSelect() { delegate?.ribbonSelectDrawTool(.select) }
    @objc private func onDrawGreen() { delegate?.ribbonSelectDrawTool(.pen(color: .systemGreen, width: 2.5, alpha: 1.0)) }
    @objc private func onDrawRed() { delegate?.ribbonSelectDrawTool(.pen(color: .systemRed, width: 2.5, alpha: 1.0)) }
    @objc private func onDrawHighlighter() { delegate?.ribbonSelectDrawTool(.pen(color: .systemYellow, width: 14, alpha: 0.38)) }
    @objc private func onDrawCustomColor(_ w: NSColorWell) { delegate?.ribbonSelectDrawTool(.pen(color: w.color, width: 2.5, alpha: 1.0)) }
    @objc private func onDrawEraser() { delegate?.ribbonSelectDrawTool(.eraser) }
    @objc private func onDrawClear() { delegate?.ribbonClearDrawings() }

    @objc private func onPaper(_ s: NSPopUpButton) { delegate?.ribbonChangePaperSize(s.indexOfSelectedItem) }
    @objc private func onOrient() { delegate?.ribbonToggleOrientation() }
    @objc private func onMargins(_ s: NSPopUpButton) { delegate?.ribbonChangePageMargins(s.indexOfSelectedItem) }
    @objc private func onTint(_ s: NSPopUpButton) { delegate?.ribbonChangePaperTint(s.indexOfSelectedItem) }
    @objc private func onIndentCmChanged() {
        delegate?.ribbonSetIndentCm(left: Double(leftIndentField?.stringValue ?? ""), right: Double(rightIndentField?.stringValue ?? ""))
    }
    @objc private func onSpacingCmChanged() {
        delegate?.ribbonSetParagraphSpacingCm(before: Double(spaceBeforeField?.stringValue ?? ""), after: Double(spaceAfterField?.stringValue ?? ""))
    }
    @objc private func onWatermark() { delegate?.ribbonSetWatermark() }

    @objc private func onTOC() { delegate?.ribbonInsertTOC() }
    @objc private func onUpdateTOC() { delegate?.ribbonUpdateTOC() }
    @objc private func onFootnote() { delegate?.ribbonInsertFootnote() }
    @objc private func onBookmark() { delegate?.ribbonInsertBookmark() }
    @objc private func onCaptionFig() { delegate?.ribbonInsertCaption(kind: "图") }
    @objc private func onCaptionTbl() { delegate?.ribbonInsertCaption(kind: "表") }

    @objc private func onTrackChanges() { delegate?.ribbonToggleTrackChanges() }
    @objc private func onAcceptChanges() { delegate?.ribbonAcceptAllChanges() }
    @objc private func onComment() { delegate?.ribbonInsertComment() }
    @objc private func onNextComment() { delegate?.ribbonNextComment() }
    @objc private func onClearComments() { delegate?.ribbonClearAllComments() }

    @objc private func onReadOnly() { delegate?.ribbonToggleReadOnly() }
    @objc private func onRedact() { delegate?.ribbonRedactSelection() }
    @objc private func onInspectSecurity() { delegate?.ribbonInspectSecurity() }

    @objc private func onWordCount() { delegate?.ribbonShowWordCount() }
    @objc private func onSpellCheck() { delegate?.ribbonToggleSpellCheck() }

    @objc private func onRefreshPlugins() { delegate?.ribbonRefreshPlugins() }
    @objc private func onOpenPluginsFolder() { delegate?.ribbonOpenPluginsFolder() }
    @objc private func onRunPlugin(_ s: PluginButton) { delegate?.ribbonRunPlugin(s.manifest) }
}

@MainActor
private final class PluginButton: NSButton {
    let manifest: CanWordPluginManifest

    init(title: String, manifest: CanWordPluginManifest, target: AnyObject?, action: Selector?) {
        self.manifest = manifest
        super.init(frame: .zero)
        self.title = title
        self.image = NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: title)
        self.imagePosition = .imageLeading
        self.bezelStyle = .accessoryBarAction
        self.controlSize = .small
        self.target = target
        self.action = action
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
