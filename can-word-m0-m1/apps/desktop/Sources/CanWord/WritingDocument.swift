import AppKit
import os
import QuartzCore
import UniformTypeIdentifiers

extension UTType {
    static let canWordMarkdown = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
    static let canWordDOCX = UTType(filenameExtension: "docx") ?? .data
}

private struct CopiedImagePayload: Codable {
    let alt: String
    let sourcePath: String
    let widthFraction: Double
}

@MainActor
final class OnlyOfficeTextView: NSTextView {
    private static let imagePasteType = NSPasteboard.PasteboardType("org.canword.image-attachment")
    var onInsertImageURL: ((URL) -> Void)?
    var onInsertNSImage: ((NSImage) -> Void)?
    var onInsertCopiedImage: ((String, String, CGFloat) -> Void)?
    var onSelectionFinished: (() -> Void)?
    var onTabAtEndOfTable: (() -> Void)?
    var onCrossPageNavigate: ((Int) -> Void)?

    private func containerCharRange() -> NSRange? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let glyphs = lm.glyphRange(for: tc)
        return lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    override func deleteBackward(_ sender: Any?) {
        let range = selectedRange()
        if range.length == 0, range.location > 0, let cRange = containerCharRange(), range.location <= cRange.location {
            let delRange = NSRange(location: range.location - 1, length: 1)
            if shouldChangeText(in: delRange, replacementString: "") {
                textStorage?.deleteCharacters(in: delRange)
                didChangeText()
                onCrossPageNavigate?(delRange.location)
            }
            return
        }
        super.deleteBackward(sender)
    }

    override func moveLeft(_ sender: Any?) {
        let range = selectedRange()
        if range.length == 0, range.location > 0, let cRange = containerCharRange(), range.location <= cRange.location {
            onCrossPageNavigate?(range.location - 1)
            return
        }
        super.moveLeft(sender)
    }

    override func moveRight(_ sender: Any?) {
        let range = selectedRange()
        if range.length == 0, let storage = textStorage, range.location < storage.length,
           let cRange = containerCharRange(), range.location >= NSMaxRange(cRange) {
            onCrossPageNavigate?(min(storage.length, range.location + 1))
            return
        }
        super.moveRight(sender)
    }

    override func moveUp(_ sender: Any?) {
        let range = selectedRange()
        if range.length == 0, range.location > 0, let lm = layoutManager, let tc = textContainer,
           let cRange = containerCharRange(), cRange.location > 0 {
            let pageGlyphs = lm.glyphRange(for: tc)
            if pageGlyphs.length > 0 {
                var firstLineGlyphs = NSRange(location: NSNotFound, length: 0)
                _ = lm.lineFragmentRect(forGlyphAt: pageGlyphs.location, effectiveRange: &firstLineGlyphs)
                let firstLineChars = lm.characterRange(forGlyphRange: firstLineGlyphs, actualGlyphRange: nil)
                if range.location >= firstLineChars.location && range.location <= NSMaxRange(firstLineChars) {
                    onCrossPageNavigate?(max(0, cRange.location - 1))
                    return
                }
            }
        }
        super.moveUp(sender)
    }

    override func moveDown(_ sender: Any?) {
        let range = selectedRange()
        if range.length == 0, let storage = textStorage, let lm = layoutManager, let tc = textContainer,
           let cRange = containerCharRange(), NSMaxRange(cRange) < storage.length {
            let pageGlyphs = lm.glyphRange(for: tc)
            if pageGlyphs.length > 0 {
                var lastLineGlyphs = NSRange(location: NSNotFound, length: 0)
                _ = lm.lineFragmentRect(forGlyphAt: NSMaxRange(pageGlyphs) - 1, effectiveRange: &lastLineGlyphs)
                let lastLineChars = lm.characterRange(forGlyphRange: lastLineGlyphs, actualGlyphRange: nil)
                if range.location >= lastLineChars.location && range.location <= NSMaxRange(lastLineChars) {
                    onCrossPageNavigate?(min(storage.length, NSMaxRange(cRange)))
                    return
                }
            }
        }
        super.moveDown(sender)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onSelectionFinished?()
    }

    override func insertTab(_ sender: Any?) {
        if navigateTableCell(forward: true) { return }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if navigateTableCell(forward: false) { return }
        super.insertBacktab(sender)
    }

    private func navigateTableCell(forward: Bool) -> Bool {
        guard let storage = textStorage, storage.length > 0 else { return false }
        let loc = min(selectedRange().location, storage.length - 1)
        guard let ps = storage.attribute(.paragraphStyle, at: loc, effectiveRange: nil) as? NSParagraphStyle,
              let curBlock = ps.textBlocks.first as? NSTextTableBlock else {
            return false
        }
        let table = curBlock.table
        let ns = storage.string as NSString
        let curLine = ns.lineRange(for: NSRange(location: loc, length: 0))

        if forward {
            let nextStart = NSMaxRange(curLine)
            if nextStart < storage.length,
               let nextPS = storage.attribute(.paragraphStyle, at: nextStart, effectiveRange: nil) as? NSParagraphStyle,
               let nextBlock = nextPS.textBlocks.first as? NSTextTableBlock,
               nextBlock.table === table {
                let nextLine = ns.lineRange(for: NSRange(location: nextStart, length: 0))
                let contentLen = max(0, nextLine.length - 1)
                setSelectedRange(NSRange(location: nextLine.location, length: contentLen))
                scrollRangeToVisible(NSRange(location: nextLine.location, length: contentLen))
                return true
            }
            // At the very last cell of this table: append a new row and jump into its first cell
            onTabAtEndOfTable?()
            return true
        } else {
            guard curLine.location > 0 else { return true }
            let prevLine = ns.lineRange(for: NSRange(location: curLine.location - 1, length: 0))
            if let prevPS = storage.attribute(.paragraphStyle, at: prevLine.location, effectiveRange: nil) as? NSParagraphStyle,
               let prevBlock = prevPS.textBlocks.first as? NSTextTableBlock,
               prevBlock.table === table {
                let contentLen = max(0, prevLine.length - 1)
                setSelectedRange(NSRange(location: prevLine.location, length: contentLen))
                scrollRangeToVisible(NSRange(location: prevLine.location, length: contentLen))
            }
            return true
        }
    }

    override func copy(_ sender: Any?) {
        if copySelectedImageAttachment() { return }
        super.copy(sender)
    }

    override func cut(_ sender: Any?) {
        let range = selectedRange()
        if copySelectedImageAttachment() {
            if shouldChangeText(in: range, replacementString: "") {
                textStorage?.replaceCharacters(in: range, with: "")
                didChangeText()
            }
            return
        }
        super.cut(sender)
    }

    private func copySelectedImageAttachment() -> Bool {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else { return false }
        var found: MarkdownImageAttachment?
        storage.enumerateAttribute(.attachment, in: range, options: []) { value, _, stop in
            if let att = value as? MarkdownImageAttachment {
                found = att
                stop.pointee = true
            }
        }
        guard let att = found else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        let payload = CopiedImagePayload(alt: att.alt, sourcePath: att.sourcePath, widthFraction: Double(att.widthFraction))
        if let data = try? JSONEncoder().encode(payload) {
            pb.setData(data, forType: Self.imagePasteType)
        }
        if let tiff = att.image?.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
        pb.setString(att.markdownSyntax, forType: .string)
        return true
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let data = pb.data(forType: Self.imagePasteType),
           let payload = try? JSONDecoder().decode(CopiedImagePayload.self, from: data) {
            onInsertCopiedImage?(payload.alt, payload.sourcePath, CGFloat(payload.widthFraction))
            return
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first, Self.isImageURL(first) {
            onInsertImageURL?(first)
            return
        }
        let types = pb.types ?? []
        if (types.contains(.png) || types.contains(.tiff)), let image = NSImage(pasteboard: pb) {
            onInsertNSImage?(image)
            return
        }
        if let raw = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           raw.hasPrefix("/"),
           FileManager.default.fileExists(atPath: raw) {
            let url = URL(fileURLWithPath: raw)
            if Self.isImageURL(url) {
                onInsertImageURL?(url)
                return
            }
        }
        pasteAsPlainText(sender)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.imageURLs(from: sender.draggingPasteboard).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = Self.imageURLs(from: sender.draggingPasteboard)
        guard urls.isEmpty else {
            urls.forEach { onInsertImageURL?($0) }
            return true
        }
        return super.performDragOperation(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "b":
                toggleFontTrait(.boldFontMask)
                return true
            case "i":
                toggleFontTrait(.italicFontMask)
                return true
            case "u":
                toggleUnderlineAttribute()
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() {
            super.insertNewline(sender)
            return
        }
        let range = selectedRange()
        let source = string as NSString
        let lineRange = source.lineRange(for: NSRange(location: range.location, length: 0))
        let rawLine = source.substring(with: lineRange).trimmingCharacters(in: .newlines)

        if let continuation = Self.listContinuation(for: rawLine) {
            if rawLine.trimmingCharacters(in: .whitespaces) == continuation.emptyMarker {
                let replaceRange = NSRange(location: lineRange.location, length: (rawLine as NSString).length)
                if shouldChangeText(in: replaceRange, replacementString: "") {
                    replaceCharacters(in: replaceRange, with: "")
                    didChangeText()
                }
                return
            }
            let markerLen = (continuation.emptyMarker as NSString).length + 1
            if range.length == 0 && range.location >= lineRange.location + markerLen {
                let insertion = "\n" + continuation.nextPrefix
                if shouldChangeText(in: range, replacementString: insertion) {
                    replaceCharacters(in: range, with: insertion)
                    didChangeText()
                }
                return
            }
        }
        super.insertNewline(sender)
    }

    func toggleFontTrait(_ trait: NSFontTraitMask) {
        let range = selectedRange()
        if range.length == 0 {
            var attrs = typingAttributes
            let current = (attrs[.font] as? NSFont) ?? NSFont.systemFont(ofSize: RichMarkdownCodec.defaultFontSize)
            let hasTrait = NSFontManager.shared.traits(of: current).contains(trait)
            attrs[.font] = hasTrait
                ? NSFontManager.shared.convert(current, toNotHaveTrait: trait)
                : NSFontManager.shared.convert(current, toHaveTrait: trait)
            typingAttributes = attrs
            return
        }
        guard let storage = textStorage else { return }
        let sampleFont = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
            ?? NSFont.systemFont(ofSize: RichMarkdownCodec.defaultFontSize)
        let removing = NSFontManager.shared.traits(of: sampleFont).contains(trait)
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range, options: []) { value, subrange, _ in
            let font = (value as? NSFont) ?? NSFont.systemFont(ofSize: RichMarkdownCodec.defaultFontSize)
            let updated = removing
                ? NSFontManager.shared.convert(font, toNotHaveTrait: trait)
                : NSFontManager.shared.convert(font, toHaveTrait: trait)
            storage.addAttribute(.font, value: updated, range: subrange)
        }
        storage.endEditing()
        didChangeText()
    }

    func toggleUnderlineAttribute() {
        toggleNumericAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue)
    }

    func toggleStrikethroughAttribute() {
        toggleNumericAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue)
    }

    func toggleScriptOffset(_ targetOffset: Int) {
        let range = selectedRange()
        if range.length == 0 {
            var attrs = typingAttributes
            let current = attrs[.superscript] as? Int ?? 0
            if current == targetOffset { attrs.removeValue(forKey: .superscript) } else { attrs[.superscript] = targetOffset }
            typingAttributes = attrs
            return
        }
        guard let storage = textStorage else { return }
        let current = storage.attribute(.superscript, at: range.location, effectiveRange: nil) as? Int ?? 0
        storage.beginEditing()
        if current == targetOffset {
            storage.removeAttribute(.superscript, range: range)
        } else {
            storage.addAttribute(.superscript, value: targetOffset, range: range)
        }
        storage.endEditing()
        didChangeText()
    }

    private func toggleNumericAttribute(_ key: NSAttributedString.Key, value: Int) {
        let range = selectedRange()
        if range.length == 0 {
            var attrs = typingAttributes
            let active = (attrs[key] as? Int ?? 0) != 0
            if active { attrs.removeValue(forKey: key) } else { attrs[key] = value }
            typingAttributes = attrs
            return
        }
        guard let storage = textStorage else { return }
        let active = (storage.attribute(key, at: range.location, effectiveRange: nil) as? Int ?? 0) != 0
        storage.beginEditing()
        if active { storage.removeAttribute(key, range: range) } else { storage.addAttribute(key, value: value, range: range) }
        storage.endEditing()
        didChangeText()
    }

    private static func imageURLs(from pb: NSPasteboard) -> [URL] {
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            return []
        }
        return urls.filter(isImageURL)
    }

    static func isImageURL(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(url.pathExtension.lowercased())
    }

    private static func listContinuation(for line: String) -> (emptyMarker: String, nextPrefix: String)? {
        if line.hasPrefix("☐ ") || line.hasPrefix("☑ ") { return (String(line.prefix(1)), "☐ ") }
        if line.hasPrefix("• ") { return ("•", "• ") }
        let digits = line.prefix(while: { $0.isNumber })
        if !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". "), let n = Int(digits) {
            return ("\(n).", "\(n + 1). ")
        }
        return nil
    }
}

@objc(CanWordWritingDocument)
@MainActor
final class WritingDocument: NSDocument, NSTextViewDelegate, NSToolbarDelegate, OnlyOfficeRibbonDelegate {
    private struct LoadedDOCXMeta: Sendable {
        var assetBaseURL: URL?
        var notice: String?
        var landscape: Bool = false
        var pageWidthPt: Float?
        var pageHeightPt: Float?
        var marginHPt: Float?
        var marginVPt: Float?
        var headerText: String?
        var footerText: String?
        var differentFirstPage: Bool = false
        var docGridLinePitchPt: Float?
        var defaultFontFamily: String?
        var defaultFontSizePt: Float?
        var convertedName: String?
    }

    private nonisolated static let maximumBytes = 16 * 1024 * 1024
    private nonisolated let loadedText = OSAllocatedUnfairLock(initialState: "")
    private nonisolated let loadedMeta = OSAllocatedUnfairLock(initialState: LoadedDOCXMeta())
    var linkedAssetBaseURL: URL?
    var conversionNotice: String?
    var initialLandscape: Bool = false
    var initialPageMetrics: A4PageMetrics?
    var initialHeaderText: String?
    var initialFooterText: String?
    var initialDifferentFirstPage: Bool = false
    var initialDocGridLinePitchPt: CGFloat?
    var preloadedAttributedString: NSAttributedString?

    private weak var noticeBanner: NSView?
    private weak var noticeHeightConstraint: NSLayoutConstraint?
    private weak var paginatedCanvas: A4PaginatedDocumentView?
    private weak var deskScroll: NSScrollView?
    private weak var ribbon: OnlyOfficeRibbonView?
    private weak var ribbonHeightConstraint: NSLayoutConstraint?
    private weak var hRuler: HorizontalRulerView?
    private weak var vRuler: VerticalRulerView?
    private weak var rulerCornerView: NSView?
    private weak var hRulerHeightConstraint: NSLayoutConstraint?
    private weak var vRulerWidthConstraint: NSLayoutConstraint?
    private weak var rulerCornerWidthConstraint: NSLayoutConstraint?
    private weak var rulerCornerHeightConstraint: NSLayoutConstraint?
    private var rulersVisible = true
    private weak var sidebar: IntegratedSidebarView?
    private weak var sidebarWidthConstraint: NSLayoutConstraint?
    private weak var statusLabel: NSTextField?
    private weak var zoomLabel: NSTextField?
    private weak var docSwitcherButton: NSButton?
    private weak var exportToolbarButton: NSButton?
    private var activeExportPopover: ExportPopover?
    private var activeDocSwitcherPopover: DocumentSwitcherPopover?
    private var sidebarHideWorkItem: DispatchWorkItem?
    private var sidebarExpanded = false

    private var focusMode = false
    private var trackChangesEnabled = false
    private var readOnlyLocked = false
    private var exporting = false
    private var statsWorkItem: DispatchWorkItem?
    private var rustIdleWorkItem: DispatchWorkItem?
    private var currentZoom: CGFloat = 1.0
    private var copiedFormatAttributes: [NSAttributedString.Key: Any]?
    private var previewSavedStyles: [(NSRange, NSParagraphStyle)]?
    private var previewCommitted = false

    private var activeEditor: OnlyOfficeTextView? { paginatedCanvas?.activeEditor }
    private var sharedStorage: NSTextStorage? { paginatedCanvas?.textStorage }

    private lazy var fontFamilies: [String] = {
        let preferred = [
            "系统默认", "PingFang SC", "Songti SC", "Kaiti SC", "Heiti SC",
            "Arial", "Times New Roman", "Helvetica Neue", "Georgia", "Menlo"
        ]
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        let top = preferred.filter { $0 == "系统默认" || installed.contains($0) }
        let rest = installed.subtracting(top).sorted()
        return top + rest
    }()
    private let sizeLabels = ["8", "9", "10", "10.5", "11", "12", "14", "15", "16", "18", "20", "22", "24", "26", "28", "36", "48", "72"]

    override nonisolated class var autosavesInPlace: Bool { false }

    override func read(from data: Data, ofType typeName: String) throws {
        let isDOCX = typeName == UTType.canWordDOCX.identifier
            || (data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04)
        if isDOCX {
            let tempRoot = FileManager.default.temporaryDirectory
                .appendingPathComponent("CanWord-DOCX-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            let tmpDocx = tempRoot.appendingPathComponent("source.docx")
            let projDir = tempRoot.appendingPathComponent("workspace.canword", isDirectory: true)
            try data.write(to: tmpDocx)
            let report = try RustEngineFFI.importDOCX(source: tmpDocx, to: projDir)
            let mdURL = projDir.appendingPathComponent("document.md")
            let mdText = try String(contentsOf: mdURL, encoding: .utf8)
            let name = fileURL?.lastPathComponent ?? "Word 文档"
            let notice = "已将「\(name)」无损转换为 CAN WORD 原生排版工作区（保留标题、字体颜色、对齐、表格、图片与分页，修改后可重新导出 .docx）。"
            let stem = name.replacingOccurrences(of: ".docx", with: "", options: .caseInsensitive)
            let avgH = [report.marginLeftPt, report.marginRightPt].compactMap { $0 }.reduce(0, +)
            let countH = [report.marginLeftPt, report.marginRightPt].compactMap { $0 }.count
            let avgV = [report.marginTopPt, report.marginBottomPt].compactMap { $0 }.reduce(0, +)
            let countV = [report.marginTopPt, report.marginBottomPt].compactMap { $0 }.count
            loadedMeta.withLock {
                $0 = LoadedDOCXMeta(
                    assetBaseURL: mdURL,
                    notice: notice,
                    landscape: report.landscape ?? false,
                    pageWidthPt: report.pageWidthPt,
                    pageHeightPt: report.pageHeightPt,
                    marginHPt: countH > 0 ? avgH / Float(countH) : nil,
                    marginVPt: countV > 0 ? avgV / Float(countV) : nil,
                    headerText: report.headerText,
                    footerText: report.footerText,
                    differentFirstPage: report.differentFirstPage ?? false,
                    docGridLinePitchPt: report.docGridLinePitchPt,
                    defaultFontFamily: report.defaultFontFamily,
                    defaultFontSizePt: report.defaultFontSizePt,
                    convertedName: stem
                )
            }
            loadedText.withLock { $0 = mdText }
            fileURL = nil
            fileType = UTType.canWordMarkdown.identifier
            return
        }
        guard data.count <= Self.maximumBytes else {
            throw BackendError(message: "当前版本可打开的 Markdown 文件不超过 16 MiB。")
        }
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            throw BackendError(message: "请选择 UTF-8 编码的文本文件。")
        }
        loadedText.withLock { $0 = text }
    }

    override func data(ofType typeName: String) throws -> Data {
        let text: String
        if let storage = sharedStorage {
            text = RichMarkdownCodec.markdown(from: storage)
        } else {
            text = loadedText.withLock { $0 }
        }
        guard !text.contains("\0") else {
            throw BackendError(message: "正文含有空字符，请移除后再保存。")
        }
        let bytes = Data(text.utf8)
        guard bytes.count <= Self.maximumBytes else {
            throw BackendError(message: "当前版本可保存的 Markdown 文件不超过 16 MiB。")
        }
        return bytes
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        let raw = loadedText.withLock { $0 }
        let attr = RichMarkdownCodec.attributedString(fromMarkdown: raw, baseURL: linkedAssetBaseURL ?? fileURL)
        sharedStorage?.setAttributedString(attr)
        paginatedCanvas?.scheduleReconcile()
        refreshOutlineAndStats()
    }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        savePanel.allowedContentTypes = [.canWordMarkdown]
        savePanel.canSelectHiddenExtension = true
        return super.prepareSavePanel(savePanel)
    }

    override func makeWindowControllers() {
        let meta = loadedMeta.withLock { $0 }
        if linkedAssetBaseURL == nil, let base = meta.assetBaseURL { linkedAssetBaseURL = base }
        if conversionNotice == nil, let note = meta.notice { conversionNotice = note }
        if meta.landscape { initialLandscape = true }
        if initialHeaderText == nil, let hdr = meta.headerText { initialHeaderText = hdr }
        if initialFooterText == nil, let ftr = meta.footerText { initialFooterText = ftr }
        if meta.differentFirstPage { initialDifferentFirstPage = true }
        if initialDocGridLinePitchPt == nil, let pitch = meta.docGridLinePitchPt {
            initialDocGridLinePitchPt = CGFloat(pitch)
        }
        if initialPageMetrics == nil,
           meta.pageWidthPt != nil || meta.marginHPt != nil || meta.marginVPt != nil {
            var m = A4PageMetrics()
            if let pw = meta.pageWidthPt, let ph = meta.pageHeightPt, pw >= 200, ph >= 200 {
                m.width = min(CGFloat(pw), CGFloat(ph))
                m.height = max(CGFloat(pw), CGFloat(ph))
            }
            if let mh = meta.marginHPt { m.marginH = max(20, min(160, CGFloat(mh))) }
            if let mv = meta.marginVPt { m.marginV = max(20, min(160, CGFloat(mv))) }
            m.landscape = initialLandscape
            initialPageMetrics = m
        }
        if let convertedName = meta.convertedName, !convertedName.isEmpty { displayName = convertedName }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1240, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 860, height: 540)
        window.contentMinSize = NSSize(width: 860, height: 540)
        window.isRestorable = false
        window.appearance = NSAppearance(named: .aqua)
        window.toolbarStyle = .unifiedCompact
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.tabbingMode = .disallowed
        window.center()

        let canvas = A4PaginatedDocumentView(frame: NSRect(x: 0, y: 0, width: 960, height: 1200))
        if let customMetrics = initialPageMetrics {
            canvas.updateMetrics(customMetrics)
        } else if initialLandscape {
            var m = canvas.metrics
            m.landscape = true
            canvas.updateMetrics(m)
        }
        canvas.textViewDelegate = self
        canvas.headerText = initialHeaderText ?? fileURL?.deletingPathExtension().lastPathComponent ?? ""
        canvas.footerText = initialFooterText ?? ""
        canvas.differentFirstPage = initialDifferentFirstPage
        canvas.onInsertImageURL = { [weak self] url in self?.insertImage(from: url) }
        canvas.onInsertNSImage = { [weak self] image in self?.insertPastedImage(image) }
        canvas.onInsertCopiedImage = { [weak self] alt, path, frac in self?.insertCopiedImage(alt: alt, sourcePath: path, fraction: frac) }
        canvas.onSelectionFinished = { [weak self] in self?.applyCopiedFormatIfArmed() }
        canvas.onTabAtEndOfTable = { [weak self] in self?.ribbonAppendTableRow(selectFirstCell: true) }
        canvas.onPageCountChanged = { [weak self] _, _ in self?.refreshStatusFast() }
        canvas.firstEditor.delegate = self
        canvas.firstEditor.onInsertImageURL = canvas.onInsertImageURL
        canvas.firstEditor.onInsertNSImage = canvas.onInsertNSImage
        canvas.firstEditor.onInsertCopiedImage = canvas.onInsertCopiedImage
        canvas.firstEditor.onSelectionFinished = canvas.onSelectionFinished
        canvas.firstEditor.onTabAtEndOfTable = canvas.onTabAtEndOfTable
        canvas.firstEditor.onCrossPageNavigate = { [weak canvas] loc in canvas?.focusPage(forCharacterLocation: loc) }
        self.paginatedCanvas = canvas

        if let preloaded = preloadedAttributedString {
            canvas.textStorage.setAttributedString(preloaded)
            preloadedAttributedString = nil
        } else {
            let initialRaw = loadedText.withLock { $0 }
            if !initialRaw.isEmpty {
                let attr = RichMarkdownCodec.attributedString(
                    fromMarkdown: initialRaw,
                    baseURL: linkedAssetBaseURL ?? fileURL,
                    defaultDocGridLinePt: initialDocGridLinePitchPt
                )
                canvas.textStorage.setAttributedString(attr)
                canvas.scheduleReconcile()
            }
        }

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.clipsToBounds = true
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.5 * A4PageMetrics.displayScale
        scroll.maxMagnification = 2.5 * A4PageMetrics.displayScale
        scroll.magnification = currentZoom * A4PageMetrics.displayScale
        scroll.drawsBackground = true
        scroll.backgroundColor = OnlyOfficeTheme.deskBg(window.appearance)
        scroll.borderType = .noBorder
        scroll.documentView = canvas
        scroll.contentView.postsBoundsChangedNotifications = true
        self.deskScroll = scroll

        NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView,
            queue: .main
        ) { [weak canvas] _ in
            MainActor.assumeIsolated {
                canvas?.updateVisiblePages()
            }
        }

        let horizontalRuler = HorizontalRulerView()
        horizontalRuler.translatesAutoresizingMaskIntoConstraints = false
        let displayFactor = currentZoom * A4PageMetrics.displayScale
        horizontalRuler.paperWidth = canvas.metrics.effectiveWidth * displayFactor
        horizontalRuler.leftMargin = canvas.metrics.marginH * displayFactor
        horizontalRuler.rightMargin = canvas.metrics.marginH * displayFactor
        horizontalRuler.onMarginsDragged = { [weak self] leftM, rightM in
            guard let self, let canvas = self.paginatedCanvas else { return }
            let factor = max(0.25, self.currentZoom * A4PageMetrics.displayScale)
            var m = canvas.metrics
            m.marginH = (((leftM + rightM) / 2.0) / factor).rounded()
            canvas.updateMetrics(m)
        }
        self.hRuler = horizontalRuler

        let verticalRuler = VerticalRulerView()
        verticalRuler.translatesAutoresizingMaskIntoConstraints = false
        self.vRuler = verticalRuler

        let rulerCorner = ThemeSurfaceView(role: .ribbon)
        rulerCorner.translatesAutoresizingMaskIntoConstraints = false
        self.rulerCornerView = rulerCorner

        let sidebarView = IntegratedSidebarView()
        sidebarView.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.onSelectHeading = { [weak self] heading in
            self?.paginatedCanvas?.focusPage(forCharacterLocation: heading.location)
        }
        sidebarView.onSelectPage = { [weak self] pageIdx in
            self?.paginatedCanvas?.focusPage(atIndex: pageIdx)
        }
        sidebarView.onSwitchDocument = { [weak self] doc in
            self?.switchToDocument(doc)
        }
        sidebarView.onCloseDocument = { [weak self] doc in
            self?.closeDocument(doc)
        }
        sidebarView.onCloseOtherDocuments = { [weak self] keep in
            self?.closeOtherDocuments(keeping: keep)
        }
        sidebarView.onOpenRecentURL = { url in
            Task { @MainActor in
                if url.pathExtension.lowercased() == "docx" {
                    try? await Self.openDOCXInNewWindow(url)
                } else {
                    _ = try? await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                }
            }
        }
        sidebarView.onNewDocument = { [weak self] in self?.ribbonNewDocument() }
        sidebarView.onOpenDocument = { [weak self] in self?.ribbonOpenDocument() }
        sidebarView.onTogglePin = { [weak self] pinned in
            guard let self else { return }
            if pinned {
                self.sidebarHideWorkItem?.cancel()
                self.setSidebarExpanded(true, animated: true)
            }
        }
        sidebarView.onMouseEnteredSidebar = { [weak self] in
            self?.sidebarHideWorkItem?.cancel()
        }
        sidebarView.onMouseExitedSidebar = { [weak self] in
            guard let self, self.sidebar?.isPinned != true else { return }
            self.scheduleSidebarCollapse()
        }
        self.sidebar = sidebarView

        let edgeTrigger = SidebarEdgeTriggerView()
        edgeTrigger.translatesAutoresizingMaskIntoConstraints = false
        edgeTrigger.onHoverIntentEntered = { [weak self] in
            guard let self, !self.sidebarExpanded else { return }
            self.refreshSidebarDocuments()
            self.setSidebarExpanded(true, animated: true)
        }

        let workspace = ThemeSurfaceView(role: .desk)
        workspace.translatesAutoresizingMaskIntoConstraints = false
        workspace.clipsToBounds = true
        workspace.addSubview(scroll)
        workspace.addSubview(rulerCorner)
        workspace.addSubview(horizontalRuler)
        workspace.addSubview(verticalRuler)
        workspace.addSubview(sidebarView)
        workspace.addSubview(edgeTrigger)

        let sidebarW = sidebarView.widthAnchor.constraint(equalToConstant: 0)
        self.sidebarWidthConstraint = sidebarW
        let hRulerH = horizontalRuler.heightAnchor.constraint(equalToConstant: 22)
        let vRulerW = verticalRuler.widthAnchor.constraint(equalToConstant: 22)
        let cornerW = rulerCorner.widthAnchor.constraint(equalToConstant: 22)
        let cornerH = rulerCorner.heightAnchor.constraint(equalToConstant: 22)
        self.hRulerHeightConstraint = hRulerH
        self.vRulerWidthConstraint = vRulerW
        self.rulerCornerWidthConstraint = cornerW
        self.rulerCornerHeightConstraint = cornerH

        NSLayoutConstraint.activate([
            sidebarView.topAnchor.constraint(equalTo: workspace.topAnchor),
            sidebarView.leadingAnchor.constraint(equalTo: workspace.leadingAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: workspace.bottomAnchor),
            sidebarW,

            edgeTrigger.topAnchor.constraint(equalTo: workspace.topAnchor),
            edgeTrigger.leadingAnchor.constraint(equalTo: workspace.leadingAnchor),
            edgeTrigger.bottomAnchor.constraint(equalTo: workspace.bottomAnchor),
            edgeTrigger.widthAnchor.constraint(equalToConstant: 8),

            rulerCorner.topAnchor.constraint(equalTo: workspace.topAnchor),
            rulerCorner.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            cornerW,
            cornerH,

            horizontalRuler.topAnchor.constraint(equalTo: workspace.topAnchor),
            horizontalRuler.leadingAnchor.constraint(equalTo: verticalRuler.trailingAnchor),
            horizontalRuler.trailingAnchor.constraint(equalTo: workspace.trailingAnchor),
            hRulerH,

            verticalRuler.topAnchor.constraint(equalTo: horizontalRuler.bottomAnchor),
            verticalRuler.leadingAnchor.constraint(equalTo: sidebarView.trailingAnchor),
            verticalRuler.bottomAnchor.constraint(equalTo: workspace.bottomAnchor),
            vRulerW,

            scroll.topAnchor.constraint(equalTo: horizontalRuler.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: verticalRuler.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: workspace.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: workspace.bottomAnchor)
        ])

        NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveMagnifyNotification,
            object: scroll,
            queue: .main
        ) { [weak self, weak scroll] _ in
            guard let self, let scroll else { return }
            MainActor.assumeIsolated {
                self.currentZoom = max(0.5, min(2.5, scroll.magnification / A4PageMetrics.displayScale))
                self.paginatedCanvas?.layoutPages()
                let factor = self.currentZoom * A4PageMetrics.displayScale
                let m = self.paginatedCanvas?.metrics ?? A4PageMetrics()
                self.hRuler?.paperWidth = m.effectiveWidth * factor
                self.hRuler?.leftMargin = m.marginH * factor
                self.hRuler?.rightMargin = m.marginH * factor
                self.zoomLabel?.stringValue = "\(Int((self.currentZoom * 100).rounded()))%"
            }
        }

        let ribbonView = OnlyOfficeRibbonView(fontLabels: fontFamilies, sizeLabels: sizeLabels, delegate: self)
        self.ribbon = ribbonView

        let notice = makeNoticeBanner()
        let statusBar = makeStatusBar()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1240, height: 840))
        root.addSubview(workspace)
        root.addSubview(notice)
        root.addSubview(ribbonView)
        root.addSubview(statusBar)

        let ribbonHeight = ribbonView.heightAnchor.constraint(equalToConstant: 66)
        self.ribbonHeightConstraint = ribbonHeight
        let noticeHeight = notice.heightAnchor.constraint(equalToConstant: conversionNotice == nil ? 0 : 32)
        self.noticeHeightConstraint = noticeHeight
        notice.isHidden = conversionNotice == nil

        NSLayoutConstraint.activate([
            ribbonView.topAnchor.constraint(equalTo: root.topAnchor),
            ribbonView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            ribbonView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ribbonHeight,

            notice.topAnchor.constraint(equalTo: ribbonView.bottomAnchor),
            notice.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            noticeHeight,

            workspace.topAnchor.constraint(equalTo: notice.bottomAnchor),
            workspace.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            workspace.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            workspace.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 26)
        ])

        window.contentView = root
        window.setContentSize(NSSize(width: 1240, height: 840))
        window.center()
        window.initialFirstResponder = canvas.firstEditor
        let toolbar = NSToolbar(identifier: "CanWordWriting")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        refreshOutlineAndStats()
        refreshSidebarDocuments()
        updateDocSwitcherTitle()

        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSidebarDocuments()
                self?.updateDocSwitcherTitle()
            }
        }

        let controller = NSWindowController(window: window)
        controller.shouldCloseDocument = true
        addWindowController(controller)
    }

    override func close() {
        paginatedCanvas?.cancelBackgroundPagination()
        statsWorkItem?.cancel()
        rustIdleWorkItem?.cancel()
        super.close()
    }

    @objc func toggleRulers(_ sender: Any? = nil) {
        rulersVisible.toggle()
        let size: CGFloat = rulersVisible ? 22 : 0
        hRuler?.isHidden = !rulersVisible
        vRuler?.isHidden = !rulersVisible
        rulerCornerView?.isHidden = !rulersVisible
        hRulerHeightConstraint?.constant = size
        vRulerWidthConstraint?.constant = size
        rulerCornerWidthConstraint?.constant = size
        rulerCornerHeightConstraint?.constant = size
        paginatedCanvas?.layoutPages()
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        updateDocSwitcherTitle()
    }

    @objc func toggleSidebar(_ sender: Any? = nil) {
        sidebarHideWorkItem?.cancel()
        let next = !sidebarExpanded
        sidebar?.setPinned(next)
        if next { refreshSidebarDocuments() }
        setSidebarExpanded(next, animated: true)
    }

    func setSidebarExpanded(_ expanded: Bool, animated: Bool) {
        guard sidebarExpanded != expanded else { return }
        sidebarExpanded = expanded
        if expanded { refreshOutlineAndStats() }
        let targetW: CGFloat = expanded ? IntegratedSidebarView.expandedWidth : 0
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.24
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                ctx.allowsImplicitAnimation = true
                self.sidebarWidthConstraint?.animator().constant = targetW
                self.paginatedCanvas?.enclosingScrollView?.superview?.layoutSubtreeIfNeeded()
            } completionHandler: {
                MainActor.assumeIsolated {
                    self.paginatedCanvas?.layoutPages()
                }
            }
        } else {
            sidebarWidthConstraint?.constant = targetW
            paginatedCanvas?.layoutPages()
        }
    }

    private func scheduleSidebarCollapse() {
        sidebarHideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.sidebar?.isPinned != true else { return }
            self.setSidebarExpanded(false, animated: true)
        }
        sidebarHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
    }

    private func openDocumentItems() -> [SidebarOpenDocItem] {
        NSDocumentController.shared.documents.map { doc in
            SidebarOpenDocItem(
                document: doc,
                title: doc.displayName ?? "未命名",
                isCurrent: doc === self,
                isEdited: doc.isDocumentEdited
            )
        }
    }

    private func refreshSidebarDocuments() {
        sidebar?.updateDocuments(
            open: openDocumentItems(),
            recent: NSDocumentController.shared.recentDocumentURLs
        )
        if let canvas = paginatedCanvas {
            sidebar?.updatePages(canvas.pageSummaries())
        }
    }

    private func updateDocSwitcherTitle() {
        let name = displayName ?? "未命名"
        let prefix = isDocumentEdited ? "• " : ""
        docSwitcherButton?.title = "\(prefix)\(name) ▾"
    }

    private func switchToDocument(_ doc: NSDocument) {
        if let win = doc.windowControllers.first?.window {
            win.makeKeyAndOrderFront(nil)
        }
    }

    private func closeDocument(_ doc: NSDocument) {
        if let win = doc.windowControllers.first?.window {
            win.performClose(nil)
        } else {
            doc.close()
        }
        DispatchQueue.main.async { [weak self] in
            self?.refreshSidebarDocuments()
        }
    }

    private func closeOtherDocuments(keeping keep: NSDocument) {
        for doc in NSDocumentController.shared.documents where doc !== keep {
            if let win = doc.windowControllers.first?.window {
                win.performClose(nil)
            } else {
                doc.close()
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.refreshSidebarDocuments()
        }
    }

    @objc func cycleNextDocument(_ sender: Any? = nil) {
        let docs = NSDocumentController.shared.documents
        guard docs.count > 1, let idx = docs.firstIndex(where: { $0 === self }) else { return }
        switchToDocument(docs[(idx + 1) % docs.count])
    }

    @objc func cyclePreviousDocument(_ sender: Any? = nil) {
        let docs = NSDocumentController.shared.documents
        guard docs.count > 1, let idx = docs.firstIndex(where: { $0 === self }) else { return }
        switchToDocument(docs[(idx - 1 + docs.count) % docs.count])
    }

    @objc private func showDocSwitcher(_ sender: NSButton) {
        let pop = DocumentSwitcherPopover(
            openDocs: openDocumentItems(),
            recentURLs: NSDocumentController.shared.recentDocumentURLs,
            onSwitch: { [weak self] doc in self?.switchToDocument(doc) },
            onClose: { [weak self] doc in self?.closeDocument(doc) },
            onOpenURL: { url in
                Task { @MainActor in
                    if url.pathExtension.lowercased() == "docx" {
                        try? await Self.openDOCXInNewWindow(url)
                    } else {
                        _ = try? await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                    }
                }
            },
            onNew: { [weak self] in self?.ribbonNewDocument() },
            onOpenPanel: { [weak self] in self?.ribbonOpenDocument() }
        )
        activeDocSwitcherPopover = pop
        pop.show(relativeTo: sender)
    }

    // MARK: - OnlyOfficeRibbonDelegate

    func ribbonNewDocument() { NSDocumentController.shared.newDocument(nil) }
    func ribbonOpenDocument() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.canWordDOCX, .canWordMarkdown, .plainText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.pathExtension.lowercased() == "docx" {
            Task { @MainActor in
                do {
                    try await Self.openDOCXInNewWindow(url)
                    NSDocumentController.shared.noteNewRecentDocumentURL(url)
                } catch {
                    NSApp.presentError(error)
                }
            }
        } else {
            Task { @MainActor in
                do {
                    _ = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                } catch {
                    NSApp.presentError(error)
                }
            }
        }
    }

    static func openDOCXInNewWindow(_ sourceDOCX: URL) async throws {
        let hud = ConversionProgressPanel(title: "正在转换 Word 文档", fileName: sourceDOCX.lastPathComponent)
        hud.show()
        hud.update(progress: 0.08, stage: "Rust 引擎正在解析样式表、字体与排版…")
        defer { hud.close() }

        let projDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CanWord-Import-\(UUID().uuidString).canword", isDirectory: true)
        let report = try await Task.detached(priority: .userInitiated) {
            try RustEngineFFI.importDOCX(source: sourceDOCX, to: projDir)
        }.value

        hud.update(progress: 0.28, stage: "正在读取结构化文档与图片资产…")
        let mdURL = projDir.appendingPathComponent("document.md")
        let mdText = try await Task.detached(priority: .userInitiated) {
            try String(contentsOf: mdURL, encoding: .utf8)
        }.value

        let gridPitch = report.docGridLinePitchPt.map { CGFloat($0) }
        let attr = await RichMarkdownCodec.attributedStringAsync(
            fromMarkdown: mdText,
            baseURL: mdURL,
            defaultDocGridLinePt: gridPitch
        ) { frac in
            let overall = 0.28 + frac * 0.46
            hud.update(progress: overall, stage: "正在 1:1 映射字体、首行缩进、边框与表格…")
        }

        hud.update(progress: 0.76, stage: "正在预排多页纸张版面…")
        let doc = WritingDocument()
        doc.linkedAssetBaseURL = mdURL
        doc.initialLandscape = report.landscape ?? false
        doc.initialHeaderText = report.headerText
        doc.initialFooterText = report.footerText
        doc.initialDifferentFirstPage = report.differentFirstPage ?? false
        doc.initialDocGridLinePitchPt = gridPitch
        var metrics = A4PageMetrics()
        if let pw = report.pageWidthPt, let ph = report.pageHeightPt, pw >= 200, ph >= 200 {
            metrics.width = min(CGFloat(pw), CGFloat(ph))
            metrics.height = max(CGFloat(pw), CGFloat(ph))
        }
        let hMargins = [report.marginLeftPt, report.marginRightPt].compactMap { $0 }
        if !hMargins.isEmpty {
            let avg = hMargins.reduce(0, +) / Float(hMargins.count)
            metrics.marginH = max(20, min(160, CGFloat(avg)))
        }
        let vMargins = [report.marginTopPt, report.marginBottomPt].compactMap { $0 }
        if !vMargins.isEmpty {
            let avg = vMargins.reduce(0, +) / Float(vMargins.count)
            metrics.marginV = max(20, min(160, CGFloat(avg)))
        }
        metrics.landscape = doc.initialLandscape
        doc.initialPageMetrics = metrics
        doc.preloadedAttributedString = attr
        doc.fileType = UTType.canWordMarkdown.identifier
        doc.displayName = sourceDOCX.deletingPathExtension().lastPathComponent
        let fontNote = report.defaultFontFamily.map { "（原字体：\($0)）" } ?? ""
        doc.conversionNotice = "已将 Word 文档「\(sourceDOCX.lastPathComponent)」1:1 转换为 CAN WORD 工作区\(fontNote)，原 .docx 已完好保留。"

        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        if let canvas = doc.paginatedCanvas {
            await canvas.reconcilePagesAsync(initialPageLimit: 8) { frac, pageCount in
                hud.update(progress: 0.76 + frac * 0.22, stage: "正在准备第 \(pageCount) 页版面…")
            }
        }
        doc.refreshOutlineAndStats()
        hud.update(progress: 1.0, stage: "转换完成")
        doc.showWindows()
        NSApp.activate(ignoringOtherApps: true)
        doc.windowControllers.first?.window?.makeKeyAndOrderFront(nil)
    }

    func ribbonUndo() { undoManager?.undo() }
    func ribbonRedo() { undoManager?.redo() }
    func ribbonCut() { activeEditor?.cut(nil) }
    func ribbonCopy() { activeEditor?.copy(nil) }
    func ribbonPaste() { activeEditor?.paste(nil) }

    func ribbonToggleFormatPainter() {
        if copiedFormatAttributes != nil {
            copiedFormatAttributes = nil
            ribbon?.setFormatPainterActive(false)
            return
        }
        guard let editor = activeEditor else { return }
        let attrs: [NSAttributedString.Key: Any]
        let range = editor.selectedRange()
        if let storage = sharedStorage, storage.length > 0 {
            attrs = storage.attributes(at: min(range.location, storage.length - 1), effectiveRange: nil)
        } else {
            attrs = editor.typingAttributes
        }
        copiedFormatAttributes = attrs.filter { key, _ in
            [.font, .foregroundColor, .backgroundColor, .underlineStyle, .strikethroughStyle, .superscript].contains(key)
        }
        ribbon?.setFormatPainterActive(true)
    }

    private func applyCopiedFormatIfArmed() {
        guard let copied = copiedFormatAttributes, let editor = activeEditor, let storage = sharedStorage else { return }
        let range = editor.selectedRange()
        if range.length > 0 {
            storage.beginEditing()
            storage.addAttributes(copied, range: range)
            storage.endEditing()
            updateChangeCount(.changeDone)
            copiedFormatAttributes = nil
            ribbon?.setFormatPainterActive(false)
        }
    }

    func ribbonFindReplace() {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showReplaceInterface.rawValue
        activeEditor?.performFindPanelAction(item)
    }

    func ribbonApplyHeadingPreset(_ index: Int) {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: editor.selectedRange())
        let (size, bold, color, indent, spacing): (CGFloat, Bool, NSColor, CGFloat, CGFloat) = switch index {
        case 1: (20, true, RichMarkdownCodec.paperTextColor, 0, 6)
        case 2: (16, true, RichMarkdownCodec.paperTextColor, 0, 6)
        case 3: (14, true, RichMarkdownCodec.paperTextColor, 0, 6)
        case 4: (12, false, .darkGray, 18, 6)
        case 5: (12, false, RichMarkdownCodec.paperTextColor, 0, 0)
        default: (12, false, RichMarkdownCodec.paperTextColor, 0, 6)
        }
        let style = RichMarkdownCodec.defaultParagraphStyle(paragraphSpacing: spacing)
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        let font = RichMarkdownCodec.makeFont(name: currentSelectedFontName(), size: size, bold: bold, italic: false)
        if lineRange.length > 0 {
            storage.beginEditing()
            storage.addAttributes([.font: font, .foregroundColor: color, .paragraphStyle: style], range: lineRange)
            storage.endEditing()
            updateChangeCount(.changeDone)
        }
        editor.typingAttributes = [.font: font, .foregroundColor: color, .paragraphStyle: style]
        DispatchQueue.main.async { [weak editor] in editor?.window?.makeFirstResponder(editor) }
        refreshOutlineAndStats()
    }

    private func currentSelectedFontName() -> String? {
        guard let title = ribbon?.fontPopup?.titleOfSelectedItem, title != "系统默认" else { return nil }
        return title
    }

    func ribbonChangeFontFamily(_ familyName: String?) {
        applyFontTransform { old in
            let traits = NSFontManager.shared.traits(of: old)
            return RichMarkdownCodec.makeFont(
                name: familyName, size: old.pointSize,
                bold: traits.contains(.boldFontMask),
                italic: traits.contains(.italicFontMask)
            )
        }
    }

    func ribbonChangeFontSize(_ size: CGFloat) {
        applyFontTransform { old in NSFontManager.shared.convert(old, toSize: size) }
        ribbon?.sizeCombo?.stringValue = size == floor(size) ? "\(Int(size))" : String(format: "%.1f", size)
    }

    func ribbonIncreaseFontSize() {
        applyFontTransform { old in NSFontManager.shared.convert(old, toSize: min(72, old.pointSize + 2)) }
    }

    func ribbonDecreaseFontSize() {
        applyFontTransform { old in NSFontManager.shared.convert(old, toSize: max(9, old.pointSize - 2)) }
    }

    func ribbonChangeCase(_ index: Int) {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let range = editor.selectedRange()
        guard range.length > 0 else { return }
        let selected = (storage.string as NSString).substring(with: range)
        let transformed: String = switch index {
        case 1: selected.uppercased()
        case 2: selected.lowercased()
        case 3: selected.capitalized
        default: selected
        }
        if editor.shouldChangeText(in: range, replacementString: transformed) {
            storage.replaceCharacters(in: range, with: transformed)
            editor.didChangeText()
            editor.setSelectedRange(NSRange(location: range.location, length: (transformed as NSString).length))
        }
    }

    func ribbonToggleBold() { activeEditor?.toggleFontTrait(.boldFontMask) }
    func ribbonToggleItalic() { activeEditor?.toggleFontTrait(.italicFontMask) }
    func ribbonToggleUnderline() { activeEditor?.toggleUnderlineAttribute() }
    func ribbonToggleStrike() { activeEditor?.toggleStrikethroughAttribute() }
    func ribbonToggleSuperscript() { activeEditor?.toggleScriptOffset(1) }
    func ribbonToggleSubscript() { activeEditor?.toggleScriptOffset(-1) }

    func ribbonApplyTextColor(_ color: NSColor) {
        guard let editor = activeEditor else { return }
        let range = editor.selectedRange()
        if range.length == 0 {
            var attrs = editor.typingAttributes
            attrs[.foregroundColor] = color
            editor.typingAttributes = attrs
        } else if let storage = sharedStorage {
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: color, range: range)
            storage.endEditing()
            updateChangeCount(.changeDone)
        }
    }

    func ribbonApplyHighlight(_ color: NSColor?) {
        guard let editor = activeEditor else { return }
        let range = editor.selectedRange()
        if range.length == 0 {
            var attrs = editor.typingAttributes
            if let color { attrs[.backgroundColor] = color } else { attrs.removeValue(forKey: .backgroundColor) }
            editor.typingAttributes = attrs
        } else if let storage = sharedStorage {
            storage.beginEditing()
            if let color { storage.addAttribute(.backgroundColor, value: color, range: range) }
            else { storage.removeAttribute(.backgroundColor, range: range) }
            storage.endEditing()
            updateChangeCount(.changeDone)
        }
    }

    func ribbonClearFormatting() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let range = editor.selectedRange()
        let defaults = RichMarkdownCodec.defaultTypingAttributes()
        if range.length == 0 {
            editor.typingAttributes = defaults
            return
        }
        storage.beginEditing()
        storage.setAttributes(defaults, range: range)
        storage.endEditing()
        updateChangeCount(.changeDone)
    }

    func ribbonMakeBulletList() { toggleListPrefix("• ") }
    func ribbonMakeNumberList() { toggleListPrefix("1. ") }
    func ribbonMakeTodoList() { toggleListPrefix("☐ ") }
    func ribbonDecreaseIndent() { applyParagraphStyleImmediate { $0.firstLineHeadIndent = max(0, $0.firstLineHeadIndent - 18); $0.headIndent = max(0, $0.headIndent - 18) }; updateChangeCount(.changeDone) }
    func ribbonIncreaseIndent() { applyParagraphStyleImmediate { $0.firstLineHeadIndent += 18; $0.headIndent += 18 }; updateChangeCount(.changeDone) }
    func ribbonAlign(_ alignment: NSTextAlignment) { applyParagraphStyleImmediate { $0.alignment = alignment }; updateChangeCount(.changeDone) }

    func ribbonChangeLineSpacing(_ index: Int) {
        let multiples: [CGFloat] = [1.38, 1.0, 1.15, 1.38, 1.5, 2.0]
        guard index >= 1, index < multiples.count else { return }
        previewCommitted = true
        previewSavedStyles = nil
        applyParagraphStyleImmediate { $0.lineHeightMultiple = multiples[index] }
        updateChangeCount(.changeDone)
    }

    func ribbonPreviewLineSpacing(_ index: Int) {
        let multiples: [CGFloat] = [1.38, 1.0, 1.15, 1.38, 1.5, 2.0]
        guard index >= 1, index < multiples.count else { return }
        snapshotStylesForPreviewIfNeeded()
        applyParagraphStyleImmediate { $0.lineHeightMultiple = multiples[index] }
    }

    func ribbonChangeParagraphSpacing(_ index: Int) {
        let spacings: [CGFloat] = [6, 2, 6, 12, 18]
        guard index >= 1, index < spacings.count else { return }
        previewCommitted = true
        previewSavedStyles = nil
        applyParagraphStyleImmediate { $0.paragraphSpacing = spacings[index] }
        updateChangeCount(.changeDone)
    }

    func ribbonPreviewParagraphSpacing(_ index: Int) {
        let spacings: [CGFloat] = [6, 2, 6, 12, 18]
        guard index >= 1, index < spacings.count else { return }
        snapshotStylesForPreviewIfNeeded()
        applyParagraphStyleImmediate { $0.paragraphSpacing = spacings[index] }
    }

    func ribbonEndSpacingPreview() {
        defer {
            previewSavedStyles = nil
            previewCommitted = false
        }
        guard !previewCommitted, let saved = previewSavedStyles, let storage = sharedStorage else { return }
        storage.beginEditing()
        for (range, style) in saved where NSMaxRange(range) <= storage.length {
            storage.addAttribute(.paragraphStyle, value: style, range: range)
        }
        storage.endEditing()
    }

    private func snapshotStylesForPreviewIfNeeded() {
        guard previewSavedStyles == nil, let editor = activeEditor, let storage = sharedStorage, storage.length > 0 else { return }
        previewCommitted = false
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: editor.selectedRange())
        var captured = [(NSRange, NSParagraphStyle)]()
        storage.enumerateAttribute(.paragraphStyle, in: lineRange, options: []) { value, range, _ in
            let style = (value as? NSParagraphStyle)?.copy() as? NSParagraphStyle ?? RichMarkdownCodec.defaultParagraphStyle()
            captured.append((range, style))
        }
        previewSavedStyles = captured
    }

    private func applyParagraphStyleImmediate(_ mutate: (NSMutableParagraphStyle) -> Void) {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: editor.selectedRange())
        let base = (editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle
            ?? RichMarkdownCodec.defaultParagraphStyle()
        mutate(base)
        var typing = editor.typingAttributes
        typing[.paragraphStyle] = base
        editor.typingAttributes = typing
        guard lineRange.length > 0 else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.paragraphStyle, in: lineRange, options: []) { value, subrange, _ in
            let copy = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? RichMarkdownCodec.defaultParagraphStyle()
            mutate(copy)
            storage.addAttribute(.paragraphStyle, value: copy, range: subrange)
        }
        storage.endEditing()
        if let canvas = paginatedCanvas {
            canvas.layoutManager.ensureLayout(forCharacterRange: lineRange)
            canvas.activePage.textView.needsDisplay = true
        }
    }

    func ribbonToggleFormattingMarks() {
        guard let canvas = paginatedCanvas else { return }
        let next = !canvas.layoutManager.showsInvisibleCharacters
        canvas.setShowsInvisibleCharacters(next)
        ribbon?.setFormattingMarksActive(next)
    }

    func ribbonApplyParagraphShading() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: editor.selectedRange())
        guard lineRange.length > 0 else { return }
        let existing = storage.attribute(.backgroundColor, at: lineRange.location, effectiveRange: nil) as? NSColor
        storage.beginEditing()
        if existing != nil {
            storage.removeAttribute(.backgroundColor, range: lineRange)
        } else {
            storage.addAttribute(.backgroundColor, value: NSColor.quaternaryLabelColor.withAlphaComponent(0.16), range: lineRange)
        }
        storage.endEditing()
        updateChangeCount(.changeDone)
    }

    // MARK: - Table (Fixed Full-Width Equal Columns + Visible Borders)

    func ribbonInsertTable(rows: Int, cols: Int) {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let table = NSTextTable()
        table.numberOfColumns = cols
        table.collapsesBorders = true
        table.setContentWidth(100, type: .percentageValueType)
        let colPct = 100.0 / CGFloat(cols)
        let borderColor = NSColor(srgbRed: 0.72, green: 0.74, blue: 0.78, alpha: 1)
        let headerBg = NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)

        let output = NSMutableAttributedString(string: "\n")
        for row in 0..<rows {
            for col in 0..<cols {
                let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: col, columnSpan: 1)
                block.setContentWidth(colPct, type: .percentageValueType)
                block.setWidth(1, type: .absoluteValueType, for: .border)
                block.setBorderColor(borderColor)
                block.setWidth(8, type: .absoluteValueType, for: .padding)
                block.backgroundColor = row == 0 ? headerBg : .white
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.lineHeightMultiple = 1.3
                let cellText = row == 0 ? "列 \(col + 1)\n" : " \n"
                let font = RichMarkdownCodec.makeFont(name: nil, size: 10.5, bold: row == 0, italic: false)
                output.append(NSAttributedString(string: cellText, attributes: [
                    .font: font,
                    .foregroundColor: RichMarkdownCodec.paperTextColor,
                    .paragraphStyle: style
                ]))
            }
        }
        output.append(NSAttributedString(string: "\n", attributes: RichMarkdownCodec.defaultTypingAttributes()))
        let range = editor.selectedRange()
        if editor.shouldChangeText(in: range, replacementString: output.string) {
            storage.replaceCharacters(in: range, with: output)
            editor.didChangeText()
            paginatedCanvas?.scheduleReconcile()
        }
    }

    func ribbonInsertCustomTable() {
        let alert = NSAlert()
        alert.messageText = "插入表格"
        alert.informativeText = "输入行数与列数："
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 8
        let rowsField = NSTextField(string: "4")
        let colsField = NSTextField(string: "4")
        rowsField.frame = NSRect(x: 0, y: 0, width: 60, height: 24)
        colsField.frame = NSRect(x: 0, y: 0, width: 60, height: 24)
        stack.addArrangedSubview(NSTextField(labelWithString: "行:"))
        stack.addArrangedSubview(rowsField)
        stack.addArrangedSubview(NSTextField(labelWithString: "列:"))
        stack.addArrangedSubview(colsField)
        stack.setFrameSize(NSSize(width: 220, height: 28))
        alert.accessoryView = stack
        alert.addButton(withTitle: "插入")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ribbonInsertTable(rows: max(1, min(20, Int(rowsField.stringValue) ?? 3)),
                          cols: max(1, min(12, Int(colsField.stringValue) ?? 3)))
    }

    func ribbonAppendTableRow() {
        ribbonAppendTableRow(selectFirstCell: false)
    }

    private func ribbonAppendTableRow(selectFirstCell: Bool) {
        guard let editor = activeEditor, let storage = sharedStorage, storage.length > 0 else { return }
        let loc = min(editor.selectedRange().location, storage.length - 1)
        guard let pStyle = storage.attribute(.paragraphStyle, at: loc, effectiveRange: nil) as? NSParagraphStyle,
              let block = pStyle.textBlocks.first as? NSTextTableBlock else {
            ribbonInsertTable(rows: 2, cols: 3)
            return
        }
        let table = block.table
        let cols = max(1, table.numberOfColumns)
        let colPct = 100.0 / CGFloat(cols)
        let borderColor = NSColor(srgbRed: 0.72, green: 0.74, blue: 0.78, alpha: 1)

        // Find the true end of the current table and max row index
        let ns = storage.string as NSString
        var scanPos = loc
        var maxRow = block.startingRow
        var insertAt = NSMaxRange(ns.lineRange(for: NSRange(location: loc, length: 0)))
        while scanPos < storage.length {
            let lr = ns.lineRange(for: NSRange(location: scanPos, length: 0))
            if let ps = storage.attribute(.paragraphStyle, at: lr.location, effectiveRange: nil) as? NSParagraphStyle,
               let b = ps.textBlocks.first as? NSTextTableBlock, b.table === table {
                maxRow = max(maxRow, b.startingRow)
                insertAt = NSMaxRange(lr)
                scanPos = insertAt
            } else {
                break
            }
        }

        let insertion = NSMutableAttributedString()
        for col in 0..<cols {
            let newBlock = NSTextTableBlock(table: table, startingRow: maxRow + 1, rowSpan: 1, startingColumn: col, columnSpan: 1)
            newBlock.setContentWidth(colPct, type: .percentageValueType)
            newBlock.setWidth(1, type: .absoluteValueType, for: .border)
            newBlock.setBorderColor(borderColor)
            newBlock.setWidth(8, type: .absoluteValueType, for: .padding)
            newBlock.backgroundColor = .white
            let style = NSMutableParagraphStyle()
            style.textBlocks = [newBlock]
            style.lineHeightMultiple = 1.3
            insertion.append(NSAttributedString(string: " \n", attributes: [
                .font: RichMarkdownCodec.makeFont(name: nil, size: 10.5, bold: false, italic: false),
                .foregroundColor: RichMarkdownCodec.paperTextColor,
                .paragraphStyle: style
            ]))
        }
        storage.insert(insertion, at: insertAt)
        updateChangeCount(.changeDone)
        paginatedCanvas?.scheduleReconcile()
        if selectFirstCell {
            editor.setSelectedRange(NSRange(location: insertAt, length: 1))
        }
    }

    func ribbonDeleteTableRow() {
        guard let editor = activeEditor, let storage = sharedStorage, storage.length > 0 else { return }
        let loc = min(editor.selectedRange().location, storage.length - 1)
        guard let pStyle = storage.attribute(.paragraphStyle, at: loc, effectiveRange: nil) as? NSParagraphStyle,
              let curBlock = pStyle.textBlocks.first as? NSTextTableBlock else { return }
        let table = curBlock.table
        let targetRow = curBlock.startingRow
        let ns = storage.string as NSString

        // Locate full extent of this table
        var tableStart = loc
        while tableStart > 0 {
            let prev = ns.lineRange(for: NSRange(location: tableStart - 1, length: 0))
            if let ps = storage.attribute(.paragraphStyle, at: prev.location, effectiveRange: nil) as? NSParagraphStyle,
               let b = ps.textBlocks.first as? NSTextTableBlock, b.table === table {
                tableStart = prev.location
            } else {
                break
            }
        }
        var rowRanges = [NSRange]()
        var pos = tableStart
        while pos < storage.length {
            let lr = ns.lineRange(for: NSRange(location: pos, length: 0))
            if let ps = storage.attribute(.paragraphStyle, at: lr.location, effectiveRange: nil) as? NSParagraphStyle,
               let b = ps.textBlocks.first as? NSTextTableBlock, b.table === table {
                if b.startingRow == targetRow {
                    rowRanges.append(lr)
                }
                pos = NSMaxRange(lr)
            } else {
                break
            }
        }
        guard !rowRanges.isEmpty else { return }
        let start = rowRanges.first!.location
        let end = NSMaxRange(rowRanges.last!)
        let delRange = NSRange(location: start, length: end - start)
        if editor.shouldChangeText(in: delRange, replacementString: "") {
            storage.deleteCharacters(in: delRange)
            editor.didChangeText()
            paginatedCanvas?.scheduleReconcile()
        }
    }

    func ribbonInsertTableColumn() {
        guard let editor = activeEditor, let storage = sharedStorage, storage.length > 0 else { return }
        let loc = min(editor.selectedRange().location, storage.length - 1)
        guard let pStyle = storage.attribute(.paragraphStyle, at: loc, effectiveRange: nil) as? NSParagraphStyle,
              let curBlock = pStyle.textBlocks.first as? NSTextTableBlock else { return }
        let oldTable = curBlock.table
        let ns = storage.string as NSString

        // Collect all existing rows' text for this table
        var tableStart = loc
        while tableStart > 0 {
            let prev = ns.lineRange(for: NSRange(location: tableStart - 1, length: 0))
            if let ps = storage.attribute(.paragraphStyle, at: prev.location, effectiveRange: nil) as? NSParagraphStyle,
               let b = ps.textBlocks.first as? NSTextTableBlock, b.table === oldTable {
                tableStart = prev.location
            } else {
                break
            }
        }
        var rowsData = [[String]]()
        var currentRow = -1
        var tableEnd = tableStart
        var pos = tableStart
        while pos < storage.length {
            let lr = ns.lineRange(for: NSRange(location: pos, length: 0))
            if let ps = storage.attribute(.paragraphStyle, at: lr.location, effectiveRange: nil) as? NSParagraphStyle,
               let b = ps.textBlocks.first as? NSTextTableBlock, b.table === oldTable {
                if b.startingRow != currentRow {
                    rowsData.append([])
                    currentRow = b.startingRow
                }
                let cellStr = ns.substring(with: lr).trimmingCharacters(in: .newlines)
                rowsData[rowsData.count - 1].append(cellStr)
                tableEnd = NSMaxRange(lr)
                pos = tableEnd
            } else {
                break
            }
        }
        guard !rowsData.isEmpty else { return }
        let newCols = min(12, max(1, oldTable.numberOfColumns) + 1)
        let newTable = NSTextTable()
        newTable.numberOfColumns = newCols
        newTable.collapsesBorders = true
        newTable.setContentWidth(100, type: .percentageValueType)
        let colPct = 100.0 / CGFloat(newCols)
        let borderColor = NSColor(srgbRed: 0.72, green: 0.74, blue: 0.78, alpha: 1)
        let headerBg = NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)

        let rebuilt = NSMutableAttributedString()
        for (rIdx, row) in rowsData.enumerated() {
            for col in 0..<newCols {
                let block = NSTextTableBlock(table: newTable, startingRow: rIdx, rowSpan: 1, startingColumn: col, columnSpan: 1)
                block.setContentWidth(colPct, type: .percentageValueType)
                block.setWidth(1, type: .absoluteValueType, for: .border)
                block.setBorderColor(borderColor)
                block.setWidth(8, type: .absoluteValueType, for: .padding)
                block.backgroundColor = rIdx == 0 ? headerBg : .white
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.lineHeightMultiple = 1.3
                let cellText: String
                if col < row.count {
                    cellText = (row[col].isEmpty ? " " : row[col]) + "\n"
                } else {
                    cellText = (rIdx == 0 ? "列 \(col + 1)\n" : " \n")
                }
                let font = RichMarkdownCodec.makeFont(name: nil, size: 10.5, bold: rIdx == 0, italic: false)
                rebuilt.append(NSAttributedString(string: cellText, attributes: [
                    .font: font,
                    .foregroundColor: RichMarkdownCodec.paperTextColor,
                    .paragraphStyle: style
                ]))
            }
        }
        let fullRange = NSRange(location: tableStart, length: tableEnd - tableStart)
        if editor.shouldChangeText(in: fullRange, replacementString: rebuilt.string) {
            storage.replaceCharacters(in: fullRange, with: rebuilt)
            editor.didChangeText()
            paginatedCanvas?.scheduleReconcile()
        }
    }

    func ribbonInsertImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { insertImage(from: url) }
    }

    func ribbonResizeSelectedImage(fraction: CGFloat) {
        guard let editor = activeEditor, let storage = sharedStorage, storage.length > 0 else { return }
        let sel = editor.selectedRange()
        let scanRange = sel.length > 0 ? sel : (storage.string as NSString).lineRange(for: sel)
        let maxW = paginatedCanvas?.metrics.contentWidth ?? 600
        var changed = false
        storage.beginEditing()
        storage.enumerateAttribute(.attachment, in: scanRange, options: []) { value, range, _ in
            if let att = value as? MarkdownImageAttachment {
                att.applyWidth(maxContainerWidth: maxW, fraction: fraction)
                storage.edited(.editedAttributes, range: range, changeInLength: 0)
                changed = true
            }
        }
        storage.endEditing()
        if changed {
            paginatedCanvas?.layoutManager.invalidateLayout(forCharacterRange: scanRange, actualCharacterRange: nil)
            updateChangeCount(.changeDone)
        }
    }

    func ribbonSetTextWrap(side: String) {
        paginatedCanvas?.setTextWrapExclusion(side: side)
    }

    func ribbonInsertLink() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let range = editor.selectedRange()
        let selected = (editor.string as NSString).substring(with: range)
        let alert = NSAlert()
        alert.messageText = "插入超链接"
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 6
        let titleField = NSTextField(string: selected.isEmpty ? "链接文本" : selected)
        let urlField = NSTextField(string: "https://")
        stack.addArrangedSubview(titleField)
        stack.addArrangedSubview(urlField)
        stack.setFrameSize(NSSize(width: 280, height: 56))
        alert.accessoryView = stack
        alert.addButton(withTitle: "插入")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn,
              let url = URL(string: urlField.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
        let label = titleField.stringValue.isEmpty ? url.absoluteString : titleField.stringValue
        var attrs = editor.typingAttributes
        attrs[.link] = url
        attrs[.foregroundColor] = NSColor.linkColor
        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        let attr = NSAttributedString(string: label, attributes: attrs)
        if editor.shouldChangeText(in: range, replacementString: label) {
            storage.replaceCharacters(in: range, with: attr)
            editor.didChangeText()
        }
    }

    func ribbonEditHeaderFooter() {
        guard let canvas = paginatedCanvas else { return }
        let alert = NSAlert()
        alert.messageText = "设置页眉文本（显示在每一页 A4 顶部）"
        let field = NSTextField(string: canvas.headerText.isEmpty ? (fileURL?.deletingPathExtension().lastPathComponent ?? "CAN WORD 文档") : canvas.headerText)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "应用到所有页面")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        canvas.headerText = field.stringValue
    }

    func ribbonInsertPageNumber() {
        let count = paginatedCanvas?.pages.count ?? 1
        activeEditor?.insertText("第 1 / \(count) 页", replacementRange: activeEditor?.selectedRange() ?? NSRange(location: 0, length: 0))
    }

    func ribbonInsertTextBox() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let table = NSTextTable()
        table.numberOfColumns = 1
        table.setContentWidth(100, type: .percentageValueType)
        let block = NSTextTableBlock(table: table, startingRow: 0, rowSpan: 1, startingColumn: 0, columnSpan: 1)
        block.setContentWidth(100, type: .percentageValueType)
        block.setWidth(1.2, type: .absoluteValueType, for: .border)
        block.setBorderColor(.controlAccentColor)
        block.setWidth(10, type: .absoluteValueType, for: .padding)
        block.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.06)
        let style = NSMutableParagraphStyle()
        style.textBlocks = [block]
        let attr = NSAttributedString(string: "\n在此输入文本框内容\n", attributes: [
            .font: NSFont.systemFont(ofSize: RichMarkdownCodec.defaultFontSize),
            .foregroundColor: RichMarkdownCodec.paperTextColor,
            .paragraphStyle: style
        ])
        let range = editor.selectedRange()
        if editor.shouldChangeText(in: range, replacementString: attr.string) {
            storage.replaceCharacters(in: range, with: attr)
            editor.didChangeText()
        }
    }

    func ribbonInsertQuoteBlock() { ribbonApplyHeadingPreset(4) }

    func ribbonInsertCodeBlock() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let font = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
        let style = RichMarkdownCodec.defaultParagraphStyle()
        style.firstLineHeadIndent = 14
        style.headIndent = 14
        let attr = NSAttributedString(string: "\n在此输入代码\n", attributes: [
            .font: font,
            .foregroundColor: RichMarkdownCodec.paperTextColor,
            .backgroundColor: NSColor(srgbRed: 0.94, green: 0.95, blue: 0.96, alpha: 1),
            .paragraphStyle: style
        ])
        let range = editor.selectedRange()
        if editor.shouldChangeText(in: range, replacementString: attr.string) {
            storage.replaceCharacters(in: range, with: attr)
            editor.didChangeText()
        }
    }

    func ribbonInsertHorizontalRule() {
        activeEditor?.insertText("\n────────────────────────────────────────\n", replacementRange: activeEditor?.selectedRange() ?? NSRange(location: 0, length: 0))
    }

    func ribbonInsertEquation() {
        guard let editor = activeEditor else { return }
        let alert = NSAlert()
        alert.messageText = "插入公式"
        let field = NSTextField(string: "E = mc²   或   ∫₀^∞ f(x) dx")
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "插入")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        editor.insertText(field.stringValue, replacementRange: editor.selectedRange())
    }

    func ribbonInsertSymbol(_ symbol: String) {
        activeEditor?.insertText(symbol, replacementRange: activeEditor?.selectedRange() ?? NSRange(location: 0, length: 0))
    }

    func ribbonInsertDateTime() {
        guard let editor = activeEditor else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年MM月dd日 EEEE HH:mm"
        editor.insertText(formatter.string(from: Date()), replacementRange: editor.selectedRange())
    }

    func ribbonInsertPageBreak() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let range = editor.selectedRange()
        if editor.shouldChangeText(in: range, replacementString: "\u{000C}") {
            storage.replaceCharacters(in: range, with: NSAttributedString(string: "\u{000C}", attributes: editor.typingAttributes))
            editor.didChangeText()
            paginatedCanvas?.reconcilePages()
            paginatedCanvas?.focusPage(forCharacterLocation: range.location + 1)
        }
    }

    func ribbonInsertBlankPage() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let range = editor.selectedRange()
        if editor.shouldChangeText(in: range, replacementString: "\u{000C}\n\u{000C}") {
            storage.replaceCharacters(in: range, with: NSAttributedString(string: "\u{000C}\n\u{000C}", attributes: editor.typingAttributes))
            editor.didChangeText()
            paginatedCanvas?.reconcilePages()
            paginatedCanvas?.focusPage(forCharacterLocation: range.location + 1)
        }
    }

    func ribbonSelectDrawTool(_ tool: DrawingTool) { paginatedCanvas?.drawingTool = tool }
    func ribbonClearDrawings() { paginatedCanvas?.clearAllDrawings() }

    func ribbonChangePaperSize(_ index: Int) {
        let sizes: [(CGFloat, CGFloat)] = [(595.28, 841.89), (612, 792), (419.53, 595.28), (498.90, 708.66)]
        guard index >= 0, index < sizes.count, let canvas = paginatedCanvas else { return }
        var m = canvas.metrics
        m.width = sizes[index].0
        m.height = sizes[index].1
        canvas.updateMetrics(m)
        let factor = currentZoom * A4PageMetrics.displayScale
        hRuler?.paperWidth = m.effectiveWidth * factor
    }

    func ribbonToggleOrientation() {
        guard let canvas = paginatedCanvas else { return }
        var m = canvas.metrics
        m.landscape.toggle()
        canvas.updateMetrics(m)
        let factor = currentZoom * A4PageMetrics.displayScale
        hRuler?.paperWidth = m.effectiveWidth * factor
    }

    func ribbonChangePageMargins(_ index: Int) {
        guard let canvas = paginatedCanvas else { return }
        var m = canvas.metrics
        switch index {
        case 1: m.marginH = 36; m.marginV = 36
        case 2: m.marginH = 54; m.marginV = 72
        case 3: m.marginH = 108; m.marginV = 72
        default: m.marginH = 72; m.marginV = 72
        }
        canvas.updateMetrics(m)
        let factor = currentZoom * A4PageMetrics.displayScale
        hRuler?.leftMargin = m.marginH * factor
        hRuler?.rightMargin = m.marginH * factor
    }

    func ribbonChangePaperTint(_ index: Int) {
        let bg: NSColor = switch index {
        case 1: NSColor(srgbRed: 0.985, green: 0.965, blue: 0.90, alpha: 1)
        case 2: NSColor(srgbRed: 0.89, green: 0.945, blue: 0.89, alpha: 1)
        default: .white
        }
        paginatedCanvas?.updatePaperBackground(bg)
    }

    func ribbonSetIndentCm(left: Double?, right: Double?) {
        let ptPerCm: CGFloat = 28.35
        applyParagraphStyleImmediate { style in
            if let left {
                let pts = max(0, CGFloat(left) * ptPerCm)
                style.firstLineHeadIndent = pts
                style.headIndent = pts
            }
            if let right { style.tailIndent = -max(0, CGFloat(right) * ptPerCm) }
        }
        updateChangeCount(.changeDone)
    }

    func ribbonSetParagraphSpacingCm(before: Double?, after: Double?) {
        let ptPerCm: CGFloat = 28.35
        applyParagraphStyleImmediate { style in
            if let before { style.paragraphSpacingBefore = max(0, CGFloat(before) * ptPerCm) }
            if let after { style.paragraphSpacing = max(0, CGFloat(after) * ptPerCm) }
        }
        updateChangeCount(.changeDone)
    }

    func ribbonSetWatermark() {
        let alert = NSAlert()
        alert.messageText = "设置页面水印（显示在所有 A4 页面）"
        let field = NSTextField(string: paginatedCanvas?.watermarkText ?? "内部机密 · CAN WORD")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "清除水印")
        paginatedCanvas?.watermarkText = alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func ribbonInsertTOC() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let currentHeadings = RichMarkdownCodec.extractHeadings(from: storage)
        var lines = ["目录"]
        for item in currentHeadings { lines.append("\(String(repeating: "  ", count: max(0, item.level - 1)))• \(item.title)") }
        if currentHeadings.isEmpty { lines.append("（暂无标题，请先将段落设为标题 1–3）") }
        editor.insertText(lines.joined(separator: "\n") + "\n\n", replacementRange: editor.selectedRange())
    }

    func ribbonUpdateTOC() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let ns = storage.string as NSString
        let currentHeadings = RichMarkdownCodec.extractHeadings(from: storage)
        var lines = ["目录"]
        for item in currentHeadings { lines.append("\(String(repeating: "  ", count: max(0, item.level - 1)))• \(item.title)") }
        let replacement = lines.joined(separator: "\n") + "\n"
        let tocRange = ns.range(of: "目录\n")
        if tocRange.location != NSNotFound {
            var end = NSMaxRange(tocRange)
            while end < ns.length {
                let lineRange = ns.lineRange(for: NSRange(location: end, length: 0))
                if ns.substring(with: lineRange).trimmingCharacters(in: .whitespaces).hasPrefix("• ") { end = NSMaxRange(lineRange) } else { break }
            }
            let fullRange = NSRange(location: tocRange.location, length: end - tocRange.location)
            if editor.shouldChangeText(in: fullRange, replacementString: replacement) {
                storage.replaceCharacters(in: fullRange, with: replacement)
                editor.didChangeText()
            }
        } else { ribbonInsertTOC() }
    }

    func ribbonInsertFootnote() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let alert = NSAlert()
        alert.messageText = "插入脚注"
        let field = NSTextField(string: "")
        field.placeholderString = "输入脚注说明…"
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "插入")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let note = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        let existingCount = (storage.string.components(separatedBy: "[^").count - 1) + 1
        let marker = NSAttributedString(string: "[\(existingCount)]", attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .superscript: 1,
            .foregroundColor: NSColor.linkColor
        ])
        let range = editor.selectedRange()
        if editor.shouldChangeText(in: range, replacementString: marker.string) {
            storage.replaceCharacters(in: range, with: marker)
            storage.append(NSAttributedString(string: "\n[\(existingCount)] \(note)", attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.darkGray
            ]))
            editor.didChangeText()
        }
    }

    func ribbonInsertBookmark() {
        guard let editor = activeEditor else { return }
        let alert = NSAlert()
        alert.messageText = "插入书签"
        let field = NSTextField(string: "书签名称")
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "插入")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        editor.insertText("🔖[\(field.stringValue)]", replacementRange: editor.selectedRange())
    }

    func ribbonInsertCaption(kind: String) {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let count = (storage.string.components(separatedBy: "\(kind) ").count - 1) + 1
        let style = RichMarkdownCodec.defaultParagraphStyle(alignment: .center)
        let attr = NSAttributedString(string: "\n\(kind) \(count)：在此输入说明\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor.darkGray,
            .paragraphStyle: style
        ])
        let range = editor.selectedRange()
        if editor.shouldChangeText(in: range, replacementString: attr.string) {
            storage.replaceCharacters(in: range, with: attr)
            editor.didChangeText()
        }
    }

    func ribbonToggleTrackChanges() {
        trackChangesEnabled.toggle()
        ribbon?.setTrackChangesActive(trackChangesEnabled)
        guard let editor = activeEditor else { return }
        var attrs = editor.typingAttributes
        if trackChangesEnabled {
            attrs[.foregroundColor] = NSColor.systemGreen
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        } else {
            attrs[.foregroundColor] = RichMarkdownCodec.paperTextColor
            attrs.removeValue(forKey: .underlineStyle)
        }
        editor.typingAttributes = attrs
    }

    func ribbonAcceptAllChanges() {
        guard let storage = sharedStorage, storage.length > 0 else { return }
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.enumerateAttribute(.foregroundColor, in: full, options: []) { value, range, _ in
            if let color = value as? NSColor, color == NSColor.systemGreen {
                storage.addAttribute(.foregroundColor, value: RichMarkdownCodec.paperTextColor, range: range)
                storage.removeAttribute(.underlineStyle, range: range)
            }
        }
        storage.endEditing()
        trackChangesEnabled = false
        ribbon?.setTrackChangesActive(false)
        activeEditor?.typingAttributes = RichMarkdownCodec.defaultTypingAttributes()
        updateChangeCount(.changeDone)
    }

    func ribbonInsertComment() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let alert = NSAlert()
        alert.messageText = "插入批注"
        let field = NSTextField(string: "")
        field.placeholderString = "输入批注内容…"
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "插入")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let note = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        let range = editor.selectedRange()
        let selected = (editor.string as NSString).substring(with: range)
        let replacement = selected.isEmpty ? " [批注: \(note)] " : "\(selected) [批注: \(note)]"
        let attr = NSMutableAttributedString(string: replacement, attributes: editor.typingAttributes)
        let noteStart = (replacement as NSString).range(of: "[批注:")
        if noteStart.location != NSNotFound {
            let noteRange = NSRange(location: noteStart.location, length: (replacement as NSString).length - noteStart.location)
            attr.addAttributes([
                .backgroundColor: NSColor.systemYellow.withAlphaComponent(0.35),
                .foregroundColor: RichMarkdownCodec.paperTextColor
            ], range: noteRange)
        }
        if editor.shouldChangeText(in: range, replacementString: replacement) {
            storage.replaceCharacters(in: range, with: attr)
            editor.didChangeText()
        }
    }

    func ribbonNextComment() {
        guard let editor = activeEditor else { return }
        let ns = editor.string as NSString
        let start = min(ns.length, editor.selectedRange().upperBound)
        var hit = ns.range(of: "[批注:", options: [], range: NSRange(location: start, length: ns.length - start))
        if hit.location == NSNotFound && start > 0 {
            hit = ns.range(of: "[批注:", options: [], range: NSRange(location: 0, length: start))
        }
        if hit.location != NSNotFound {
            paginatedCanvas?.focusPage(forCharacterLocation: hit.location)
            activeEditor?.setSelectedRange(hit)
        }
    }

    func ribbonClearAllComments() {
        guard let storage = sharedStorage else { return }
        guard let regex = try? NSRegularExpression(pattern: " ?\\[批注:[^\\]]+\\] ?") else { return }
        let matches = regex.matches(in: storage.string, range: NSRange(location: 0, length: storage.length))
        guard !matches.isEmpty else { return }
        storage.beginEditing()
        for m in matches.reversed() { storage.deleteCharacters(in: m.range) }
        storage.endEditing()
        updateChangeCount(.changeDone)
    }

    func ribbonToggleReadOnly() {
        readOnlyLocked.toggle()
        paginatedCanvas?.setEditable(!readOnlyLocked)
        ribbon?.setReadOnlyActive(readOnlyLocked)
    }

    func ribbonRedactSelection() {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let range = editor.selectedRange()
        guard range.length > 0 else { return }
        let mask = String(repeating: "█", count: max(2, min(20, range.length)))
        if editor.shouldChangeText(in: range, replacementString: mask) {
            storage.replaceCharacters(in: range, with: mask)
            editor.didChangeText()
        }
    }

    func ribbonInspectSecurity() {
        let text = sharedStorage?.string ?? loadedText.withLock { $0 }
        let hasLinks = text.contains("http://") || text.contains("https://")
        let alert = NSAlert()
        alert.messageText = "文档安全检查"
        alert.informativeText = """
        • 只读锁定：\(readOnlyLocked ? "已开启" : "未开启")
        • 宏执行状态：已禁用（纯 Markdown 权威模型不执行宏）
        • 外部链接检测：\(hasLinks ? "包含外部 HTTP/HTTPS 链接" : "未发现外部链接")
        • 引擎模式：Rust 静态链接 FFI 进程内解析
        """
        alert.runModal()
    }

    func ribbonShowWordCount() {
        let text = sharedStorage.map { RichMarkdownCodec.markdown(from: $0) } ?? loadedText.withLock { $0 }
        let report = RustEngineFFI.analyzeMarkdown(text)
        let pages = paginatedCanvas?.pages.count ?? 1
        let chars = report?.chars ?? text.count
        let nonSpace = report?.nonWhitespaceChars ?? text.filter { !$0.isWhitespace }.count
        let blocks = report?.blocks ?? 0
        let us = report?.elapsedUs ?? 0
        let alert = NSAlert()
        alert.messageText = "字数与 Rust 内核统计"
        alert.informativeText = """
        A4 视口页数：\(pages) 页
        Rust 布局估算：\(report?.layout?.pageCount ?? pages) 页
        总字符数：\(chars)（非空白：\(nonSpace)）
        结构块数：\(blocks)
        Rust FFI 耗时：\(us) µs
        """
        alert.runModal()
    }

    func ribbonToggleSpellCheck() {
        let next = !(activeEditor?.isContinuousSpellCheckingEnabled ?? false)
        paginatedCanvas?.setContinuousSpellChecking(next)
    }

    func ribbonRunPlugin(_ manifest: CanWordPluginManifest) {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let range = editor.selectedRange()
        let selectionText = (editor.string as NSString).substring(with: range)
        let input = CanWordPluginInput(documentText: editor.string, selectionText: selectionText, filePath: fileURL?.path)
        Task {
            do {
                let output = try await PluginManager.shared.run(manifest, input: input)
                if let replace = output.replaceSelection, editor.shouldChangeText(in: range, replacementString: replace) {
                    storage.replaceCharacters(in: range, with: replace)
                    editor.didChangeText()
                } else if let insert = output.insertText, editor.shouldChangeText(in: range, replacementString: insert) {
                    storage.replaceCharacters(in: NSRange(location: range.location, length: 0), with: insert)
                    editor.didChangeText()
                } else if let append = output.appendText {
                    let end = NSRange(location: storage.length, length: 0)
                    if editor.shouldChangeText(in: end, replacementString: append) {
                        storage.replaceCharacters(in: end, with: append)
                        editor.didChangeText()
                    }
                }
                if let msg = output.message, !msg.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = manifest.name
                    alert.informativeText = msg
                    alert.runModal()
                }
            } catch {
                presentError(error)
            }
        }
    }

    func ribbonOpenPluginsFolder() {
        PluginManager.shared.ensureDirectoryAndSample()
        NSWorkspace.shared.open(PluginManager.shared.pluginsDirectory)
    }

    func ribbonRefreshPlugins() {
        ribbon?.reloadPlugins(PluginManager.shared.loadManifests())
    }

    // MARK: - Unified Export Panel (Single Entry Point!)

    @objc func exportWord() {
        guard !exporting else { return }
        if let anchor = exportToolbarButton, anchor.window != nil {
            let pop = ExportPopover { [weak self] choice in
                switch choice {
                case .docx: self?.exportAsDOCX()
                case .pdf: self?.exportAsPDF()
                case .markdown: self?.exportAsMarkdown()
                }
            }
            activeExportPopover = pop
            pop.show(relativeTo: anchor)
            return
        }
        guard let choice = ExportPanel.chooseFormat(window: paginatedCanvas?.window) else { return }
        switch choice {
        case .docx: exportAsDOCX()
        case .pdf: exportAsPDF()
        case .markdown: exportAsMarkdown()
        }
    }

    private func exportAsDOCX() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.canWordDOCX]
        panel.nameFieldStringValue = fileURL?.deletingPathExtension().lastPathComponent ?? displayName ?? "未命名"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let docURL = linkedAssetBaseURL ?? fileURL
        exporting = true
        let hud = ConversionProgressPanel(title: "正在导出 Word 文档", fileName: destination.lastPathComponent)
        hud.show()
        hud.update(progress: 0.2, stage: "正在序列化排版、字体与段落样式…")
        Task {
            defer {
                exporting = false
                hud.close()
            }
            do {
                let text = sharedStorage.map { RichMarkdownCodec.markdown(from: $0) } ?? loadedText.withLock { $0 }
                hud.update(progress: 0.55, stage: "Rust 引擎正在生成标准 OOXML (.docx)…")
                try await Backend().exportMarkdown(text, documentURL: docURL, to: destination)
                hud.update(progress: 1.0, stage: "导出完成")
            } catch {
                presentError(error)
            }
        }
    }

    private func exportAsPDF() {
        guard let canvas = paginatedCanvas else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = fileURL?.deletingPathExtension().lastPathComponent ?? "未命名"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do { try canvas.exportMultiPagePDF(to: destination) } catch { presentError(error) }
    }

    private func exportAsMarkdown() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.canWordMarkdown]
        panel.nameFieldStringValue = fileURL?.deletingPathExtension().lastPathComponent ?? "未命名"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let text = sharedStorage.map { RichMarkdownCodec.markdown(from: $0) } ?? loadedText.withLock { $0 }
        do { try Data(text.utf8).write(to: destination, options: .atomic) } catch { presentError(error) }
    }

    // MARK: - Helpers & Chrome

    private func setZoom(_ scale: CGFloat) {
        currentZoom = max(0.5, min(2.5, scale))
        let factor = currentZoom * A4PageMetrics.displayScale
        deskScroll?.magnification = factor
        paginatedCanvas?.layoutPages()
        let m = paginatedCanvas?.metrics ?? A4PageMetrics()
        hRuler?.paperWidth = m.effectiveWidth * factor
        hRuler?.leftMargin = m.marginH * factor
        hRuler?.rightMargin = m.marginH * factor
        zoomLabel?.stringValue = "\(Int((currentZoom * 100).rounded()))%"
    }

    @objc private func zoomOutStep() { setZoom(currentZoom - 0.15) }
    @objc private func zoomInStep() { setZoom(currentZoom + 0.15) }
    @objc private func zoomReset() { setZoom(1.0) }

    @objc func toggleFocusMode(_ sender: Any? = nil) {
        focusMode.toggle()
        ribbonHeightConstraint?.constant = focusMode ? 0 : 66
        ribbon?.isHidden = focusMode
    }

    private func applyFontTransform(_ transform: (NSFont) -> NSFont) {
        guard let editor = activeEditor else { return }
        let range = editor.selectedRange()
        if range.length == 0 {
            var attrs = editor.typingAttributes
            let old = (attrs[.font] as? NSFont) ?? NSFont.systemFont(ofSize: RichMarkdownCodec.defaultFontSize)
            attrs[.font] = transform(old)
            editor.typingAttributes = attrs
            return
        }
        guard let storage = sharedStorage else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range, options: []) { value, subrange, _ in
            let old = (value as? NSFont) ?? NSFont.systemFont(ofSize: RichMarkdownCodec.defaultFontSize)
            storage.addAttribute(.font, value: transform(old), range: subrange)
        }
        storage.endEditing()
        updateChangeCount(.changeDone)
        syncRibbonWithSelection()
    }

    private func toggleListPrefix(_ prefix: String) {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let ns = storage.string as NSString
        let lineRange = ns.lineRange(for: editor.selectedRange())
        let line = ns.substring(with: lineRange)
        let style = RichMarkdownCodec.defaultParagraphStyle()
        style.firstLineHeadIndent = 8
        style.headIndent = 26
        storage.beginEditing()
        if line.hasPrefix(prefix) {
            storage.replaceCharacters(in: NSRange(location: lineRange.location, length: (prefix as NSString).length), with: "")
            let updatedRange = (storage.string as NSString).lineRange(for: NSRange(location: lineRange.location, length: 0))
            storage.addAttribute(.paragraphStyle, value: RichMarkdownCodec.defaultParagraphStyle(), range: updatedRange)
        } else {
            storage.insert(NSAttributedString(string: prefix, attributes: editor.typingAttributes), at: lineRange.location)
            let updatedRange = (storage.string as NSString).lineRange(for: NSRange(location: lineRange.location, length: 0))
            storage.addAttribute(.paragraphStyle, value: style, range: updatedRange)
        }
        storage.endEditing()
        editor.didChangeText()
    }

    private func insertImage(from url: URL) {
        let baseDir = (linkedAssetBaseURL ?? fileURL)?.deletingLastPathComponent()
        Task.detached(priority: .userInitiated) {
            let decoded = await MainActor.run { RichMarkdownCodec.decodeFastImage(from: url) }
            guard let image = decoded else { return }
            let alt = url.deletingPathExtension().lastPathComponent
            let storedPath: String
            if let baseDir {
                let assetsDir = baseDir.appendingPathComponent("assets", isDirectory: true)
                let dest = assetsDir.appendingPathComponent(url.lastPathComponent)
                if (try? FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)) != nil {
                    if !FileManager.default.fileExists(atPath: dest.path) { try? FileManager.default.copyItem(at: url, to: dest) }
                    storedPath = "assets/\(url.lastPathComponent)"
                } else { storedPath = url.path }
            } else { storedPath = url.path }
            await MainActor.run { self.insertAttachment(image: image, alt: alt, sourcePath: storedPath) }
        }
    }

    private func insertPastedImage(_ image: NSImage) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("CanWord-Pasted", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let dest = tempDir.appendingPathComponent("pasted-\(Int(Date().timeIntervalSince1970)).png")
        if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: dest)
        }
        insertAttachment(image: image, alt: "图片", sourcePath: dest.path)
    }

    private func insertCopiedImage(alt: String, sourcePath: String, fraction: CGFloat) {
        let baseDir = (linkedAssetBaseURL ?? fileURL)?.deletingLastPathComponent()
        guard let url = RichMarkdownCodec.resolveImageURL(sourcePath, baseDir: baseDir),
              let image = RichMarkdownCodec.decodeFastImage(from: url) else { return }
        insertAttachment(image: image, alt: alt, sourcePath: sourcePath, fraction: fraction)
    }

    private func insertAttachment(image: NSImage, alt: String, sourcePath: String, fraction: CGFloat = 0.75) {
        guard let editor = activeEditor, let storage = sharedStorage else { return }
        let maxW = paginatedCanvas?.metrics.contentWidth ?? 600
        let attachment = MarkdownImageAttachment(image: image, alt: alt, sourcePath: sourcePath, maxWidth: maxW)
        attachment.applyWidth(maxContainerWidth: maxW, fraction: fraction)
        let attr = NSMutableAttributedString(attachment: attachment)
        let range = editor.selectedRange()
        let ns = storage.string as NSString
        if range.location > 0 && ns.character(at: range.location - 1) != 0x0A {
            attr.insert(NSAttributedString(string: "\n", attributes: editor.typingAttributes), at: 0)
        }
        attr.append(NSAttributedString(string: "\n", attributes: editor.typingAttributes))
        if editor.shouldChangeText(in: range, replacementString: attr.string) {
            storage.replaceCharacters(in: range, with: attr)
            editor.didChangeText()
            editor.setSelectedRange(NSRange(location: range.location + attr.length, length: 0))
            updateChangeCount(.changeDone)
            scheduleStatsRefresh()
        }
    }

    private func makeNoticeBanner() -> NSView {
        let bar = ThemeSurfaceView(role: .notice)
        bar.translatesAutoresizingMaskIntoConstraints = false
        self.noticeBanner = bar

        let label = NSTextField(labelWithString: conversionNotice ?? "")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = NSButton(title: "知道了", target: self, action: #selector(dismissNoticeBanner))
        closeBtn.bezelStyle = .accessoryBarAction
        closeBtn.controlSize = .small
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        bar.addSubview(label)
        bar.addSubview(closeBtn)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            label.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            closeBtn.centerYAnchor.constraint(equalTo: bar.centerYAnchor)
        ])
        return bar
    }

    @objc private func dismissNoticeBanner() {
        noticeBanner?.isHidden = true
        noticeHeightConstraint?.constant = 0
    }

    private func makeStatusBar() -> NSView {
        let bar = ThemeSurfaceView(role: .ribbon)
        bar.translatesAutoresizingMaskIntoConstraints = false

        let border = NSView()
        border.wantsLayer = true
        border.layer?.backgroundColor = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.08).cgColor
        border.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        self.statusLabel = label

        let hint = NSTextField(labelWithString: "⌘\\ 固定侧栏 · 鼠标贴近左缘轻滑呼出")
        hint.font = .systemFont(ofSize: 10.5)
        hint.textColor = .tertiaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false

        let zoomOutBtn = NSButton(title: "−", target: self, action: #selector(zoomOutStep))
        zoomOutBtn.bezelStyle = .accessoryBarAction
        zoomOutBtn.controlSize = .small
        let zoom = NSTextField(labelWithString: "100%")
        zoom.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        zoom.textColor = .secondaryLabelColor
        zoom.alignment = .center
        self.zoomLabel = zoom
        let zoomInBtn = NSButton(title: "+", target: self, action: #selector(zoomInStep))
        zoomInBtn.bezelStyle = .accessoryBarAction
        zoomInBtn.controlSize = .small
        let zoomResetBtn = NSButton(title: "100%", target: self, action: #selector(zoomReset))
        zoomResetBtn.bezelStyle = .accessoryBarAction
        zoomResetBtn.controlSize = .small

        let zoomStack = NSStackView(views: [zoomOutBtn, zoom, zoomInBtn, zoomResetBtn])
        zoomStack.orientation = .horizontal
        zoomStack.spacing = 4
        zoomStack.translatesAutoresizingMaskIntoConstraints = false

        bar.addSubview(border)
        bar.addSubview(label)
        bar.addSubview(hint)
        bar.addSubview(zoomStack)
        NSLayoutConstraint.activate([
            border.topAnchor.constraint(equalTo: bar.topAnchor),
            border.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            border.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            border.heightAnchor.constraint(equalToConstant: 1),
            label.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            label.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            hint.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            hint.centerXAnchor.constraint(equalTo: bar.centerXAnchor),
            zoom.widthAnchor.constraint(equalToConstant: 40),
            zoomStack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            zoomStack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -12)
        ])
        return bar
    }

    func textDidChange(_ notification: Notification) {
        updateChangeCount(.changeDone)
        let caret = (notification.object as? NSTextView)?.selectedRange().location
            ?? activeEditor?.selectedRange().location ?? 0
        paginatedCanvas?.handleTextEdited(caretLocation: caret)
        scheduleStatsRefresh()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        syncRibbonWithSelection()
    }

    private func syncRibbonWithSelection() {
        guard let editor = activeEditor, let ribbon else { return }
        let attrs: [NSAttributedString.Key: Any]
        let range = editor.selectedRange()
        if let storage = sharedStorage, storage.length > 0 {
            attrs = storage.attributes(at: min(range.location, storage.length - 1), effectiveRange: nil)
        } else {
            attrs = editor.typingAttributes
        }
        if let font = attrs[.font] as? NSFont {
            let traits = NSFontManager.shared.traits(of: font)
            ribbon.boldButton?.state = traits.contains(.boldFontMask) ? .on : .off
            ribbon.italicButton?.state = traits.contains(.italicFontMask) ? .on : .off
            let pt = font.pointSize
            ribbon.sizeCombo?.stringValue = pt == floor(pt) ? "\(Int(pt))" : String(format: "%.1f", pt)
            if let family = font.familyName, ribbon.fontPopup?.item(withTitle: family) != nil {
                ribbon.fontPopup?.selectItem(withTitle: family)
            } else {
                ribbon.fontPopup?.selectItem(at: 0)
            }
        }
        ribbon.underlineButton?.state = (attrs[.underlineStyle] as? Int ?? 0) != 0 ? .on : .off
        ribbon.strikeButton?.state = (attrs[.strikethroughStyle] as? Int ?? 0) != 0 ? .on : .off
        if let fg = attrs[.foregroundColor] as? NSColor {
            ribbon.textColorButton?.indicatorColor = fg
        }
        if let bg = attrs[.backgroundColor] as? NSColor {
            ribbon.highlightColorButton?.indicatorColor = bg.withAlphaComponent(0.85)
        } else {
            ribbon.highlightColorButton?.indicatorColor = NSColor.systemYellow.withAlphaComponent(0.7)
        }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

    private func refreshStatusFast() {
        let storage = sharedStorage
        let nsLength = (storage?.string as NSString?)?.length ?? (loadedText.withLock { $0 } as NSString).length
        let pageCount = paginatedCanvas?.pages.count ?? 1
        if paginatedCanvas?.isPaginatingInBackground == true {
            statusLabel?.stringValue = "A4 分页 · 正在后台续排（已排 \(pageCount) 页） · \(nsLength) 字符"
        } else {
            statusLabel?.stringValue = "A4 分页 · 共 \(pageCount) 页 · \(nsLength) 字符"
        }
    }

    private func scheduleStatsRefresh() {
        refreshStatusFast()
        statsWorkItem?.cancel()
        rustIdleWorkItem?.cancel()

        let outlineItem = DispatchWorkItem { [weak self] in
            guard let self, self.sidebarExpanded, let storage = self.sharedStorage, storage.length <= 128 * 1024 else { return }
            let extracted = RichMarkdownCodec.extractHeadings(from: storage)
            self.sidebar?.updateHeadings(extracted)
            if let canvas = self.paginatedCanvas {
                self.sidebar?.updatePages(canvas.pageSummaries())
            }
        }
        statsWorkItem = outlineItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: outlineItem)

        // Heavy Rust FFI full-document analysis runs only after 2.0s idle (zero typing overhead!)
        let rustItem = DispatchWorkItem { [weak self] in
            guard let self, let storage = self.sharedStorage, storage.length <= 32 * 1024 else { return }
            let nsLength = storage.length
            let pageCount = self.paginatedCanvas?.pages.count ?? 1
            let md = RichMarkdownCodec.markdown(from: storage)
            Task.detached(priority: .utility) {
                let report = RustEngineFFI.analyzeMarkdown(md)
                await MainActor.run { [weak self] in
                    let us = report?.elapsedUs ?? 0
                    self?.statusLabel?.stringValue = "A4 分页 · 共 \(pageCount) 页 · \(nsLength) 字符 · Rust FFI \(us) µs"
                }
            }
        }
        rustIdleWorkItem = rustItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: rustItem)
    }

    private func refreshOutlineAndStats() {
        refreshStatusFast()
        guard sidebarExpanded else { return }
        if let storage = sharedStorage, storage.length <= 128 * 1024 {
            sidebar?.updateHeadings(RichMarkdownCodec.extractHeadings(from: storage))
        }
        if let canvas = paginatedCanvas {
            sidebar?.updatePages(canvas.pageSummaries())
        }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .docSwitcher, .newDocQuick, .flexibleSpace, .ribbonTabs, .toggleFocus, .saveWriting, .exportUnified]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .docSwitcher, .newDocQuick, .flexibleSpace, .ribbonTabs, .flexibleSpace, .toggleFocus, .saveWriting, .exportUnified]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.target = self
        switch identifier {
        case .toggleSidebar:
            item.label = "侧栏"
            item.toolTip = "切换侧栏 (⌘\\)"
            item.image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: "切换侧栏")
            item.action = #selector(toggleSidebar(_:))
        case .docSwitcher:
            item.label = "文档"
            let btn = NSButton(frame: NSRect(x: 0, y: 0, width: 128, height: 26))
            btn.bezelStyle = .texturedRounded
            btn.title = "\(displayName ?? "未命名") ▾"
            btn.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
            btn.imagePosition = .imageLeading
            btn.font = .systemFont(ofSize: 12, weight: .medium)
            btn.lineBreakMode = .byTruncatingMiddle
            btn.toolTip = "切换已打开文档或最近文件"
            btn.target = self
            btn.action = #selector(showDocSwitcher(_:))
            self.docSwitcherButton = btn
            item.view = btn
        case .newDocQuick:
            item.label = "新建"
            item.toolTip = "新建空白文档 (⌘N)"
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "新建文档")
            item.action = #selector(NSDocumentController.newDocument(_:))
            item.target = NSDocumentController.shared
        case .ribbonTabs:
            item.label = "功能区"
            if let seg = ribbon?.makeTitlebarTabControl() {
                item.view = seg
            }
        case .toggleFocus:
            item.label = "专注"
            item.toolTip = "专注模式"
            item.image = NSImage(systemSymbolName: "rectangle.expand.vertical", accessibilityDescription: "专注模式")
            item.action = #selector(toggleFocusMode(_:))
        case .saveWriting:
            item.label = "保存"
            item.toolTip = "保存 (⌘S)"
            item.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "保存")
            item.action = #selector(NSDocument.save(_:))
        case .exportUnified:
            item.label = "导出"
            let btn = NSButton(frame: NSRect(x: 0, y: 0, width: 66, height: 26))
            btn.bezelStyle = .texturedRounded
            btn.title = "导出"
            btn.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "导出文档")
            btn.imagePosition = .imageLeading
            btn.font = .systemFont(ofSize: 12, weight: .medium)
            btn.toolTip = "导出为 Word / PDF / Markdown (⌘⇧E)"
            btn.target = self
            btn.action = #selector(exportWord)
            self.exportToolbarButton = btn
            item.view = btn
        default:
            return nil
        }
        return item
    }

    #if DEBUG
    var testEditor: NSTextView? { paginatedCanvas?.firstEditor }
    #endif
}

private extension NSToolbarItem.Identifier {
    static let toggleSidebar = Self("ToggleSidebar")
    static let docSwitcher = Self("DocSwitcher")
    static let newDocQuick = Self("NewDocQuick")
    static let ribbonTabs = Self("RibbonTabs")
    static let toggleFocus = Self("ToggleFocus")
    static let saveWriting = Self("SaveWriting")
    static let exportUnified = Self("ExportUnified")
}
