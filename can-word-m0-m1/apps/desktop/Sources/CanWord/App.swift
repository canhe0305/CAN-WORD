import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct CanWordApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = Workspace()

    init() {
        #if DEBUG
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--smoke" {
            let source = URL(fileURLWithPath: CommandLine.arguments[2])
            let destination = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
            Task { @MainActor in
                do {
                    try await Workspace.smoke(source: source, destination: destination)
                    print("Verified desktop import, typed draft, revision save, reload and DOCX export.")
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                    exit(1)
                }
            }
        }
        #endif
    }

    var body: some Scene {
        Window("Can.word", id: "workspace") {
            WorkspaceView(model: model)
                .frame(minWidth: 740, minHeight: 520)
                .onAppear { delegate.workspace = model }
        }
        .defaultSize(width: 1050, height: 720)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开 DOCX…", action: model.chooseImport)
                    .keyboardShortcut("o")
                    .disabled(model.hasDraft || model.busy)
                Button("打开 Can.word 项目…", action: model.chooseProject)
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(model.hasDraft || model.busy)
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存", action: model.save)
                    .keyboardShortcut("s")
                    .disabled(!model.canSave)
                Button("导出 DOCX…", action: model.chooseExport)
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(!model.canExport)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: Workspace?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if workspace?.busy == true {
            return .terminateCancel
        }
        guard workspace?.hasDraft == true else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "关闭前保留编辑？"
        alert.informativeText = "当前有未保存的正文编辑。返回文档并保存，或关闭并丢弃这些编辑。"
        alert.addButton(withTitle: "返回文档")
        alert.addButton(withTitle: "丢弃并关闭")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

@Observable @MainActor
final class Workspace {
    private let backend = Result { try Backend() }
    private(set) var project: URL?
    private(set) var document: DocumentSnapshot?
    private(set) var busy = false
    var selectedID: String?
    var error: String?
    var drafts: [String: String] = [:]
    var hasDraft: Bool { !drafts.isEmpty }
    var canSave: Bool { hasDraft && document?.isCurrent == true && !busy }
    var canExport: Bool { !hasDraft && document?.isCurrent == true && !busy }

    func chooseImport() {
        let source = NSOpenPanel()
        source.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        source.message = "选择要导入的 Word 文档"
        guard source.runModal() == .OK, let input = source.url else { return }
        let target = NSSavePanel()
        target.title = "创建 Can.word 项目"
        target.message = "选择新项目文件夹的位置。项目包含 Markdown 源文和导入原件。"
        target.nameFieldStringValue = input.deletingPathExtension().lastPathComponent + ".canword"
        guard target.runModal() == .OK, let output = target.url else { return }
        run { try await self.importProject(input, to: output) }
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "选择含 document.md 的 Can.word 项目文件夹"
        guard panel.runModal() == .OK, let location = panel.url else { return }
        run { try await self.openProject(location) }
    }

    func chooseExport() {
        guard let project, canExport else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "docx") ?? .data]
        panel.nameFieldStringValue = project.deletingPathExtension().lastPathComponent + ".docx"
        guard panel.runModal() == .OK, let output = panel.url else { return }
        run { try await self.export(to: output) }
    }

    func setText(_ text: String, for block: DocumentBlock) {
        drafts[block.id] = text == block.text ? nil : text
    }

    func save() { run { try await self.commitDraft() } }

    func discardDrafts() {
        guard hasDraft else { return }
        let alert = NSAlert()
        alert.messageText = "丢弃未保存的编辑？"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: "丢弃")
        if alert.runModal() == .alertSecondButtonReturn {
            drafts = [:]
            reload()
        }
    }

    func reload() {
        guard let project, !hasDraft else { return }
        run { try await self.openProject(project) }
    }

    func recover() {
        guard let project, !hasDraft else { return }
        run {
            try await self.backend.get().recover(project)
            try await self.openProject(project)
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }

    private func openProject(_ location: URL) async throws {
        let snapshot = try await backend.get().open(location)
        let wasSameProject = project == location
        project = location
        document = snapshot
        drafts = [:]
        if !wasSameProject || !snapshot.blocks.contains(where: { $0.id == selectedID }) {
            selectedID = snapshot.blocks.first?.id
        }
    }

    private func importProject(_ source: URL, to destination: URL) async throws {
        try await backend.get().importDocument(source, to: destination)
        try await openProject(destination)
    }

    private func commitDraft() async throws {
        guard let project, let document, document.isCurrent, hasDraft else { return }
        let edits = drafts.sorted(by: { $0.key < $1.key }).map { Edit(id: $0.key, text: $0.value) }
        let result = try await backend.get().save(edits, in: project, base: document.revision)
        drafts = [:]
        self.document = nil
        try await openProject(project)
        if result.draft != "clean" {
            error = "版本 \(result.revision) 已保存。另有外部编辑草稿，已保留。"
        }
    }

    private func export(to destination: URL) async throws {
        guard let project, let document else { return }
        try await backend.get().export(project, revision: document.revision, to: destination)
    }

    #if DEBUG
    static func smoke(source: URL, destination: URL) async throws {
        let workspace = Workspace()
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let project = destination.appendingPathComponent("Sample.canword", isDirectory: true)
        try await workspace.importProject(source, to: project)
        guard let document = workspace.document, document.revision == 0,
              document.blocks.contains(where: { $0.kind == "table" }),
              document.blocks.contains(where: { $0.kind == "image" }),
              let paragraph = document.blocks.first(where: {
                  $0.kind == "paragraph" && $0.editable && $0.text == "这里是显式分页后的内容。"
              }) else {
            throw BackendError(message: "Fixture document did not expose its expected blocks.")
        }
        let changed = "这一段在 Can.word 桌面端保存。"
        workspace.setText(changed, for: paragraph)
        try await workspace.commitDraft()
        let reopened = Workspace()
        try await reopened.openProject(project)
        guard let after = reopened.document, after.revision == 1,
              after.blocks.first(where: { $0.id == paragraph.id })?.text == changed, !reopened.hasDraft else {
            throw BackendError(message: "Desktop reopen did not return the committed edit.")
        }
        try await reopened.export(to: destination.appendingPathComponent("Desktop-edited.docx"))
    }
    #endif
}
