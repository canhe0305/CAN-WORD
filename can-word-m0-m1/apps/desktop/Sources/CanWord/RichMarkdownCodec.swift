import AppKit
import ImageIO

extension NSAttributedString.Key {
    static let canWordHeadingLevel = NSAttributedString.Key("org.canword.headingLevel")
    static let canWordParagraphBox = NSAttributedString.Key("org.canword.paragraphBox")
}

final class CanWordParagraphBox: NSObject {
    struct Edge {
        let widthPt: CGFloat
        let color: NSColor
    }
    let backgroundColor: NSColor?
    let top: Edge?
    let bottom: Edge?
    let left: Edge?
    let right: Edge?

    init(backgroundColor: NSColor?, top: Edge?, bottom: Edge?, left: Edge?, right: Edge?) {
        self.backgroundColor = backgroundColor
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }
}

struct OutlineHeading: Identifiable, Hashable, Sendable {
    let id: Int
    let level: Int
    let title: String
    let location: Int
}

final class MarkdownImageAttachment: NSTextAttachment {
    let alt: String
    let sourcePath: String
    var naturalSize: CGSize
    var widthFraction: CGFloat = 1.0

    init(image: NSImage, alt: String, sourcePath: String, maxWidth: CGFloat = 451) {
        self.alt = alt
        self.sourcePath = sourcePath
        self.naturalSize = image.size
        super.init(data: nil, ofType: nil)
        self.image = image
        applyWidth(maxContainerWidth: maxWidth, fraction: 0.75)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyWidth(maxContainerWidth: CGFloat, fraction: CGFloat) {
        widthFraction = max(0.15, min(1.0, fraction))
        guard naturalSize.width > 0 && naturalSize.height > 0 else { return }
        let targetWidth = min(naturalSize.width, maxContainerWidth * widthFraction)
        let targetHeight = naturalSize.height * (targetWidth / naturalSize.width)
        self.bounds = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
    }

    var markdownSyntax: String {
        let pct = Int((widthFraction * 100).rounded())
        if pct < 100 && pct != 75 {
            return "![\(alt)](\(sourcePath)){width=\(pct)%}"
        }
        return "![\(alt)](\(sourcePath))"
    }
}

@MainActor
enum RichMarkdownCodec {
    static let defaultFontSize: CGFloat = 12

    static func defaultParagraphStyle(alignment: NSTextAlignment = .left,
                                      lineSpacingMultiple: CGFloat = 1.38,
                                      paragraphSpacing: CGFloat = 6,
                                      paragraphSpacingBefore: CGFloat = 0) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineHeightMultiple = lineSpacingMultiple
        style.paragraphSpacing = paragraphSpacing
        style.paragraphSpacingBefore = paragraphSpacingBefore
        return style
    }

    static let paperTextColor = NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
    static let paperQuoteColor = NSColor(srgbRed: 0.35, green: 0.38, blue: 0.42, alpha: 1.0)
    static let paperLinkColor = NSColor(srgbRed: 0x05 / 255.0, green: 0x63 / 255.0, blue: 0xC1 / 255.0, alpha: 1.0)
    static let paperCodeBgColor = NSColor(srgbRed: 0.94, green: 0.95, blue: 0.96, alpha: 1.0)

    static func defaultTypingAttributes(fontName: String? = nil, size: CGFloat = defaultFontSize) -> [NSAttributedString.Key: Any] {
        [
            .font: makeFont(name: fontName, size: size, bold: false, italic: false),
            .foregroundColor: paperTextColor,
            .paragraphStyle: defaultParagraphStyle()
        ]
    }

    private static let installedFamilies: Set<String> = Set(NSFontManager.shared.availableFontFamilies)
    private static var fontAliasCache = [String: String]()

    /// Maps Windows / Microsoft Word / WPS CJK & Western font names to installed macOS font families.
    static func resolveOfficeFontFamily(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cached = fontAliasCache[trimmed] { return cached }
        if installedFamilies.contains(trimmed) {
            fontAliasCache[trimmed] = trimmed
            return trimmed
        }
        let lower = trimmed.lowercased()
        let candidates: [String]
        if lower.contains("simsun") || lower.contains("nsimsun") || trimmed.contains("宋体") || trimmed.contains("宋體") || trimmed.contains("书宋") || trimmed.contains("标宋") || lower.contains("stsong") || lower.contains("songti") {
            candidates = ["Songti SC", "STSong", "Songti TC", "PingFang SC"]
        } else if lower.contains("zhongsong") || trimmed.contains("中宋") || trimmed.contains("华文中宋") {
            candidates = ["STZhongsong", "Songti SC", "STSong"]
        } else if lower.contains("fangsong") || trimmed.contains("仿宋") {
            candidates = ["STFangsong", "FangSong", "Songti SC"]
        } else if lower.contains("kaiti") || trimmed.contains("楷体") || trimmed.contains("楷體") || lower.contains("stkaiti") {
            candidates = ["Kaiti SC", "STKaiti", "Kaiti TC", "Songti SC"]
        } else if lower.contains("yahei") || trimmed.contains("雅黑") || lower.contains("dengxian") || trimmed.contains("等线") || trimmed.contains("苹方") || lower.contains("pingfang") {
            candidates = ["PingFang SC", "Hiragino Sans GB", "Heiti SC"]
        } else if lower.contains("source han serif") || lower.contains("noto serif") || trimmed.contains("思源宋体") {
            candidates = ["Source Han Serif SC", "Noto Serif CJK SC", "Songti SC", "STSong"]
        } else if lower.contains("source han sans") || lower.contains("noto sans") || trimmed.contains("思源黑体") {
            candidates = ["Source Han Sans SC", "Noto Sans CJK SC", "PingFang SC", "Heiti SC"]
        } else if lower.contains("simhei") || trimmed.contains("黑体") || trimmed.contains("黑體") || trimmed.contains("黑") || lower.contains("stheiti") || lower.contains("heiti") {
            candidates = ["Heiti SC", "STHeiti", "PingFang SC"]
        } else if lower.contains("times") {
            candidates = ["Times New Roman", "Times", "Georgia"]
        } else if lower.contains("calibri") || lower.contains("aptos") || lower.contains("segoe") {
            candidates = ["Helvetica Neue", "Arial", "PingFang SC"]
        } else if lower.contains("cambria") || lower.contains("garamond") {
            candidates = ["Georgia", "Times New Roman", "Palatino"]
        } else if lower.contains("consolas") || lower.contains("courier") {
            candidates = ["Menlo", "Courier New", "Monaco"]
        } else {
            candidates = [trimmed]
        }
        let resolved = candidates.first(where: { installedFamilies.contains($0) }) ?? trimmed
        fontAliasCache[trimmed] = resolved
        return resolved
    }

    private static func fontNameImpliesBold(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return raw.contains("大黑") || raw.contains("粗黑") || raw.contains("特黑")
            || raw.contains("粗宋") || raw.contains("小标宋") || raw.contains("粗体")
            || lower.contains("heavy") || lower.contains("black") || lower.contains("bold")
    }

    static func convertToBold(_ font: NSFont) -> NSFont {
        let converted = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        if converted.fontName != font.fontName {
            return converted
        }
        if let fam = font.familyName,
           let weighted = NSFontManager.shared.font(withFamily: fam, traits: .boldFontMask, weight: 9, size: font.pointSize),
           weighted.fontName != font.fontName {
            return weighted
        }
        if font.familyName == "Heiti SC" || font.fontName.contains("Heiti") {
            if let medium = NSFont(name: "STHeitiSC-Medium", size: font.pointSize) {
                return medium
            }
        }
        return converted
    }

    private struct FontCacheKey: Hashable {
        let family: String
        let halfPt: Int
        let bold: Bool
        let italic: Bool
    }
    private static var fontCache = [FontCacheKey: NSFont]()
    private static var colorCache = [UInt32: NSColor]()

    static func makeFont(name: String?, size: CGFloat, bold: Bool, italic: Bool) -> NSFont {
        let halfPt = Int((size * 2.0).rounded())
        // Never pass private system family names (e.g. ".AppleSystemUIFont") into NSFontDescriptor
        let cleanName: String? = name.flatMap { raw in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t.isEmpty || t.hasPrefix(".")) ? nil : t
        }
        let impliedBold = cleanName.map(fontNameImpliesBold) ?? false
        let wantBold = bold || impliedBold
        let mapped = cleanName.map(resolveOfficeFontFamily) ?? ""
        let key = FontCacheKey(family: mapped, halfPt: halfPt, bold: wantBold, italic: italic)
        if let cached = fontCache[key] {
            return cached
        }
        var font: NSFont
        if !mapped.isEmpty {
            let desc = NSFontDescriptor(fontAttributes: [.family: mapped])
            font = NSFont(descriptor: desc, size: size) ?? NSFont(name: mapped, size: size) ?? NSFont.systemFont(ofSize: size)
        } else {
            font = NSFont.systemFont(ofSize: size, weight: wantBold ? .bold : .regular)
        }
        if wantBold {
            font = convertToBold(font)
        }
        if italic {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        fontCache[key] = font
        return font
    }

    /// Fast CGImageSource thumbnail decode so 24MP photos load in <15ms with bounded memory.
    static func decodeFastImage(from url: URL, maxPixelSize: CGFloat = 1600) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSImage(contentsOf: url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return NSImage(contentsOf: url)
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    struct ParagraphBorderSpec {
        var widthPt: CGFloat
        var color: NSColor
    }

    struct ParagraphStyleOverride {
        var align: NSTextAlignment?
        var line: CGFloat?
        var linePt: CGFloat?
        var before: CGFloat?
        var after: CGFloat?
        var first: CGFloat?
        var hang: CGFloat?
        var left: CGFloat?
        var right: CGFloat?
        var pbg: NSColor?
        var borderTop: ParagraphBorderSpec?
        var borderBottom: ParagraphBorderSpec?
        var borderLeft: ParagraphBorderSpec?
        var borderRight: ParagraphBorderSpec?
    }

    struct TableCellMeta {
        var colSpan: Int = 1
        var rowSpan: Int = 1
        var bg: NSColor?
    }

    struct TableStyleMeta {
        var colsPct: [CGFloat]?
        var borderColor: NSColor?
        var cells: [String: TableCellMeta] = [:]
    }

    static func attributedStringAsync(
        fromMarkdown markdown: String,
        baseURL: URL?,
        defaultDocGridLinePt: CGFloat? = nil,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = markdown.components(separatedBy: "\n")
        let baseDir = baseURL?.deletingLastPathComponent()
        let total = max(1, lines.count)

        var i = skipYAMLFrontmatter(lines: lines)
        var pendingPStyle: ParagraphStyleOverride?
        var pendingTableMeta: TableStyleMeta?
        var processedSinceYield = 0

        while i < lines.count {
            let step = appendNextParsedUnit(
                lines: lines,
                index: i,
                baseDir: baseDir,
                defaultDocGridLinePt: defaultDocGridLinePt,
                pendingPStyle: &pendingPStyle,
                pendingTableMeta: &pendingTableMeta,
                into: result
            )
            i = step
            processedSinceYield += 1
            if processedSinceYield >= 240 {
                processedSinceYield = 0
                onProgress(Double(i) / Double(total))
                await Task.yield()
            }
        }
        onProgress(1.0)
        return result
    }

    static func attributedString(
        fromMarkdown markdown: String,
        baseURL: URL?,
        defaultDocGridLinePt: CGFloat? = nil
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let lines = markdown.components(separatedBy: "\n")
        let baseDir = baseURL?.deletingLastPathComponent()

        var i = skipYAMLFrontmatter(lines: lines)
        var pendingPStyle: ParagraphStyleOverride?
        var pendingTableMeta: TableStyleMeta?
        while i < lines.count {
            i = appendNextParsedUnit(
                lines: lines,
                index: i,
                baseDir: baseDir,
                defaultDocGridLinePt: defaultDocGridLinePt,
                pendingPStyle: &pendingPStyle,
                pendingTableMeta: &pendingTableMeta,
                into: result
            )
        }
        return result
    }

    private static func skipYAMLFrontmatter(lines: [String]) -> Int {
        guard lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) == "---" else { return 0 }
        var j = 1
        while j < lines.count {
            if lines[j].trimmingCharacters(in: .whitespacesAndNewlines) == "---" {
                var next = j + 1
                while next < lines.count && lines[next].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    next += 1
                }
                return next
            }
            j += 1
        }
        return 0
    }

    private static func appendNextParsedUnit(
        lines: [String],
        index startIdx: Int,
        baseDir: URL?,
        defaultDocGridLinePt: CGFloat?,
        pendingPStyle: inout ParagraphStyleOverride?,
        pendingTableMeta: inout TableStyleMeta?,
        into result: NSMutableAttributedString
    ) -> Int {
        var i = startIdx
        let rawLine = lines[i]
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix("<!-- can:id="), trimmed.hasSuffix(" -->") {
            return i + 1
        }
        if trimmed.hasPrefix("::opaque["), trimmed.hasSuffix("]") {
            return i + 1
        }
        if trimmed.hasPrefix("<!-- can:p "), trimmed.hasSuffix(" -->") {
            let spec = String(trimmed.dropFirst("<!-- can:p ".count).dropLast(" -->".count))
            pendingPStyle = parseParagraphComment(spec)
            return i + 1
        }
        if trimmed.hasPrefix("<!-- can:tbl "), trimmed.hasSuffix(" -->") {
            let spec = String(trimmed.dropFirst("<!-- can:tbl ".count).dropLast(" -->".count))
            pendingTableMeta = parseTableComment(spec)
            return i + 1
        }
        if trimmed == "::pagebreak" {
            pendingPStyle = nil
            pendingTableMeta = nil
            result.append(NSAttributedString(string: "\u{000C}", attributes: defaultTypingAttributes()))
            return i + 1
        }

        // Detect GFM table block
        if trimmed.hasPrefix("|"),
           i + 1 < lines.count,
           isGFMSeparatorLine(lines[i + 1]) {
            pendingPStyle = nil
            let tableMeta = pendingTableMeta
            pendingTableMeta = nil
            var tableRows = [[String]]()
            tableRows.append(parseGFMCells(line))
            i += 2
            while i < lines.count {
                let rowLine = lines[i].hasSuffix("\r") ? String(lines[i].dropLast()) : lines[i]
                if rowLine.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    tableRows.append(parseGFMCells(rowLine))
                    i += 1
                } else {
                    break
                }
            }
            result.append(buildAttributedTable(rows: tableRows, meta: tableMeta, baseDir: baseDir))
            return i
        }
        pendingTableMeta = nil

        if trimmed == "---" || trimmed == "***" {
            pendingPStyle = nil
            let hrStyle = defaultParagraphStyle(alignment: .center, lineSpacingMultiple: 1.0, paragraphSpacing: 8, paragraphSpacingBefore: 2)
            let hr = NSAttributedString(
                string: String(repeating: "─", count: 46),
                attributes: [
                    .font: NSFont.systemFont(ofSize: 9.8, weight: .medium),
                    .foregroundColor: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0),
                    .paragraphStyle: hrStyle
                ]
            )
            result.append(hr)
            if i + 1 < lines.count {
                result.append(NSAttributedString(string: "\n", attributes: defaultTypingAttributes()))
            }
            return i + 1
        }

        let attrLine = parseLine(line, baseDir: baseDir, overrideStyle: pendingPStyle, defaultDocGridLinePt: defaultDocGridLinePt)
        pendingPStyle = nil
        result.append(attrLine)
        if i + 1 < lines.count {
            var nlAttrs: [NSAttributedString.Key: Any] = attrLine.length > 0
                ? attrLine.attributes(at: attrLine.length - 1, effectiveRange: nil)
                : defaultTypingAttributes()
            // Never copy .backgroundColor onto "\n" — otherwise AppKit paints shading all the way to the right margin!
            nlAttrs.removeValue(forKey: .backgroundColor)
            result.append(NSAttributedString(string: "\n", attributes: nlAttrs))
        }
        return i + 1
    }

    private static func isGFMSeparatorLine(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("|") && trimmed.contains("-") else { return false }
        return trimmed.allSatisfy { $0 == "|" || $0 == "-" || $0 == ":" || $0 == " " }
    }

    private static func parseGFMCells(_ line: String) -> [String] {
        var parts = line.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        if parts.first?.isEmpty == true { parts.removeFirst() }
        if parts.last?.isEmpty == true { parts.removeLast() }
        return parts
    }

    private static func parseTableComment(_ spec: String) -> TableStyleMeta {
        var meta = TableStyleMeta()
        for pair in spec.split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let k = kv[0].trimmingCharacters(in: .whitespaces)
            let v = kv[1].trimmingCharacters(in: .whitespaces)
            switch k {
            case "cols":
                let nums = v.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.filter { $0 > 0 }
                if !nums.isEmpty {
                    let sum = nums.reduce(0, +)
                    meta.colsPct = nums.map { CGFloat(($0 / sum) * 100.0) }
                }
            case "bdr":
                meta.borderColor = parseSRGBColor("#" + v.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
            case "cells":
                for entry in v.split(separator: "|") {
                    let parts = entry.split(separator: ":", omittingEmptySubsequences: false)
                    guard parts.count >= 3 else { continue }
                    let coord = parts[0].split(separator: ",")
                    guard coord.count == 2,
                          let r = Int(coord[0].trimmingCharacters(in: .whitespaces)),
                          let c = Int(coord[1].trimmingCharacters(in: .whitespaces)),
                          let cs = Int(parts[1].trimmingCharacters(in: .whitespaces)),
                          let rs = Int(parts[2].trimmingCharacters(in: .whitespaces)) else { continue }
                    var bg: NSColor?
                    if parts.count >= 4 {
                        let hex = parts[3].trimmingCharacters(in: CharacterSet(charactersIn: "# "))
                        if hex.count == 6 { bg = parseSRGBColor("#" + hex) }
                    }
                    meta.cells["\(r),\(c)"] = TableCellMeta(colSpan: max(1, cs), rowSpan: max(0, rs), bg: bg)
                }
            default: break
            }
        }
        return meta
    }

    private static func buildAttributedTable(rows: [[String]], meta: TableStyleMeta?, baseDir: URL?) -> NSAttributedString {
        let colCount = max(1, rows.map(\.count).max() ?? 1)
        let table = NSTextTable()
        table.numberOfColumns = colCount
        table.collapsesBorders = true
        table.setContentWidth(100, type: .percentageValueType)
        let colPcts: [CGFloat] = if let custom = meta?.colsPct, custom.count == colCount {
            custom
        } else {
            Array(repeating: 100.0 / CGFloat(colCount), count: colCount)
        }
        let borderColor = meta?.borderColor ?? NSColor(srgbRed: 0.72, green: 0.74, blue: 0.78, alpha: 1)
        let defaultHeaderBg = NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1)
        let hasCustomCells = !(meta?.cells.isEmpty ?? true)

        let output = NSMutableAttributedString()
        for (rIdx, row) in rows.enumerated() {
            var col = 0
            while col < colCount {
                let cellMeta = meta?.cells["\(rIdx),\(col)"]
                let cSpan = min(max(1, cellMeta?.colSpan ?? 1), colCount - col)
                let rSpan = cellMeta?.rowSpan ?? 1
                // Skip vMerge continuation placeholder cells (covered by an upper cell's rowSpan)
                if rSpan == 0 {
                    col += cSpan
                    continue
                }
                let effectiveRowSpan = min(max(1, rSpan), max(1, rows.count - rIdx))
                let block = NSTextTableBlock(
                    table: table,
                    startingRow: rIdx,
                    rowSpan: effectiveRowSpan,
                    startingColumn: col,
                    columnSpan: cSpan
                )
                let spanWidthPct = colPcts[col..<(col + cSpan)].reduce(0, +)
                block.setContentWidth(spanWidthPct, type: .percentageValueType)
                block.setWidth(0.75, type: .absoluteValueType, for: .border)
                block.setBorderColor(borderColor)
                block.setWidth(6, type: .absoluteValueType, for: .padding)
                if let bg = cellMeta?.bg {
                    block.backgroundColor = bg
                } else {
                    block.backgroundColor = (!hasCustomCells && rIdx == 0) ? defaultHeaderBg : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                }
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.lineHeightMultiple = 1.25
                let cellText = (col < row.count ? row[col] : "")
                let font = makeFont(name: nil, size: 10.5, bold: !hasCustomCells && rIdx == 0, italic: false)
                let defaultFg = (cellMeta?.bg.map(isDarkSRGB) == true)
                    ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                    : paperTextColor
                let cellAttr = parseInline(cellText.isEmpty ? " " : cellText, baseFont: font, color: defaultFg, paragraphStyle: style, baseDir: baseDir)
                output.append(cellAttr)
                output.append(NSAttributedString(string: "\n", attributes: [
                    .font: font,
                    .foregroundColor: defaultFg,
                    .paragraphStyle: style
                ]))
                col += cSpan
            }
        }
        return output
    }

    private static func parseParagraphComment(_ spec: String) -> ParagraphStyleOverride {
        var o = ParagraphStyleOverride()
        for pair in spec.split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let k = kv[0].trimmingCharacters(in: .whitespaces)
            let v = kv[1].trimmingCharacters(in: .whitespaces)
            switch k {
            case "align":
                switch v {
                case "left": o.align = .left
                case "center": o.align = .center
                case "right": o.align = .right
                case "both", "justify": o.align = .justified
                default: break
                }
            case "line":
                if let n = Double(v), n >= 120, n <= 2400 { o.line = CGFloat(n / 240.0) }
            case "linept":
                if let pt = Double(v), pt >= 8, pt <= 160 { o.linePt = CGFloat(pt) }
            case "before":
                if let n = Double(v), n >= 0, n <= 14400 { o.before = CGFloat(n / 20.0) }
            case "after":
                if let n = Double(v), n >= 0, n <= 14400 { o.after = CGFloat(n / 20.0) }
            case "first":
                if let n = Double(v), n >= 0, n <= 7200 { o.first = CGFloat(n / 20.0) }
            case "hang":
                if let n = Double(v), n >= 0, n <= 7200 { o.hang = CGFloat(n / 20.0) }
            case "left":
                if let n = Double(v), n >= 0, n <= 7200 { o.left = CGFloat(n / 20.0) }
            case "right":
                if let n = Double(v), n >= 0, n <= 7200 { o.right = CGFloat(n / 20.0) }
            case "pbg":
                o.pbg = parseSRGBColor("#" + v.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
            case "bdr":
                for sideSpec in v.split(separator: ",") {
                    let parts = sideSpec.split(separator: ":")
                    guard parts.count == 3,
                          let pt = Double(parts[1].trimmingCharacters(in: .whitespaces)),
                          let col = parseSRGBColor("#" + parts[2].trimmingCharacters(in: CharacterSet(charactersIn: "# "))) else { continue }
                    let spec = ParagraphBorderSpec(widthPt: max(0.5, min(12, CGFloat(pt))), color: col)
                    switch parts[0].trimmingCharacters(in: .whitespaces) {
                    case "t": o.borderTop = spec
                    case "b": o.borderBottom = spec
                    case "l": o.borderLeft = spec
                    case "r": o.borderRight = spec
                    default: break
                    }
                }
            default: break
            }
        }
        return o
    }

    private static func applyOverride(_ overrideStyle: ParagraphStyleOverride?, to style: NSMutableParagraphStyle, defaultDocGridLinePt: CGFloat? = nil) {
        if let gridPt = defaultDocGridLinePt, overrideStyle?.line == nil, overrideStyle?.linePt == nil {
            style.minimumLineHeight = gridPt
        }
        guard let o = overrideStyle else { return }
        if let a = o.align { style.alignment = a }
        if let lpt = o.linePt {
            style.minimumLineHeight = lpt
            // Never cap maximumLineHeight below a larger inline font's natural ascenders,
            // otherwise tall headings (e.g. shaded section titles at top of page) get sliced off at the top.
            style.maximumLineHeight = 0
            style.lineHeightMultiple = 0
        } else if let l = o.line {
            style.lineHeightMultiple = l
        }
        if let b = o.before { style.paragraphSpacingBefore = b }
        if let af = o.after { style.paragraphSpacing = af }
        if let hang = o.hang, hang > 0 {
            let effectiveLeft = max(o.left ?? hang, hang)
            style.headIndent = effectiveLeft
            style.firstLineHeadIndent = max(0, effectiveLeft - hang)
        } else if let left = o.left {
            style.headIndent = left
            style.firstLineHeadIndent = left + (o.first ?? 0)
        } else if let first = o.first {
            style.firstLineHeadIndent = first
        }
        if let right = o.right, right > 0 {
            style.tailIndent = -right
        }
        // Subtle extra spacing when a paragraph has a bottom/top border or shading (drawn directly by CanWordLayoutManager,
        // avoiding TextKit 1's buggy NSTextBlock multi-container height drift and bottom-line clipping).
        if o.borderBottom != nil {
            style.paragraphSpacing = max(style.paragraphSpacing, 8)
        }
        if o.borderTop != nil {
            style.paragraphSpacingBefore = max(style.paragraphSpacingBefore, 6)
        }
        if o.borderLeft != nil {
            style.headIndent = max(style.headIndent, 10)
            style.firstLineHeadIndent = max(style.firstLineHeadIndent, 10)
        }
    }

    private static func makeParagraphBox(from overrideStyle: ParagraphStyleOverride?) -> CanWordParagraphBox? {
        guard let o = overrideStyle else { return nil }
        let hasBorder = o.borderTop != nil || o.borderBottom != nil || o.borderLeft != nil || o.borderRight != nil
        guard o.pbg != nil || hasBorder else { return nil }
        return CanWordParagraphBox(
            backgroundColor: o.pbg,
            top: o.borderTop.map { .init(widthPt: $0.widthPt, color: $0.color) },
            bottom: o.borderBottom.map { .init(widthPt: $0.widthPt, color: $0.color) },
            left: o.borderLeft.map { .init(widthPt: $0.widthPt, color: $0.color) },
            right: o.borderRight.map { .init(widthPt: $0.widthPt, color: $0.color) }
        )
    }

    private static func attachParagraphBox(_ box: CanWordParagraphBox?, to attr: NSAttributedString) -> NSAttributedString {
        guard let box, attr.length > 0 else { return attr }
        let mutable = (attr as? NSMutableAttributedString) ?? NSMutableAttributedString(attributedString: attr)
        mutable.addAttribute(.canWordParagraphBox, value: box, range: NSRange(location: 0, length: mutable.length))
        return mutable
    }

    private static func parseLine(_ line: String, baseDir: URL?,
                                  overrideStyle: ParagraphStyleOverride? = nil,
                                  defaultDocGridLinePt: CGFloat? = nil) -> NSAttributedString {
        let pBox = makeParagraphBox(from: overrideStyle)
        if let heading = parseHeading(line) {
            let size: CGFloat = switch heading.level {
            case 1: 20
            case 2: 16
            case 3: 14
            case 4: 12.5
            default: 12
            }
            let style = defaultParagraphStyle(lineSpacingMultiple: 1.25, paragraphSpacing: 6,
                                              paragraphSpacingBefore: heading.level == 1 ? 12 : 8)
            applyOverride(overrideStyle, to: style, defaultDocGridLinePt: nil)
            let font = makeFont(name: nil, size: size, bold: true, italic: false)
            let baseInk = (overrideStyle?.pbg.map(isDarkSRGB) == true) ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) : paperTextColor
            let parsed = NSMutableAttributedString(attributedString: parseInline(heading.title, baseFont: font, color: baseInk, paragraphStyle: style, baseDir: baseDir))
            if parsed.length > 0 {
                parsed.addAttribute(.canWordHeadingLevel, value: heading.level, range: NSRange(location: 0, length: parsed.length))
            }
            return attachParagraphBox(pBox, to: parsed)
        }

        if line.hasPrefix("> ") || line == ">" {
            let body = line.hasPrefix("> ") ? String(line.dropFirst(2)) : ""
            let style = defaultParagraphStyle()
            style.firstLineHeadIndent = 18
            style.headIndent = 18
            applyOverride(overrideStyle, to: style, defaultDocGridLinePt: defaultDocGridLinePt)
            return attachParagraphBox(pBox, to: parseInline(body, baseFont: makeFont(name: nil, size: defaultFontSize, bold: false, italic: false),
                               color: paperQuoteColor, paragraphStyle: style, baseDir: baseDir))
        }

        if let listInfo = parseListPrefix(line) {
            let style = defaultParagraphStyle(paragraphSpacing: 4)
            style.firstLineHeadIndent = 8
            style.headIndent = 26
            applyOverride(overrideStyle, to: style, defaultDocGridLinePt: defaultDocGridLinePt)
            let prefixAttr = NSAttributedString(string: listInfo.visualPrefix, attributes: [
                .font: makeFont(name: nil, size: defaultFontSize, bold: false, italic: false),
                .foregroundColor: paperTextColor,
                .paragraphStyle: style
            ])
            let bodyAttr = parseInline(listInfo.body, baseFont: makeFont(name: nil, size: defaultFontSize, bold: false, italic: false),
                                       color: paperTextColor, paragraphStyle: style, baseDir: baseDir)
            let combined = NSMutableAttributedString(attributedString: prefixAttr)
            combined.append(bodyAttr)
            return attachParagraphBox(pBox, to: combined)
        }

        let style = defaultParagraphStyle()
        applyOverride(overrideStyle, to: style, defaultDocGridLinePt: defaultDocGridLinePt)
        let baseInk = (overrideStyle?.pbg.map(isDarkSRGB) == true) ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) : paperTextColor
        return attachParagraphBox(pBox, to: parseInline(line, baseFont: makeFont(name: nil, size: defaultFontSize, bold: false, italic: false),
                           color: baseInk, paragraphStyle: style, baseDir: baseDir))
    }

    private static let imgRegex = try! NSRegularExpression(pattern: "!\\[([^\\]\\n]*)\\]\\(([^)\\n]+)\\)(?:\\{width=(\\d+)%\\})?")
    private static let linkRegex = try! NSRegularExpression(pattern: "\\[([^\\]\\n]+)\\]\\(([^)\\n]+)\\)")
    private static let spanRegex = try! NSRegularExpression(pattern: "<span\\s+style=\"([^\"]+)\">([^\\n]*?)</span>")
    private static let underlineTagRegex = try! NSRegularExpression(pattern: "<u>([^<\\n]+)</u>")
    private static let supTagRegex = try! NSRegularExpression(pattern: "<sup>([^<\\n]+)</sup>")
    private static let subTagRegex = try! NSRegularExpression(pattern: "<sub>([^<\\n]+)</sub>")
    private static let boldRegex = try! NSRegularExpression(pattern: "\\*\\*([^*\\n]+)\\*\\*")
    private static let italicRegex = try! NSRegularExpression(pattern: "(?<!\\*)\\*([^*\\n]+)\\*(?!\\*)")
    private static let strikeRegex = try! NSRegularExpression(pattern: "~~([^~\\n]+)~~")
    private static let codeRegex = try! NSRegularExpression(pattern: "`([^`\\n]+)`")

    private static let specialInlineBytes: Set<UInt8> = [
        0x2A, // *
        0x7E, // ~
        0x60, // `
        0x5B, // [
        0x21, // !
        0x3C  // <
    ]

    private static func parseInline(_ text: String, baseFont: NSFont, color: NSColor,
                                    paragraphStyle: NSParagraphStyle, baseDir: URL?) -> NSAttributedString {
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]
        // Fast-path: plain text with no Markdown/HTML markers skips all regex work.
        if !text.utf8.contains(where: { specialInlineBytes.contains($0) }) {
            return NSAttributedString(string: text, attributes: baseAttrs)
        }
        let out = NSMutableAttributedString(string: text, attributes: baseAttrs)

        if text.contains("<span") {
            let spanMatches = spanRegex.matches(in: out.string, range: NSRange(location: 0, length: out.length))
            for m in spanMatches.reversed() {
                let ns = out.string as NSString
                let css = ns.substring(with: m.range(at: 1))
                let innerRange = m.range(at: 2)
                applyCSS(css, baseFont: baseFont, to: out, range: innerRange)
                let suffixStart = NSMaxRange(innerRange)
                let suffixLen = NSMaxRange(m.range) - suffixStart
                let prefixLen = innerRange.location - m.range.location
                out.deleteCharacters(in: NSRange(location: suffixStart, length: suffixLen))
                out.deleteCharacters(in: NSRange(location: m.range.location, length: prefixLen))
            }
        }
        if text.contains("<u>") {
            applyInlineSpan(regex: underlineTagRegex, in: out) { innerRange in
                out.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: innerRange)
            }
        }
        if text.contains("<sup>") {
            applyInlineSpan(regex: supTagRegex, in: out) { innerRange in
                out.addAttribute(.superscript, value: 1, range: innerRange)
            }
        }
        if text.contains("<sub>") {
            applyInlineSpan(regex: subTagRegex, in: out) { innerRange in
                out.addAttribute(.superscript, value: -1, range: innerRange)
            }
        }

        if text.contains("![") {
            let imgMatches = imgRegex.matches(in: out.string, range: NSRange(location: 0, length: out.length))
            for m in imgMatches.reversed() {
                let ns = out.string as NSString
                let alt = ns.substring(with: m.range(at: 1))
                let rawPath = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                var fraction: CGFloat = 0.75
                if m.range(at: 3).location != NSNotFound, let pct = Double(ns.substring(with: m.range(at: 3))) {
                    fraction = CGFloat(pct / 100.0)
                }
                if let url = resolveImageURL(rawPath, baseDir: baseDir), let image = decodeFastImage(from: url) {
                    let attachment = MarkdownImageAttachment(image: image, alt: alt, sourcePath: rawPath, maxWidth: 451)
                    attachment.applyWidth(maxContainerWidth: 451, fraction: fraction)
                    let attAttr = NSMutableAttributedString(attachment: attachment)
                    attAttr.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: attAttr.length))
                    out.replaceCharacters(in: m.range, with: attAttr)
                }
            }
        }

        if text.contains("](") {
            let linkMatches = linkRegex.matches(in: out.string, range: NSRange(location: 0, length: out.length))
            for m in linkMatches.reversed() {
                let ns = out.string as NSString
                let urlText = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                let labelRange = m.range(at: 1)
                if let url = URL(string: urlText) {
                    out.addAttributes([
                        .link: url,
                        .foregroundColor: paperLinkColor,
                        .underlineStyle: NSUnderlineStyle.single.rawValue
                    ], range: labelRange)
                }
                let suffixStart = NSMaxRange(labelRange)
                let suffixLen = NSMaxRange(m.range) - suffixStart
                let prefixLen = labelRange.location - m.range.location
                out.deleteCharacters(in: NSRange(location: suffixStart, length: suffixLen))
                out.deleteCharacters(in: NSRange(location: m.range.location, length: prefixLen))
            }
        }

        if text.contains("**") {
            applyInlineSpan(regex: boldRegex, in: out) { innerRange in
                out.enumerateAttribute(.font, in: innerRange, options: []) { value, subrange, _ in
                    let f = (value as? NSFont) ?? baseFont
                    let bolded = convertToBold(f)
                    out.addAttribute(.font, value: bolded, range: subrange)
                    // Synthetic bold fallback only when a CJK font truly lacks a Bold/Medium/Semibold face (e.g. STFangsong)
                    let hasBoldFace = bolded.fontName != f.fontName
                        || bolded.fontName.contains("Bold")
                        || bolded.fontName.contains("Semibold")
                        || bolded.fontName.contains("Medium")
                        || bolded.fontName.contains("Heavy")
                    if !hasBoldFace {
                        out.addAttribute(.strokeWidth, value: -2.6, range: subrange)
                        if let fg = out.attribute(.foregroundColor, at: subrange.location, effectiveRange: nil) as? NSColor {
                            out.addAttribute(.strokeColor, value: fg, range: subrange)
                        }
                    }
                }
            }
        }
        if text.contains("*") && out.string.contains("*") {
            applyInlineSpan(regex: italicRegex, in: out) { innerRange in
                out.enumerateAttribute(.font, in: innerRange, options: []) { value, subrange, _ in
                    let f = (value as? NSFont) ?? baseFont
                    out.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask), range: subrange)
                }
            }
        }
        if text.contains("~~") {
            applyInlineSpan(regex: strikeRegex, in: out) { innerRange in
                out.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: innerRange)
            }
        }
        if text.contains("`") {
            applyInlineSpan(regex: codeRegex, in: out) { innerRange in
                out.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: max(9.5, baseFont.pointSize - 1.0), weight: .regular),
                    .backgroundColor: paperCodeBgColor
                ], range: innerRange)
            }
        }

        return out
    }

    private static func parseSRGBColor(_ raw: String) -> NSColor? {
        let val = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if val.hasPrefix("#") {
            let hex = String(val.dropFirst())
            if hex.count == 6, let rgb = UInt32(hex, radix: 16) {
                if let cached = colorCache[rgb] { return cached }
                let r = CGFloat((rgb >> 16) & 0xFF) / 255.0
                let g = CGFloat((rgb >> 8) & 0xFF) / 255.0
                let b = CGFloat(rgb & 0xFF) / 255.0
                let col = NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
                colorCache[rgb] = col
                return col
            }
            if hex.count == 3, let rgb = UInt32(hex, radix: 16) {
                let r = CGFloat(((rgb >> 8) & 0xF) * 17) / 255.0
                let g = CGFloat(((rgb >> 4) & 0xF) * 17) / 255.0
                let b = CGFloat((rgb & 0xF) * 17) / 255.0
                return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
            }
        }
        let lower = val.lowercased()
        if lower.hasPrefix("rgb("), lower.hasSuffix(")") {
            let inner = lower.dropFirst(4).dropLast()
            let comps = inner.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if comps.count == 3 {
                return NSColor(
                    srgbRed: CGFloat(max(0, min(255, comps[0])) / 255.0),
                    green: CGFloat(max(0, min(255, comps[1])) / 255.0),
                    blue: CGFloat(max(0, min(255, comps[2])) / 255.0),
                    alpha: 1.0
                )
            }
        }
        return nil
    }

    private static func isDarkSRGB(_ color: NSColor) -> Bool {
        guard let c = color.usingColorSpace(.sRGB) else { return false }
        let lum = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
        return lum < 0.43
    }

    private static func applyCSS(_ css: String, baseFont: NSFont, to out: NSMutableAttributedString, range: NSRange) {
        var appliedBg: NSColor?
        var appliedFg: NSColor?
        var cssFamily: String?
        var cssSizePt: CGFloat?
        for decl in css.split(separator: ";") {
            let parts = decl.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let val = parts[1].trimmingCharacters(in: .whitespaces)
            switch key {
            case "color":
                if let color = parseSRGBColor(val) {
                    appliedFg = color
                    out.addAttribute(.foregroundColor, value: color, range: range)
                }
            case "background-color", "background":
                if let color = parseSRGBColor(val) {
                    appliedBg = color
                    // Render explicit Word shading / solid color blocks at full sRGB opacity (1.0)
                    out.addAttribute(.backgroundColor, value: color, range: range)
                }
            case "font-family":
                let family = val.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !family.isEmpty { cssFamily = family }
            case "font-size":
                if val.hasSuffix("pt"), let pt = Double(val.dropLast(2).trimmingCharacters(in: .whitespaces)) {
                    cssSizePt = CGFloat(pt)
                }
            case "text-decoration":
                if val.lowercased().contains("underline") {
                    out.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                }
            default:
                break
            }
        }
        // Apply font-family + font-size via O(1) fontCache while preserving subrange font sizes & traits
        if cssFamily != nil || cssSizePt != nil {
            out.enumerateAttribute(.font, in: range, options: []) { value, subrange, _ in
                let current = (value as? NSFont) ?? baseFont
                let traits = NSFontManager.shared.traits(of: current)
                let targetFamily = cssFamily ?? current.familyName
                let targetSize = cssSizePt ?? current.pointSize
                let resolved = makeFont(
                    name: targetFamily,
                    size: targetSize,
                    bold: traits.contains(.boldFontMask),
                    italic: traits.contains(.italicFontMask)
                )
                out.addAttribute(.font, value: resolved, range: subrange)
            }
        }
        // Guard against unreadable dark-on-dark spans (e.g. black/near-black text on black or deep crimson shading)
        if let bg = appliedBg, isDarkSRGB(bg) {
            let currentFg = appliedFg
                ?? (range.length > 0 ? out.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor : nil)
                ?? paperTextColor
            if isDarkSRGB(currentFg) {
                out.addAttribute(.foregroundColor, value: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), range: range)
            }
        }
    }

    private static func applyInlineSpan(regex: NSRegularExpression, in out: NSMutableAttributedString, style: (NSRange) -> Void) {
        let matches = regex.matches(in: out.string, range: NSRange(location: 0, length: out.length))
        for m in matches.reversed() {
            let full = m.range
            let inner = m.range(at: 1)
            let suffixStart = NSMaxRange(inner)
            let suffixLen = NSMaxRange(full) - suffixStart
            let prefixLen = inner.location - full.location
            style(inner)
            out.deleteCharacters(in: NSRange(location: suffixStart, length: suffixLen))
            out.deleteCharacters(in: NSRange(location: full.location, length: prefixLen))
        }
    }

    static func markdown(from attributed: NSAttributedString) -> String {
        let ns = attributed.string as NSString
        var lines = [String]()
        var pos = 0
        var activeTable: NSTextTable?
        struct SerializedCell {
            let row: Int
            let col: Int
            let colSpan: Int
            let rowSpan: Int
            let widthPct: CGFloat
            let bgHex: String?
            let borderHex: String?
            let text: String
        }
        var tableCells = [SerializedCell]()

        func flushTableIfNeeded() {
            if !tableCells.isEmpty, let tbl = activeTable {
                let colCount = max(1, tbl.numberOfColumns)
                let rowCount = max(1, (tableCells.map { $0.row + max(1, $0.rowSpan) }.max() ?? 1))
                var gridText = Array(repeating: Array(repeating: "", count: colCount), count: rowCount)
                var metaCells = [String]()
                var colWidths = Array(repeating: CGFloat(0), count: colCount)
                var borderHex: String?
                for cell in tableCells {
                    guard cell.row < rowCount, cell.col < colCount else { continue }
                    gridText[cell.row][cell.col] = cell.text
                    if cell.colSpan == 1 && colWidths[cell.col] == 0 && cell.widthPct > 0 {
                        colWidths[cell.col] = cell.widthPct
                    }
                    if borderHex == nil, let b = cell.borderHex { borderHex = b }
                    let nonWhiteBg = cell.bgHex.flatMap { $0 == "FFFFFF" ? nil : $0 } ?? ""
                    if cell.colSpan > 1 || cell.rowSpan > 1 || !nonWhiteBg.isEmpty {
                        metaCells.append("\(cell.row),\(cell.col):\(cell.colSpan):\(cell.rowSpan):\(nonWhiteBg)")
                    }
                    if cell.rowSpan > 1 {
                        for dr in 1..<cell.rowSpan where cell.row + dr < rowCount {
                            metaCells.append("\(cell.row + dr),\(cell.col):\(cell.colSpan):0:")
                        }
                    }
                }
                var tblParts = [String]()
                if colWidths.allSatisfy({ $0 > 0 }) {
                    let equal = 100.0 / CGFloat(colCount)
                    if colWidths.contains(where: { abs($0 - equal) > 1.5 }) {
                        tblParts.append("cols=" + colWidths.map { String(format: "%.1f", $0) }.joined(separator: ","))
                    }
                }
                if let bdr = borderHex, bdr != "B8BDC7" {
                    tblParts.append("bdr=\(bdr)")
                }
                if !metaCells.isEmpty {
                    tblParts.append("cells=" + metaCells.joined(separator: "|"))
                }
                if !tblParts.isEmpty {
                    lines.append("<!-- can:tbl \(tblParts.joined(separator: ";")) -->")
                }
                for (rIdx, row) in gridText.enumerated() {
                    lines.append("| " + row.joined(separator: " | ") + " |")
                    if rIdx == 0 {
                        lines.append("| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |")
                    }
                }
                tableCells.removeAll()
            }
            activeTable = nil
        }

        while pos < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: pos, length: 0))
            let raw = ns.substring(with: lineRange)
            if raw.contains("\u{000C}") {
                flushTableIfNeeded()
                let parts = raw.components(separatedBy: "\u{000C}")
                for (pIdx, part) in parts.enumerated() {
                    let cleaned = part.trimmingCharacters(in: .newlines)
                    if !cleaned.isEmpty { lines.append(cleaned) }
                    if pIdx + 1 < parts.count {
                        lines.append("")
                        lines.append("::pagebreak")
                        lines.append("")
                    }
                }
                pos = NSMaxRange(lineRange)
                continue
            }
            let hasNewline = raw.hasSuffix("\n") || raw.hasSuffix("\r")
            let trimCount = raw.utf16.reversed().prefix(while: { $0 == 10 || $0 == 13 }).count
            let contentRange = NSRange(location: lineRange.location, length: max(0, lineRange.length - trimCount))

            if contentRange.length > 0,
               let pStyle = attributed.attribute(.paragraphStyle, at: contentRange.location, effectiveRange: nil) as? NSParagraphStyle,
               let block = pStyle.textBlocks.first as? NSTextTableBlock {
                if activeTable !== block.table {
                    flushTableIfNeeded()
                    activeTable = block.table
                }
                let cellText = serializeLine(attributed, range: contentRange)
                    .trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "|", with: "\\|")
                let bgHex = block.backgroundColor?.usingColorSpace(.sRGB).flatMap { c -> String? in
                    guard c.alphaComponent > 0.05 else { return nil }
                    return rgbHexAny(c)
                }
                let bdrHex = block.borderColor(for: .minY)?.usingColorSpace(.sRGB).flatMap(rgbHexAny)
                let pct = block.contentWidthValueType == .percentageValueType ? block.contentWidth : 0
                tableCells.append(SerializedCell(
                    row: block.startingRow,
                    col: block.startingColumn,
                    colSpan: max(1, block.columnSpan),
                    rowSpan: max(1, block.rowSpan),
                    widthPct: pct,
                    bgHex: bgHex,
                    borderHex: bdrHex,
                    text: cellText
                ))
            } else {
                flushTableIfNeeded()
                let serialized = serializeLine(attributed, range: contentRange)
                if contentRange.length > 0,
                   let comment = paragraphStyleComment(attributed, range: contentRange, isHeading: serialized.hasPrefix("#")) {
                    lines.append(comment)
                }
                lines.append(serialized)
            }

            pos = NSMaxRange(lineRange)
            if pos == ns.length && hasNewline && activeTable == nil {
                lines.append("")
            }
        }
        flushTableIfNeeded()
        return lines.joined(separator: "\n")
    }

    private static func paragraphStyleComment(_ attributed: NSAttributedString, range: NSRange, isHeading: Bool) -> String? {
        guard let pStyle = attributed.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle else {
            return nil
        }
        var parts = [String]()
        switch pStyle.alignment {
        case .center: parts.append("align=center")
        case .right: parts.append("align=right")
        case .justified: parts.append("align=both")
        default: break
        }
        let defaultLine: CGFloat = isHeading ? 1.25 : 1.38
        if pStyle.minimumLineHeight >= 8 {
            parts.append(String(format: "linept=%.1f", pStyle.minimumLineHeight))
        } else if pStyle.lineHeightMultiple > 0.1, abs(pStyle.lineHeightMultiple - defaultLine) > 0.04 {
            parts.append("line=\(Int((pStyle.lineHeightMultiple * 240.0).rounded()))")
        }
        if !isHeading, pStyle.paragraphSpacingBefore > 0.5 {
            parts.append("before=\(Int((pStyle.paragraphSpacingBefore * 20.0).rounded()))")
        }
        if abs(pStyle.paragraphSpacing - 6.0) > 0.5, !(pStyle.paragraphSpacing == 4.0 && pStyle.headIndent >= 20) {
            parts.append("after=\(Int((pStyle.paragraphSpacing * 20.0).rounded()))")
        }
        let isDefaultQuote = pStyle.headIndent == 18 && abs(pStyle.firstLineHeadIndent - 18) < 0.5
        let isDefaultList = pStyle.headIndent == 26 && abs(pStyle.firstLineHeadIndent - 8) < 0.5
        if !isDefaultQuote && !isDefaultList {
            let firstDelta = pStyle.firstLineHeadIndent - pStyle.headIndent
            if firstDelta > 1.0 {
                parts.append("first=\(Int((firstDelta * 20.0).rounded()))")
            } else if firstDelta < -1.0 {
                parts.append("hang=\(Int((-firstDelta * 20.0).rounded()))")
            }
            if pStyle.headIndent > 1.0 {
                parts.append("left=\(Int((pStyle.headIndent * 20.0).rounded()))")
            }
        }
        if pStyle.tailIndent < -1.0 {
            parts.append("right=\(Int((-pStyle.tailIndent * 20.0).rounded()))")
        }
        // Serialize custom CanWordParagraphBox shading & 4-side borders
        if let box = attributed.attribute(.canWordParagraphBox, at: range.location, effectiveRange: nil) as? CanWordParagraphBox {
            if let bg = box.backgroundColor?.usingColorSpace(.sRGB), bg.alphaComponent > 0.05,
               let hex = rgbHexAny(bg), hex != "FFFFFF" {
                parts.append("pbg=\(hex)")
            }
            var sides = [String]()
            let edgeList: [(String, CanWordParagraphBox.Edge?)] = [("t", box.top), ("b", box.bottom), ("l", box.left), ("r", box.right)]
            for (tag, edge) in edgeList {
                if let e = edge, e.widthPt > 0.1 {
                    let hex = e.color.usingColorSpace(.sRGB).flatMap(rgbHexAny) ?? "000000"
                    sides.append(String(format: "%@:%.2f:%@", tag, e.widthPt, hex))
                }
            }
            if !sides.isEmpty {
                parts.append("bdr=\(sides.joined(separator: ","))")
            }
        }
        guard !parts.isEmpty else { return nil }
        return "<!-- can:p \(parts.joined(separator: ";")) -->"
    }

    private static func serializeLine(_ attributed: NSAttributedString, range: NSRange) -> String {
        guard range.length > 0 else { return "" }
        let firstFont = attributed.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
        let pStyle = attributed.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle

        var headingPrefix = ""
        if let explicitLvl = attributed.attribute(.canWordHeadingLevel, at: range.location, effectiveRange: nil) as? Int,
           (1...6).contains(explicitLvl) {
            headingPrefix = String(repeating: "#", count: explicitLvl) + " "
        } else if let font = firstFont {
            let traits = NSFontManager.shared.traits(of: font)
            if traits.contains(.boldFontMask) {
                if font.pointSize >= 24 { headingPrefix = "# " }
                else if font.pointSize >= 19 { headingPrefix = "## " }
                else if font.pointSize >= 16.5 { headingPrefix = "### " }
            }
        }
        let isQuote = headingPrefix.isEmpty && (pStyle?.firstLineHeadIndent ?? 0) >= 16 && (pStyle?.headIndent ?? 0) >= 16

        let ns = attributed.string as NSString
        var body = ""
        attributed.enumerateAttributes(in: range, options: []) { attrs, subrange, _ in
            if let attachment = attrs[.attachment] as? MarkdownImageAttachment {
                body += attachment.markdownSyntax
                return
            }
            var chunk = ns.substring(with: subrange)
            if chunk.isEmpty { return }
            if let linkURL = attrs[.link] as? URL {
                body += "[\(chunk)](\(linkURL.absoluteString))"
                return
            }
            if !headingPrefix.isEmpty {
                let font = attrs[.font] as? NSFont
                let isUnderline = (attrs[.underlineStyle] as? Int ?? 0) != 0
                var hCss = [String]()
                if isUnderline { hCss.append("text-decoration:underline") }
                if let fg = (attrs[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB),
                   let hex = rgbHexIfNonDefault(fg) {
                    hCss.append("color:#\(hex)")
                }
                if let bg = (attrs[.backgroundColor] as? NSColor)?.usingColorSpace(.sRGB),
                   bg.alphaComponent > 0.05,
                   let hex = rgbHexAny(bg) {
                    hCss.append("background-color:#\(hex)")
                }
                if let family = font?.familyName, !family.hasPrefix("."),
                   family != NSFont.systemFont(ofSize: defaultFontSize).familyName {
                    hCss.append("font-family:\(family)")
                }
                if let pt = font?.pointSize {
                    let ptStr = pt == floor(pt) ? "\(Int(pt))pt" : String(format: "%.1fpt", pt)
                    hCss.append("font-size:\(ptStr)")
                }
                body += hCss.isEmpty ? chunk : "<span style=\"\(hCss.joined(separator: ";"))\">\(chunk)</span>"
                return
            }
            let font = attrs[.font] as? NSFont
            let traits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
            let isMono = font?.fontDescriptor.symbolicTraits.contains(.monoSpace) ?? false
            let isStrike = (attrs[.strikethroughStyle] as? Int ?? 0) != 0
            let isUnderline = (attrs[.underlineStyle] as? Int ?? 0) != 0
            let script = (attrs[.superscript] as? Int) ?? 0

            var cssParts = [String]()
            if isUnderline { cssParts.append("text-decoration:underline") }
            if let fg = (attrs[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB),
               let hex = rgbHexIfNonDefault(fg) {
                cssParts.append("color:#\(hex)")
            }
            if let bg = (attrs[.backgroundColor] as? NSColor)?.usingColorSpace(.sRGB),
               bg.alphaComponent > 0.05,
               let hex = rgbHexAny(bg) {
                cssParts.append("background-color:#\(hex)")
            }
            if let family = font?.familyName, !family.hasPrefix("."), family != NSFont.systemFont(ofSize: defaultFontSize).familyName {
                cssParts.append("font-family:\(family)")
            }
            if let pt = font?.pointSize, abs(pt - defaultFontSize) >= 0.5 {
                let ptStr = pt == floor(pt) ? "\(Int(pt))pt" : String(format: "%.1fpt", pt)
                cssParts.append("font-size:\(ptStr)")
            }

            if isMono {
                chunk = "`\(chunk)`"
            } else {
                if !cssParts.isEmpty {
                    chunk = "<span style=\"\(cssParts.joined(separator: ";"))\">\(chunk)</span>"
                }
                if script > 0 { chunk = "<sup>\(chunk)</sup>" }
                else if script < 0 { chunk = "<sub>\(chunk)</sub>" }
                if traits.contains(.boldFontMask) { chunk = "**\(chunk)**" }
                if traits.contains(.italicFontMask) { chunk = "*\(chunk)*" }
                if isStrike { chunk = "~~\(chunk)~~" }
            }
            body += chunk
        }

        if !headingPrefix.isEmpty { return headingPrefix + body }
        if isQuote { return "> " + body }
        if body.hasPrefix("• ") { return "- " + body.dropFirst(2) }
        if body.hasPrefix("☐ ") { return "- [ ] " + body.dropFirst(2) }
        if body.hasPrefix("☑ ") { return "- [x] " + body.dropFirst(2) }
        return body
    }

    private static func rgbHexIfNonDefault(_ color: NSColor) -> String? {
        let r = Int((color.redComponent * 255).rounded())
        let g = Int((color.greenComponent * 255).rounded())
        let b = Int((color.blueComponent * 255).rounded())
        if r <= 24 && g <= 24 && b <= 24 { return nil }
        return String(format: "%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    private static func rgbHexAny(_ color: NSColor) -> String? {
        let r = Int((color.redComponent * 255).rounded())
        let g = Int((color.greenComponent * 255).rounded())
        let b = Int((color.blueComponent * 255).rounded())
        return String(format: "%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    static func extractHeadings(from attributed: NSAttributedString) -> [OutlineHeading] {
        let ns = attributed.string as NSString
        var headings = [OutlineHeading]()
        var pos = 0
        while pos < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: pos, length: 0))
            let trimCount = ns.substring(with: lineRange).utf16.reversed().prefix(while: { $0 == 10 || $0 == 13 }).count
            let contentRange = NSRange(location: lineRange.location, length: max(0, lineRange.length - trimCount))
            if contentRange.length > 0 {
                var level: Int? = attributed.attribute(.canWordHeadingLevel, at: contentRange.location, effectiveRange: nil) as? Int
                if level == nil,
                   let font = attributed.attribute(.font, at: contentRange.location, effectiveRange: nil) as? NSFont,
                   NSFontManager.shared.traits(of: font).contains(.boldFontMask) {
                    level = if font.pointSize >= 24 { 1 }
                        else if font.pointSize >= 19 { 2 }
                        else if font.pointSize >= 16.5 { 3 }
                        else { nil }
                }
                if let level {
                    let title = ns.substring(with: contentRange).trimmingCharacters(in: .whitespaces)
                    if !title.isEmpty {
                        headings.append(OutlineHeading(id: lineRange.location, level: level, title: title, location: lineRange.location))
                    }
                }
            }
            pos = NSMaxRange(lineRange)
        }
        return headings
    }

    static func resolveImageURL(_ rawPath: String, baseDir: URL?) -> URL? {
        if rawPath.hasPrefix("/") { return URL(fileURLWithPath: rawPath) }
        if rawPath.hasPrefix("file://") { return URL(string: rawPath) }
        if let baseDir { return baseDir.appendingPathComponent(rawPath) }
        return nil
    }

    private static func parseHeading(_ line: String) -> (level: Int, title: String)? {
        var level = 0
        for ch in line {
            if ch == "#" && level < 6 {
                level += 1
            } else {
                break
            }
        }
        guard level > 0, line.dropFirst(level).first == " " else { return nil }
        return (level, String(line.dropFirst(level + 1)))
    }

    private static func parseListPrefix(_ line: String) -> (visualPrefix: String, body: String)? {
        if line.hasPrefix("- [ ] ") { return ("☐ ", String(line.dropFirst(6))) }
        if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") { return ("☑ ", String(line.dropFirst(6))) }
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
            return ("• ", String(line.dropFirst(2)))
        }
        let digits = line.prefix(while: { $0.isNumber })
        if !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") {
            return ("\(digits). ", String(line.dropFirst(digits.count + 2)))
        }
        return nil
    }
}
