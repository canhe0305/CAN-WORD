import AppKit
import CoreGraphics

struct A4PageMetrics: Equatable {
    /// Word 100% zoom maps 72pt typographic coordinates onto 96dpi screen pixels (1.3333x).
    static let displayScale: CGFloat = 96.0 / 72.0

    var width: CGFloat = 595.28    // 210mm A4 @ 72pt (exact Word/PDF coordinate space)
    var height: CGFloat = 841.89   // 297mm A4 @ 72pt
    var marginH: CGFloat = 72      // 25.4mm (1 inch)
    var marginV: CGFloat = 72      // 25.4mm (1 inch)
    var landscape: Bool = false

    var effectiveWidth: CGFloat { landscape ? height : width }
    var effectiveHeight: CGFloat { landscape ? width : height }
    var contentWidth: CGFloat { max(180, effectiveWidth - marginH * 2) }
    var contentHeight: CGFloat { max(200, effectiveHeight - marginV * 2) }

    var pdfWidthPt: CGFloat { effectiveWidth }
    var pdfHeightPt: CGFloat { effectiveHeight }
}

@MainActor
final class A4PageCardView: NSView {
    let textContainer: NSTextContainer
    let textView: OnlyOfficeTextView
    let overlay: DrawingOverlayView
    private let headerLabel: NSTextField
    private let footerLabel: NSTextField

    override var isFlipped: Bool { true }

    init(metrics: A4PageMetrics, layoutManager: NSLayoutManager, paperBackground: NSColor) {
        let containerSize = NSSize(width: metrics.contentWidth, height: max(120, metrics.contentHeight - 14))
        let container = NSTextContainer(size: containerSize)
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        self.textContainer = container

        let viewSize = NSSize(width: metrics.contentWidth, height: metrics.contentHeight + 12)
        let bodyFrame = NSRect(x: metrics.marginH, y: max(0, metrics.marginV - 6), width: viewSize.width, height: viewSize.height)
        let tv = OnlyOfficeTextView(frame: bodyFrame, textContainer: container)
        tv.minSize = viewSize
        tv.maxSize = viewSize
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.isRichText = true
        tv.allowsDocumentBackgroundColorChange = false
        tv.importsGraphics = true
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.usesAdaptiveColorMappingForDarkAppearance = false
        tv.usesFindBar = true
        // 6pt top/bottom textContainerInset + 14pt container bottom reserve prevents tall CJK ascenders,
        // large headings, and NSTextBlock borders from ever getting clipped at the top or bottom of a page.
        tv.textContainerInset = NSSize(width: 0, height: 6)
        // CRITICAL: Never set `tv.textColor` on an NSTextView attached to a shared NSTextStorage!
        // AppKit's `NSTextView.textColor = ...` overwrites `.foregroundColor` across the ENTIRE
        // shared textStorage (wiping out all white/colored text whenever page 2..N are created).
        tv.backgroundColor = paperBackground
        tv.drawsBackground = true
        tv.appearance = NSAppearance(named: .aqua)
        tv.insertionPointColor = NSColor(srgbRed: 0.0, green: 0.44, blue: 0.88, alpha: 1.0)
        tv.typingAttributes = RichMarkdownCodec.defaultTypingAttributes()
        tv.registerForDraggedTypes([.fileURL, .png, .tiff])
        tv.setAccessibilityLabel("A4 页面正文")
        tv.setAccessibilityIdentifier("continuous-editor")
        self.textView = tv

        let hdr = NSTextField(labelWithString: "")
        hdr.font = .systemFont(ofSize: 9)
        hdr.textColor = NSColor(srgbRed: 0.45, green: 0.47, blue: 0.50, alpha: 1)
        hdr.alignment = .right
        self.headerLabel = hdr

        let ftr = NSTextField(labelWithString: "")
        ftr.font = .monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        ftr.textColor = NSColor(srgbRed: 0.45, green: 0.47, blue: 0.50, alpha: 1)
        ftr.alignment = .center
        self.footerLabel = ftr

        let ov = DrawingOverlayView(frame: NSRect(x: 0, y: 0, width: metrics.effectiveWidth, height: metrics.effectiveHeight))
        ov.autoresizingMask = [.width, .height]
        ov.isHidden = true
        self.overlay = ov

        super.init(frame: NSRect(x: 0, y: 0, width: metrics.effectiveWidth, height: metrics.effectiveHeight))
        // Lock the white A4 paper sheet to Aqua appearance so outer chrome never alters
        // CoreText font smoothing, selection contrast, or sRGB foreground/background color rendering.
        self.appearance = NSAppearance(named: .aqua)
        self.wantsLayer = true
        self.layer?.masksToBounds = true
        self.layer?.backgroundColor = paperBackground.cgColor
        // Crisp hairline paper edge with zero CoreAnimation Gaussian blur pass (dramatically lowers GPU power on 200+ page docs)
        self.layer?.borderWidth = 1.0
        self.layer?.borderColor = NSColor(srgbRed: 0.82, green: 0.825, blue: 0.805, alpha: 1.0).cgColor

        addSubview(hdr)
        addSubview(tv)
        addSubview(ftr)
        addSubview(ov)
        applyMetrics(metrics, paperBackground: paperBackground)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyMetrics(_ metrics: A4PageMetrics, paperBackground: NSColor) {
        let w = metrics.effectiveWidth
        let h = metrics.effectiveHeight
        frame.size = NSSize(width: w, height: h)
        layer?.backgroundColor = paperBackground.cgColor
        textView.backgroundColor = paperBackground

        // Keep textContainer 14pt shorter than the visible textView clipping frame so AppKit pushes
        // any borderline line cleanly to the next page instead of slicing its bottom half off.
        let containerSize = NSSize(width: metrics.contentWidth, height: max(120, metrics.contentHeight - 14))
        textContainer.containerSize = containerSize
        let viewSize = NSSize(width: metrics.contentWidth, height: metrics.contentHeight + 12)
        textView.minSize = viewSize
        textView.maxSize = viewSize
        textView.frame = NSRect(x: metrics.marginH, y: max(0, metrics.marginV - 6), width: viewSize.width, height: viewSize.height)

        headerLabel.frame = NSRect(x: metrics.marginH, y: 20, width: metrics.contentWidth, height: 18)
        footerLabel.frame = NSRect(x: metrics.marginH, y: h - 36, width: metrics.contentWidth, height: 18)
        overlay.frame = bounds
    }

    func setHeader(_ text: String, footer: String = "", pageIndex: Int, totalPages: Int, differentFirstPage: Bool = false) {
        if differentFirstPage && pageIndex == 0 {
            headerLabel.stringValue = ""
            footerLabel.stringValue = ""
            return
        }
        headerLabel.stringValue = text
        let pageLabel = "第 \(pageIndex + 1) 页 / 共 \(totalPages) 页"
        footerLabel.stringValue = footer.isEmpty ? pageLabel : "\(footer)   ·   \(pageLabel)"
    }
}

/// Custom NSLayoutManager that renders full-width paragraph shading and 4-side borders directly in
/// CoreGraphics without using NSTextBlock (which corrupts TextKit 1 multi-container pagination heights).
final class CanWordLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let storage = textStorage, glyphsToShow.length > 0 {
            let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            let ns = storage.string as NSString
            var idx = charRange.location
            let end = NSMaxRange(charRange)
            while idx < end {
                let paraRange = ns.paragraphRange(for: NSRange(location: idx, length: 0))
                if paraRange.length > 0,
                   let box = storage.attribute(.canWordParagraphBox, at: paraRange.location, effectiveRange: nil) as? CanWordParagraphBox {
                    let paraGlyphs = glyphRange(forCharacterRange: paraRange, actualCharacterRange: nil)
                    let clipped = NSIntersectionRange(paraGlyphs, glyphsToShow)
                    if clipped.length > 0 {
                        var unionRect = NSRect.null
                        var containerWidth: CGFloat = 0
                        enumerateLineFragments(forGlyphRange: clipped) { rect, _, container, _, _ in
                            containerWidth = max(containerWidth, container.size.width)
                            unionRect = unionRect.isNull ? rect : unionRect.union(rect)
                        }
                        if !unionRect.isNull && containerWidth > 1 {
                            let fullRect = NSRect(
                                x: origin.x,
                                y: origin.y + unionRect.minY,
                                width: containerWidth,
                                height: unionRect.height
                            )
                            if let bg = box.backgroundColor {
                                bg.setFill()
                                NSRect(x: fullRect.minX, y: fullRect.minY - 2, width: fullRect.width, height: fullRect.height + 4).fill()
                            }
                            if let t = box.top {
                                t.color.setFill()
                                NSRect(x: fullRect.minX, y: fullRect.minY - 3, width: fullRect.width, height: t.widthPt).fill()
                            }
                            if let b = box.bottom {
                                b.color.setFill()
                                NSRect(x: fullRect.minX, y: fullRect.maxY + 2, width: fullRect.width, height: b.widthPt).fill()
                            }
                            if let l = box.left {
                                l.color.setFill()
                                NSRect(x: fullRect.minX, y: fullRect.minY - 2, width: l.widthPt, height: fullRect.height + 4).fill()
                            }
                            if let r = box.right {
                                r.color.setFill()
                                NSRect(x: fullRect.maxX - r.widthPt, y: fullRect.minY - 2, width: r.widthPt, height: fullRect.height + 4).fill()
                            }
                        }
                    }
                }
                idx = max(idx + 1, NSMaxRange(paraRange))
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

@MainActor
final class A4PaginatedDocumentView: NSView, NSLayoutManagerDelegate, NSTextStorageDelegate {
    let textStorage = NSTextStorage()
    let layoutManager = CanWordLayoutManager()
    private(set) var pages = [A4PageCardView]()

    var metrics = A4PageMetrics()
    var paperBackground: NSColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    var headerText: String = "" { didSet { refreshHeadersAndFooters() } }
    var footerText: String = "" { didSet { refreshHeadersAndFooters() } }
    var differentFirstPage: Bool = false { didSet { refreshHeadersAndFooters() } }
    var watermarkText: String? {
        didSet {
            pages.forEach {
                $0.overlay.watermarkText = watermarkText
                $0.overlay.syncVisibility()
            }
        }
    }
    var drawingTool: DrawingTool = .select {
        didSet {
            pages.forEach {
                $0.overlay.tool = drawingTool
                $0.overlay.syncVisibility()
            }
        }
    }

    weak var textViewDelegate: NSTextViewDelegate?
    var onInsertImageURL: ((URL) -> Void)?
    var onInsertNSImage: ((NSImage) -> Void)?
    var onInsertCopiedImage: ((String, String, CGFloat) -> Void)?
    var onSelectionFinished: (() -> Void)?
    var onTabAtEndOfTable: (() -> Void)?
    var onPageCountChanged: ((Int, Bool) -> Void)?

    private let pageGap: CGFloat = 24
    private let topPadding: CGFloat = 22
    private let bottomPadding: CGFloat = 44
    private var reconcileWorkItem: DispatchWorkItem?
    private var backgroundPaginationTask: Task<Void, Never>?
    private var isReconciling = false
    private(set) var isPaginatingInBackground = false
    private var textVersion: Int = 0
    private var reconciledVersion: Int = -1

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        textStorage.delegate = self
        textStorage.addLayoutManager(layoutManager)
        layoutManager.delegate = self
        layoutManager.allowsNonContiguousLayout = true
        appendPage()
    }

    func cancelBackgroundPagination() {
        backgroundPaginationTask?.cancel()
        backgroundPaginationTask = nil
        isPaginatingInBackground = false
        reconcileWorkItem?.cancel()
        reconcileWorkItem = nil
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage,
                                 didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange,
                                 changeInLength delta: Int) {
        MainActor.assumeIsolated {
            self.textVersion &+= 1
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var firstEditor: OnlyOfficeTextView {
        if pages.isEmpty { appendPage() }
        return pages[0].textView
    }

    var activeEditor: OnlyOfficeTextView {
        if let firstResponder = window?.firstResponder as? OnlyOfficeTextView,
           pages.contains(where: { $0.textView === firstResponder }) {
            return firstResponder
        }
        return firstEditor
    }

    var activePage: A4PageCardView {
        let active = activeEditor
        return pages.first(where: { $0.textView === active }) ?? pages[0]
    }

    func setEditable(_ editable: Bool) {
        pages.forEach { $0.textView.isEditable = editable }
    }

    func setContinuousSpellChecking(_ enabled: Bool) {
        pages.forEach { $0.textView.isContinuousSpellCheckingEnabled = enabled }
    }

    func setShowsInvisibleCharacters(_ show: Bool) {
        layoutManager.showsInvisibleCharacters = show
    }

    func clearAllDrawings() {
        pages.forEach { $0.overlay.clearAll() }
    }

    func updateMetrics(_ newMetrics: A4PageMetrics) {
        cancelBackgroundPagination()
        metrics = newMetrics
        textVersion &+= 1
        for page in pages {
            page.applyMetrics(metrics, paperBackground: paperBackground)
        }
        layoutPages()
        scheduleReconcile()
    }

    func updatePaperBackground(_ color: NSColor) {
        paperBackground = color
        for page in pages {
            page.applyMetrics(metrics, paperBackground: paperBackground)
        }
    }

    func setTextWrapExclusion(side: String) {
        let container = activePage.textContainer
        switch side {
        case "left":
            let box = NSRect(x: 0, y: 0, width: min(220, metrics.contentWidth * 0.42), height: 180)
            container.exclusionPaths = [NSBezierPath(rect: box)]
        case "right":
            let w = min(220, metrics.contentWidth * 0.42)
            let box = NSRect(x: metrics.contentWidth - w, y: 0, width: w, height: 180)
            container.exclusionPaths = [NSBezierPath(rect: box)]
        default:
            container.exclusionPaths = []
        }
        layoutManager.invalidateLayout(forCharacterRange: NSRange(location: 0, length: textStorage.length), actualCharacterRange: nil)
    }

    private func ensurePagesThrough(glyphIndex targetGlyph: Int) {
        guard targetGlyph >= 0, !pages.isEmpty else { return }
        let totalGlyphs = layoutManager.numberOfGlyphs
        let clampedTarget = min(targetGlyph, max(0, totalGlyphs - 1))
        var created = false
        while pages.count < 2000 {
            let lastPage = pages[pages.count - 1]
            let lastRange = layoutManager.glyphRange(for: lastPage.textContainer)
            if NSMaxRange(lastRange) > clampedTarget || NSMaxRange(lastRange) >= totalGlyphs {
                break
            }
            let card = makePageCard(initiallyHidden: true)
            pages.append(card)
            addSubview(card)
            created = true
        }
        if created {
            layoutPages()
            refreshHeadersAndFooters()
            onPageCountChanged?(pages.count, isPaginatingInBackground)
        }
    }

    func focusPage(forCharacterLocation location: Int) {
        let clamped = min(max(0, location), textStorage.length)
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: min(clamped, max(0, textStorage.length - 1)))
        ensurePagesThrough(glyphIndex: glyphIndex)
        var targetPage = pages.last ?? pages[0]
        if textStorage.length > 0, let container = layoutManager.textContainer(forGlyphAt: glyphIndex, effectiveRange: nil),
           let found = pages.first(where: { $0.textContainer === container }) {
            targetPage = found
        }
        targetPage.isHidden = false
        window?.makeFirstResponder(targetPage.textView)
        targetPage.textView.setSelectedRange(NSRange(location: clamped, length: 0))
        scrollToVisible(targetPage.frame)
        updateVisiblePages()
    }

    func focusPage(atIndex index: Int) {
        guard index >= 0, index < pages.count else { return }
        let page = pages[index]
        page.isHidden = false
        scrollToVisible(page.frame)
        window?.makeFirstResponder(page.textView)
        updateVisiblePages()
    }

    func redrawVisiblePages() {
        for card in pages where !card.isHidden {
            card.textView.setNeedsDisplay(card.textView.bounds)
            card.needsDisplay = true
        }
    }

    /// After an edit (e.g. pressing Enter near a page boundary), ensures layout completes cleanly across
    /// the edited page and its immediate neighbors (preventing ghost duplicated lines) and hands
    /// firstResponder seamlessly to the page holding the caret.
    func handleTextEdited(caretLocation: Int) {
        updateVisiblePages()
        guard textStorage.length > 0 else {
            redrawVisiblePages()
            return
        }
        let clamped = min(max(0, caretLocation), textStorage.length)
        let probeIdx = min(clamped, textStorage.length - 1)
        let probeGlyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: probeIdx, length: 1), actualCharacterRange: nil)
        guard probeGlyphs.length > 0,
              let targetContainer = layoutManager.textContainer(forGlyphAt: probeGlyphs.location, effectiveRange: nil),
              let pageIdx = pages.firstIndex(where: { $0.textContainer === targetContainer }) else {
            redrawVisiblePages()
            return
        }
        // Force synchronous layout on previous, current, and next page containers (<= 3 pages, <1ms)
        // so cross-page line overflow settles completely before repainting — eliminating ghost lines.
        let lo = max(0, pageIdx - 1)
        let hi = min(pages.count - 1, pageIdx + 1)
        for i in lo...hi {
            layoutManager.ensureLayout(for: pages[i].textContainer)
            pages[i].textView.setNeedsDisplay(pages[i].textView.bounds)
        }
        let targetPage = pages[pageIdx]
        if targetPage.isHidden {
            targetPage.isHidden = false
        }
        if let win = window, win.firstResponder !== targetPage.textView {
            win.makeFirstResponder(targetPage.textView)
            targetPage.textView.setSelectedRange(NSRange(location: clamped, length: 0))
            scrollToVisible(targetPage.frame)
        }
        DispatchQueue.main.async { [weak self] in
            self?.redrawVisiblePages()
        }
    }

    /// Viewport view-culling: keeps only pages near the visible scroll viewport active in CoreAnimation/WindowServer,
    /// slashing VRAM and GPU compositing power by >95% on 200+ page manuscripts while keeping layout/search intact.
    func updateVisiblePages() {
        guard pages.count > 6, let scroll = enclosingScrollView else {
            for card in pages where card.isHidden {
                card.isHidden = false
            }
            return
        }
        let vis = scroll.documentVisibleRect
        guard vis.height > 1 else { return }
        let buffer = max(metrics.effectiveHeight * 2.2, vis.height * 1.5)
        let activeBand = vis.insetBy(dx: -metrics.effectiveWidth, dy: -buffer)
        let firstResp = window?.firstResponder as? NSView
        for card in pages {
            let keepVisible = card.frame.intersects(activeBand) || (firstResp === card.textView)
            if card.isHidden == keepVisible {
                card.isHidden = !keepVisible
            }
        }
    }

    func pageSummaries() -> [SidebarPageSummary] {
        let ns = textStorage.string as NSString
        // Avoid forcing full layout on hundreds of offscreen pages just to generate thumbnail labels
        let maxExcerptPages = 80
        return pages.enumerated().map { idx, page in
            guard idx < maxExcerptPages else {
                return SidebarPageSummary(pageIndex: idx, excerpt: "")
            }
            let glyphRange = layoutManager.glyphRange(for: page.textContainer)
            let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            let raw = (charRange.length > 0 && NSMaxRange(charRange) <= ns.length)
                ? ns.substring(with: NSRange(location: charRange.location, length: min(charRange.length, 90)))
                : ""
            let cleaned = raw
                .replacingOccurrences(of: "\u{000C}", with: "")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return SidebarPageSummary(pageIndex: idx, excerpt: cleaned)
        }
    }

    private func makePageCard(initiallyHidden: Bool = false) -> A4PageCardView {
        let card = A4PageCardView(metrics: metrics, layoutManager: layoutManager, paperBackground: paperBackground)
        card.textView.delegate = textViewDelegate
        card.textView.onInsertImageURL = onInsertImageURL
        card.textView.onInsertNSImage = onInsertNSImage
        card.textView.onInsertCopiedImage = onInsertCopiedImage
        card.textView.onSelectionFinished = onSelectionFinished
        card.textView.onTabAtEndOfTable = onTabAtEndOfTable
        card.textView.onCrossPageNavigate = { [weak self] targetLoc in
            self?.focusPage(forCharacterLocation: targetLoc)
        }
        card.overlay.watermarkText = watermarkText
        card.overlay.tool = drawingTool
        card.overlay.syncVisibility()
        card.isHidden = initiallyHidden
        return card
    }

    func appendPage() {
        let card = makePageCard(initiallyHidden: false)
        pages.append(card)
        addSubview(card)
        layoutPages()
        refreshHeadersAndFooters()
        onPageCountChanged?(pages.count, isPaginatingInBackground)
    }

    private func removeLastPage() {
        guard pages.count > 1, let last = pages.popLast() else { return }
        if let idx = layoutManager.textContainers.firstIndex(of: last.textContainer) {
            layoutManager.removeTextContainer(at: idx)
        }
        last.removeFromSuperview()
        layoutPages()
        refreshHeadersAndFooters()
        onPageCountChanged?(pages.count, isPaginatingInBackground)
    }

    func layoutPages(viewportWidth: CGFloat? = nil) {
        let pageW = metrics.effectiveWidth
        let pageH = metrics.effectiveHeight
        let scroll = enclosingScrollView
        let mag = max(0.25, scroll?.magnification ?? 1.0)
        // Visible logical width in document coordinates expands when zoomed out (mag < 1.0)
        let clipW = viewportWidth ?? scroll?.contentView.bounds.width ?? (pageW + 48)
        let visibleLogicalW = max(clipW, (scroll?.bounds.width ?? clipW) / mag)

        // Smart multi-page spread reflow when zoomed out (2-up / 3-up like Word & OnlyOffice!)
        let cols: Int
        if pages.count > 1 && visibleLogicalW >= pageW * 2 + pageGap * 3 {
            cols = max(1, min(pages.count, Int((visibleLogicalW - pageGap) / (pageW + pageGap))))
        } else {
            cols = 1
        }
        let rows = Int(ceil(Double(pages.count) / Double(cols)))
        let gridW = CGFloat(cols) * pageW + CGFloat(max(0, cols - 1)) * pageGap
        let hostW = max(visibleLogicalW, gridW + 48)
        let totalH = topPadding + CGFloat(rows) * pageH + CGFloat(max(0, rows - 1)) * pageGap + bottomPadding

        if abs(frame.size.width - hostW) > 0.5 || abs(frame.size.height - totalH) > 0.5 {
            frame.size = NSSize(width: hostW, height: totalH)
        }
        let startX = ((hostW - gridW) / 2.0).rounded()
        for (idx, card) in pages.enumerated() {
            let r = idx / cols
            let c = idx % cols
            let x = startX + CGFloat(c) * (pageW + pageGap)
            let y = topPadding + CGFloat(r) * (pageH + pageGap)
            let target = NSRect(x: x, y: y, width: pageW, height: pageH)
            if card.frame != target {
                card.frame = target
            }
        }
        updateVisiblePages()
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        layoutPages(viewportWidth: superview?.bounds.width)
    }

    func refreshHeadersAndFooters() {
        let total = pages.count
        for (idx, page) in pages.enumerated() {
            page.setHeader(
                headerText,
                footer: footerText,
                pageIndex: idx,
                totalPages: total,
                differentFirstPage: differentFirstPage
            )
        }
    }

    nonisolated func layoutManager(_ layoutManager: NSLayoutManager,
                                   didCompleteLayoutFor textContainer: NSTextContainer?,
                                   atEnd layoutFinishedFlag: Bool) {
        guard layoutFinishedFlag else { return }
        MainActor.assumeIsolated {
            // Only reconcile pagination when content or page metrics actually changed —
            // never re-trigger full-document layout while scrolling, resizing, or blinking the cursor!
            guard !self.isReconciling, !self.isPaginatingInBackground, self.textVersion != self.reconciledVersion else { return }
            self.redrawVisiblePages()
            self.scheduleReconcile()
        }
    }

    func scheduleReconcile() {
        guard !isReconciling, !isPaginatingInBackground else { return }
        reconcileWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.reconcilePages()
        }
        reconcileWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    /// 2-phase instant pagination:
    /// Phase 1 creates the first `initialPageLimit` pages (<100ms) so the window appears immediately.
    /// Phase 2 trickles any remaining pages in calm 8-page idle slices so long books never freeze or heat up the Mac.
    func reconcilePagesAsync(initialPageLimit: Int = 8, onProgress: @escaping @MainActor (Double, Int) -> Void) async {
        guard !pages.isEmpty else { return }
        cancelBackgroundPagination()
        isReconciling = true
        let totalGlyphs = layoutManager.numberOfGlyphs
        if totalGlyphs == 0 {
            reconciledVersion = textVersion
            isReconciling = false
            layoutPages()
            refreshHeadersAndFooters()
            onPageCountChanged?(pages.count, false)
            onProgress(1.0, pages.count)
            return
        }

        var hasMore = false
        while pages.count < initialPageLimit {
            let lastPage = pages[pages.count - 1]
            let lastRange = layoutManager.glyphRange(for: lastPage.textContainer)
            let covered = NSMaxRange(lastRange)
            let endsWithFormFeed = textStorage.string.hasSuffix("\u{000C}")
            if covered < totalGlyphs || (endsWithFormFeed && lastRange.length > 0) {
                let card = makePageCard(initiallyHidden: pages.count >= 4)
                pages.append(card)
                addSubview(card)
                onProgress(min(0.95, Double(pages.count) / Double(initialPageLimit)), pages.count)
            } else {
                break
            }
        }

        let lastRangeAfterPhase1 = layoutManager.glyphRange(for: pages[pages.count - 1].textContainer)
        hasMore = NSMaxRange(lastRangeAfterPhase1) < totalGlyphs
            || (textStorage.string.hasSuffix("\u{000C}") && lastRangeAfterPhase1.length > 0)

        layoutPages()
        refreshHeadersAndFooters()
        isReconciling = false

        if hasMore {
            isPaginatingInBackground = true
            onPageCountChanged?(pages.count, true)
            onProgress(1.0, pages.count)
            startBackgroundPagination()
        } else {
            reconciledVersion = textVersion
            onPageCountChanged?(pages.count, false)
            onProgress(1.0, pages.count)
        }
    }

    private func startBackgroundPagination() {
        backgroundPaginationTask?.cancel()
        backgroundPaginationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isPaginatingInBackground = false
                self.backgroundPaginationTask = nil
            }
            var sinceRefresh = 0
            while !Task.isCancelled && self.pages.count < 2000 {
                let totalGlyphs = self.layoutManager.numberOfGlyphs
                var batch = 0
                var done = false
                self.isReconciling = true
                while batch < 8 && self.pages.count < 2000 {
                    let lastPage = self.pages[self.pages.count - 1]
                    let lastRange = self.layoutManager.glyphRange(for: lastPage.textContainer)
                    let covered = NSMaxRange(lastRange)
                    let endsWithFormFeed = self.textStorage.string.hasSuffix("\u{000C}")
                    if covered < totalGlyphs || (endsWithFormFeed && lastRange.length > 0) {
                        let card = self.makePageCard(initiallyHidden: true)
                        self.pages.append(card)
                        self.addSubview(card)
                        batch += 1
                        sinceRefresh += 1
                    } else {
                        done = true
                        break
                    }
                }
                self.isReconciling = false
                if done {
                    self.reconciledVersion = self.textVersion
                    self.layoutPages()
                    self.refreshHeadersAndFooters()
                    self.isPaginatingInBackground = false
                    self.onPageCountChanged?(self.pages.count, false)
                    break
                }
                if sinceRefresh >= 24 {
                    sinceRefresh = 0
                    self.layoutPages()
                    self.refreshHeadersAndFooters()
                    self.onPageCountChanged?(self.pages.count, true)
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    func finishAllPaginationSynchronously() {
        cancelBackgroundPagination()
        guard !pages.isEmpty else { return }
        isReconciling = true
        defer {
            reconciledVersion = textVersion
            isReconciling = false
        }
        let totalGlyphs = layoutManager.numberOfGlyphs
        while pages.count < 2000 {
            let lastPage = pages[pages.count - 1]
            let lastRange = layoutManager.glyphRange(for: lastPage.textContainer)
            let endsWithFormFeed = textStorage.string.hasSuffix("\u{000C}")
            if NSMaxRange(lastRange) < totalGlyphs || (endsWithFormFeed && lastRange.length > 0) {
                let card = makePageCard(initiallyHidden: true)
                pages.append(card)
                addSubview(card)
            } else {
                break
            }
        }
        layoutPages()
        refreshHeadersAndFooters()
        onPageCountChanged?(pages.count, false)
    }

    func reconcilePages() {
        guard !pages.isEmpty, !isReconciling, !isPaginatingInBackground else { return }
        isReconciling = true
        defer { isReconciling = false }
        let totalGlyphs = layoutManager.numberOfGlyphs
        let lastPage = pages[pages.count - 1]
        let lastRange = layoutManager.glyphRange(for: lastPage.textContainer)
        let endsWithFormFeed = textStorage.string.hasSuffix("\u{000C}")

        if NSMaxRange(lastRange) < totalGlyphs || (endsWithFormFeed && lastRange.length > 0) {
            if pages.count < 2000 {
                appendPage()
                scheduleReconcile()
                return
            }
        }

        if pages.count > 1 && lastRange.length == 0 {
            let prevRange = layoutManager.glyphRange(for: pages[pages.count - 2].textContainer)
            let prevCharRange = layoutManager.characterRange(forGlyphRange: prevRange, actualGlyphRange: nil)
            let prevEndsBreak = prevCharRange.length > 0 &&
                (textStorage.string as NSString).character(at: NSMaxRange(prevCharRange) - 1) == 0x0C
            if !prevEndsBreak {
                removeLastPage()
                scheduleReconcile()
                return
            }
        }
        reconciledVersion = textVersion
    }

    func exportMultiPagePDF(to url: URL) throws {
        finishAllPaginationSynchronously()
        var mediaBox = CGRect(x: 0, y: 0, width: metrics.pdfWidthPt, height: metrics.pdfHeightPt)
        guard let consumer = CGDataConsumer(url: url as CFURL),
              let pdf = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw BackendError(message: "无法创建 PDF 输出文件。")
        }
        let scaleX = metrics.pdfWidthPt / metrics.effectiveWidth
        let scaleY = metrics.pdfHeightPt / metrics.effectiveHeight
        for page in pages {
            let wasHidden = page.isHidden
            page.isHidden = false
            defer { page.isHidden = wasHidden }
            pdf.beginPDFPage(nil)
            pdf.saveGState()
            // Flip from PDF bottom-left origin to AppKit top-left flipped view coordinates
            pdf.translateBy(x: 0, y: metrics.pdfHeightPt)
            pdf.scaleBy(x: scaleX, y: -scaleY)
            let nsCtx = NSGraphicsContext(cgContext: pdf, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            page.displayIgnoringOpacity(page.bounds, in: nsCtx)
            NSGraphicsContext.restoreGraphicsState()
            pdf.restoreGState()
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }
}
