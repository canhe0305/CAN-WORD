import AppKit
import ImageIO
import SwiftUI

struct WorkspaceView: View {
    @Bindable var model: Workspace
    private let tint = Color(light: 0x25534D, dark: 0xA7D3C9)

    var body: some View {
        Group {
            if let project = model.project, let document = model.document {
                documentView(project, document)
            } else if model.project != nil {
                ContentUnavailableView {
                    Label("重新读取项目", systemImage: "arrow.clockwise")
                } description: {
                    Text("从磁盘读取已提交的版本。")
                } actions: {
                    Button("重新读取", action: model.reload).buttonStyle(.borderedProminent)
                }
            } else {
                welcome
            }
        }
        .tint(tint)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Menu {
                    Button("导入 DOCX…", systemImage: "doc.badge.plus", action: model.chooseImport)
                    Button("打开项目…", systemImage: "folder", action: model.chooseProject)
                } label: {
                    Label("打开", systemImage: "folder")
                }
                .disabled(model.hasDraft || model.busy)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if model.project != nil {
                    if model.hasDraft {
                        Button("放弃编辑", systemImage: "xmark", action: model.discardDrafts)
                            .disabled(model.busy)
                    }
                    Button("保存", systemImage: "checkmark", action: model.save)
                        .disabled(!model.canSave)
                    Button("导出 DOCX", systemImage: "square.and.arrow.up", action: model.chooseExport)
                        .disabled(!model.canExport)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if model.busy {
                ProgressView()
                    .controlSize(.small)
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(16)
                    .accessibilityLabel("正在处理文档")
            }
        }
        .alert("Can.word", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("好", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private var welcome: some View {
        ZStack {
            Color(light: 0xEFEEE9, dark: 0x222523).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 22) {
                Image(systemName: "document")
                    .font(.system(size: 32, weight: .regular))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Can.word")
                        .font(.system(size: 46, weight: .medium, design: .serif))
                    Text("打开 Word 文档，在本机编辑、保存和导出。")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Button("导入 DOCX…", systemImage: "doc.badge.plus", action: model.chooseImport)
                        .buttonStyle(.borderedProminent)
                    Button("打开项目…", action: model.chooseProject)
                        .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .disabled(model.busy)
            }
            .padding(44)
            .frame(maxWidth: 530, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary, lineWidth: 1))
            .padding(40)
        }
    }

    private func documentView(_ project: URL, _ document: DocumentSnapshot) -> some View {
        VStack(spacing: 0) {
            HSplitView {
                outline(document)
                    .frame(minWidth: 180, idealWidth: 218, maxWidth: 320)
                canvas(project, document)
            }
            Divider()
            statusLine(project, document)
        }
    }

    private func outline(_ document: DocumentSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("文档结构")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 15)
                .padding(.vertical, 13)
            List(document.blocks, selection: $model.selectedID) { block in
                HStack(spacing: 8) {
                    Image(systemName: symbol(for: block.kind))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                    Text(block.label)
                        .lineLimit(1)
                        .fontWeight(block.kind == "heading" ? .semibold : .regular)
                }
                .tag(block.id)
                .accessibilityIdentifier("outline-" + block.id)
            }
            .listStyle(.sidebar)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func canvas(_ project: URL, _ document: DocumentSnapshot) -> some View {
        let anchored = Dictionary(grouping: document.blocks.flatMap { $0.images ?? [] }
            .filter { $0.anchor != nil }, by: { $0.anchor ?? "" })
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    if !document.isCurrent {
                        stateBanner(document)
                    }
                    ForEach(document.blocks) { block in
                        rendered(block, project: project, anchored: anchored[block.id] ?? [])
                            .id(block.id)
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 30)
                .frame(maxWidth: 780, alignment: .leading)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(Rectangle().strokeBorder(.quaternary, lineWidth: 1))
                .padding(.horizontal, 30)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .background(Color(light: 0xEAECE8, dark: 0x252825))
            .onChange(of: model.selectedID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func stateBanner(_ document: DocumentSnapshot) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(document.recoveryPending || document.draft == "missing"
                ? "工作文件需要恢复。"
                : "检测到外部草稿。这里显示已提交的版本。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            if document.recoveryPending || document.draft == "missing" {
                Button("恢复", action: model.recover).disabled(model.hasDraft || model.busy)
            }
            Button("重新读取", action: model.reload).disabled(model.hasDraft || model.busy)
        }
        .padding(12)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func rendered(_ block: DocumentBlock, project: URL, anchored: [DocumentImage]) -> some View {
        switch block.kind {
        case "heading", "paragraph":
            let selected = model.selectedID == block.id
            let isHeading = block.kind == "heading"
            let font: Font = isHeading
                ? .system(size: block.level == 1 ? 32 : 23, weight: .semibold, design: .serif)
                : .system(size: 16, design: .serif)
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    if selected && block.editable {
                        TextEditor(text: Binding(
                            get: { model.drafts[block.id] ?? block.text ?? "" },
                            set: { model.setText($0, for: block) }
                        ))
                        .font(font)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: isHeading ? 58 : 84, idealHeight: 102, maxHeight: 220)
                        .padding(5)
                        .background(tint.opacity(0.075), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(tint.opacity(0.5)))
                        .disabled(model.busy)
                        .accessibilityLabel(isHeading ? "标题编辑" : "正文编辑")
                        .accessibilityIdentifier("block-editor")
                    } else if let text = block.text, !text.isEmpty {
                        Text(text)
                            .font(font)
                            .textSelection(.enabled)
                            .lineSpacing(isHeading ? 2 : 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { model.selectedID = block.id }
                    }
                    ForEach(block.images ?? [], id: \.self) { image in
                        FigureView(project: project, item: image)
                    }
                }
                if !anchored.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(anchored, id: \.self) { image in
                            FigureView(project: project, item: image)
                        }
                    }
                    .frame(maxWidth: 205)
                }
            }
        case "image":
            let images = block.images ?? []
            if images.allSatisfy({ $0.anchor != nil }) {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            } else {
                ForEach(images, id: \.self) { image in
                    FigureView(project: project, item: image).frame(maxWidth: 280)
                }
            }
        case "table":
            table(project, block)
        case "list":
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array((block.items ?? []).enumerated()), id: \.offset) { index, text in
                    HStack(alignment: .top, spacing: 10) {
                        Text(block.start.map { "\($0 + UInt64(index))." } ?? "•")
                        Text(text)
                    }
                    .font(.system(size: 15, design: .serif))
                }
            }
        case "pageBreak":
            HStack(spacing: 12) {
                Divider().frame(height: 1)
                Text("手动分页符").fixedSize()
                Divider().frame(height: 1)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, 4)
        default:
            Label("保留的 Word 对象", systemImage: "lock")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
        }
    }

    private func table(_ project: URL, _ block: DocumentBlock) -> some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Array((block.rows ?? []).enumerated()), id: \.offset) { index, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(cell.text.isEmpty ? " " : cell.text)
                                .font(.system(size: 14, weight: index == 0 && block.header == true ? .semibold : .regular))
                                .textSelection(.enabled)
                            ForEach(cell.images, id: \.self) { image in
                                FigureView(project: project, item: image)
                            }
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .background(tint.opacity(index == 0 && block.header == true ? 0.08 : 0.025))
                        .overlay(Rectangle().strokeBorder(.quaternary, lineWidth: 0.5))
                        .gridCellColumns(cell.span)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("文档表格")
    }

    private func statusLine(_ project: URL, _ document: DocumentSnapshot) -> some View {
        HStack(spacing: 12) {
            Text(project.deletingPathExtension().lastPathComponent)
                .fontWeight(.medium)
                .lineLimit(1)
            Spacer()
            if model.hasDraft {
                Text("有未保存的编辑").foregroundStyle(tint)
            } else if document.recoveryPending || document.draft == "missing" {
                Text("工作文件待恢复")
            } else if document.draft != "clean" {
                Text("有外部草稿")
            }
            Text("版本 \(document.revision)").monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 15)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private func symbol(for kind: String) -> String {
        switch kind {
        case "heading": "textformat.size"
        case "table": "tablecells"
        case "image": "photo"
        case "list": "list.bullet"
        case "pageBreak": "line.horizontal.rule"
        case "opaque": "lock"
        default: "text.alignleft"
        }
    }
}

struct FigureView: View {
    let project: URL
    let item: DocumentImage
    @State private var image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(item.alt.isEmpty ? "文档图片" : item.alt)
            } else {
                Label("文档图片", systemImage: "photo")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if !item.alt.isEmpty {
                Text(item.alt).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: project.appendingPathComponent(item.path)) {
            let path = item.path
            let root = project
            image = await Task.detached(priority: .utility) {
                Self.thumbnail(root: root, path: path)
            }.value
        }
    }

    nonisolated private static func thumbnail(root: URL, path: String) -> CGImage? {
        guard path.hasPrefix("assets/"),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let asset = resolvedRoot.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        guard asset.path.hasPrefix(resolvedRoot.path + "/assets/"),
              let source = CGImageSourceCreateWithURL(asset as CFURL, nil) else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}

private extension Color {
    init(light: Int, dark: Int) {
        let color = NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((rgb >> 16) & 255) / 255,
                           green: Double((rgb >> 8) & 255) / 255,
                           blue: Double(rgb & 255) / 255, alpha: 1)
        }
        self.init(nsColor: color)
    }
}
