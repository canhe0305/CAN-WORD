import AppKit

enum ExportFormatChoice {
    case docx
    case pdf
    case markdown
}

@MainActor
enum ExportPanel {
    static func chooseFormat(window: NSWindow?) -> ExportFormatChoice? {
        let alert = NSAlert()
        alert.messageText = "导出文档"
        alert.informativeText = "请选择导出格式："
        alert.alertStyle = .informational

        let seg = NSSegmentedControl(
            labels: ["Word (.docx)", "多页 PDF (.pdf)", "Markdown (.md)"],
            trackingMode: .selectOne,
            target: nil,
            action: nil
        )
        seg.selectedSegment = 0
        seg.segmentDistribution = .fillEqually
        seg.frame = NSRect(x: 0, y: 0, width: 320, height: 28)

        let desc = NSTextField(wrappingLabelWithString: """
        • Word (.docx)：Rust 进程内直出，保留字体、颜色、高亮、表格与图片。
        • 多页 PDF (.pdf)：按当前 A4 分页 1:1 输出矢量 PDF（含页眉页脚与手绘）。
        • Markdown (.md)：输出 CAN WORD 原生纯文本工作源码。
        """)
        desc.font = .systemFont(ofSize: 11.5)
        desc.textColor = .secondaryLabelColor
        desc.preferredMaxLayoutWidth = 320

        let stack = NSStackView(views: [seg, desc])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setFrameSize(NSSize(width: 320, height: 100))
        alert.accessoryView = stack

        alert.addButton(withTitle: "下一步…")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        switch seg.selectedSegment {
        case 1: return .pdf
        case 2: return .markdown
        default: return .docx
        }
    }
}
