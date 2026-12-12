import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct CanWordApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = Workspace.shared

    init() {
        #if DEBUG
        if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--typing-bench" {
            Task { @MainActor in
                do {
                    try Workspace.typingBenchmark()
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                    exit(1)
                }
            }
        } else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--writing-smoke" {
            let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            Task { @MainActor in
                do {
                    try await Workspace.writingSmoke(destination: destination)
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                    exit(1)
                }
            }
        } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--smoke" {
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
        Window("CAN WORD", id: "workspace") {
            WorkspaceView(model: model)
                .preferredColorScheme(.light)
                .frame(minWidth: 740, minHeight: 520)
                .onAppear {
                    NSApp.appearance = NSAppearance(named: .aqua)
                }
                .onOpenURL { url in
                    model.handleIncomingURLs([url])
                }
        }
        .defaultSize(width: 980, height: 680)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建文档", action: model.newDocument)
                    .keyboardShortcut("n")
                Button("打开…", action: model.chooseDocument)
                    .keyboardShortcut("o")
                Menu("打开最近") {
                    ForEach(NSDocumentController.shared.recentDocumentURLs, id: \.self) { url in
                        Button(url.lastPathComponent) { model.openFile(url) }
                    }
                }
                Button("打开 CAN WORD 项目…", action: model.chooseProject)
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(model.hasDraft || model.busy)
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存", action: model.saveActiveDocument)
                    .keyboardShortcut("s")
                Button("导出…", action: model.exportActiveDocument)
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandGroup(after: .sidebar) {
                Button("切换侧栏") {
                    NSApp.sendAction(#selector(WritingDocument.toggleSidebar(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("\\", modifiers: [.command])
                Button("显示 / 隐藏标尺") {
                    NSApp.sendAction(#selector(WritingDocument.toggleRulers(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("r", modifiers: [.command])
                Button("上一个文档") {
                    NSApp.sendAction(#selector(WritingDocument.cyclePreviousDocument(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                Button("下一个文档") {
                    NSApp.sendAction(#selector(WritingDocument.cycleNextDocument(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var workspace: Workspace { Workspace.shared }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        CanSuiteRegistration.registerInBackground()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
            NSApp.activate(ignoringOtherApps: true)
            if self.workspace.hasPendingOrOpenDocuments {
                return
            }
            let hasVisible = NSApp.windows.contains { $0.isVisible && $0.frame.width > 100 && $0.frame.height > 100 }
            if !hasVisible {
                if let welcome = NSApp.windows.first(where: { $0.title == "CAN WORD" || $0.windowController?.document == nil }) {
                    welcome.makeKeyAndOrderFront(nil)
                } else {
                    self.workspace.newDocument()
                }
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if let welcome = NSApp.windows.first(where: { $0.title == "CAN WORD" || $0.windowController?.document == nil }) {
                welcome.makeKeyAndOrderFront(nil)
            } else {
                workspace.newDocument()
            }
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        workspace.handleIncomingURLs(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if workspace.busy {
            return .terminateCancel
        }
        if workspace.hasDraft {
            let alert = NSAlert()
            alert.messageText = "关闭前保留编辑？"
            alert.informativeText = "导入的 Word 项目有未保存的编辑。"
            alert.addButton(withTitle: "返回文档")
            alert.addButton(withTitle: "丢弃并关闭")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        let controller = NSDocumentController.shared
        guard controller.hasEditedDocuments else { return .terminateNow }
        controller.reviewUnsavedDocuments(
            withAlertTitle: nil, cancellable: true, delegate: self,
            didReviewAllSelector: #selector(didReviewDocuments(_:shouldTerminate:contextInfo:)),
            contextInfo: nil
        )
        return .terminateLater
    }

    @objc private func didReviewDocuments(_ controller: NSDocumentController,
                                          shouldTerminate: Bool,
                                          contextInfo: UnsafeMutableRawPointer?) {
        NSApp.reply(toApplicationShouldTerminate: shouldTerminate)
    }
}

@Observable @MainActor
final class Workspace {
    static let shared = Workspace()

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

    private var openQueue: [URL] = []
    private var drainingOpenQueue = false

    var hasPendingOrOpenDocuments: Bool {
        !openQueue.isEmpty || drainingOpenQueue || busy || !NSDocumentController.shared.documents.isEmpty
    }

    func handleIncomingURLs(_ urls: [URL]) {
        let resolved = urls.compactMap(Self.resolveIncomingURL)
        guard !resolved.isEmpty else { return }
        enqueueOpenFiles(resolved)
    }

    private static func resolveIncomingURL(_ url: URL) -> URL? {
        if url.isFileURL {
            return url.standardizedFileURL
        }
        if url.scheme?.lowercased() == "canword",
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let rawPath = comps.queryItems?.first(where: { $0.name == "path" })?.value,
           !rawPath.isEmpty {
            return URL(fileURLWithPath: rawPath).standardizedFileURL
        }
        return nil
    }

    func newDocument() {
        let document = WritingDocument()
        document.fileType = UTType.canWordMarkdown.identifier
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        NSApp.activate(ignoringOtherApps: true)
        document.windowControllers.first?.window?.makeKeyAndOrderFront(nil)
    }

    func chooseDocument() {
        chooseFile(types: [.canWordDOCX, .canWordMarkdown, .plainText])
    }

    private func chooseFile(types: [UTType]) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        enqueueOpenFiles(panel.urls)
    }

    func openFile(_ input: URL) {
        enqueueOpenFiles([input])
    }

    func enqueueOpenFiles(_ inputs: [URL]) {
        for url in inputs {
            let std = url.standardizedFileURL
            if !openQueue.contains(std) {
                openQueue.append(std)
            }
        }
        drainOpenQueueIfNeeded()
    }

    private func drainOpenQueueIfNeeded() {
        guard !drainingOpenQueue else { return }
        drainingOpenQueue = true
        Task { @MainActor in
            defer { self.drainingOpenQueue = false }
            while !self.openQueue.isEmpty {
                let next = self.openQueue.removeFirst()
                await self.openSingleFile(next)
            }
        }
    }

    private func openSingleFile(_ input: URL) async {
        if input.pathExtension.lowercased() == "docx" {
            busy = true
            defer { busy = false }
            do {
                try await WritingDocument.openDOCXInNewWindow(input)
                NSDocumentController.shared.noteNewRecentDocumentURL(input)
            } catch {
                self.error = error.localizedDescription
            }
        } else {
            do {
                _ = try await NSDocumentController.shared.openDocument(withContentsOf: input, display: true)
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                NSApp.presentError(error)
            }
        }
    }

    private var activeWritingDocument: WritingDocument? {
        (NSApp.keyWindow ?? NSApp.mainWindow)?.windowController?.document as? WritingDocument
    }

    func saveActiveDocument() {
        if let native = activeWritingDocument {
            native.save(nil)
        } else if canSave {
            save()
        }
    }

    func exportActiveDocument() {
        if let native = activeWritingDocument {
            native.exportWord()
        } else {
            chooseExport()
        }
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "选择含 document.md 的 CAN WORD 项目文件夹"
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

    private func openImportedInOnlyOffice(_ project: URL, sourceDOCX: URL) async throws {
        let mdURL = project.appendingPathComponent("document.md")
        let data = try Data(contentsOf: mdURL)
        let doc = WritingDocument()
        doc.linkedAssetBaseURL = mdURL
        doc.displayName = sourceDOCX.deletingPathExtension().lastPathComponent
        doc.conversionNotice = "已将 Word 文档「\(sourceDOCX.lastPathComponent)」转换为 CAN WORD 原生 Markdown 工作区打开（原 .docx 已保留，修改后可重新导出为 .docx）。"
        try doc.read(from: data, ofType: UTType.canWordMarkdown.identifier)
        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        doc.showWindows()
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
    static func typingBenchmark() throws {
        for paragraphs in [1_000, 10_000] {
            let line = "本段用于测量本地连续输入。English text and emoji 😀.\n"
            let source = String(repeating: line, count: paragraphs)
            let document = WritingDocument()
            try document.read(from: Data(source.utf8), ofType: UTType.canWordMarkdown.identifier)
            document.makeWindowControllers()
            guard let editor = document.testEditor, editor.layoutManager != nil || editor.textLayoutManager != nil else {
                throw BackendError(message: "Paginated editor did not initialize.")
            }
            let offset = (line as NSString).length * (paragraphs / 2)
            var times = [Double]()
            for index in 0..<110 {
                let replacement = index.isMultiple(of: 2) ? "甲" : "本"
                let started = DispatchTime.now().uptimeNanoseconds
                editor.insertText(replacement, replacementRange: NSRange(location: offset, length: 1))
                let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
                if index >= 10 {
                    times.append(milliseconds)
                }
            }
            guard editor.string == source else {
                throw BackendError(message: "Typing benchmark did not return the expected document text.")
            }
            times.sort()
            print("paragraphs=\(paragraphs) bytes=\(source.utf8.count) samples=\(times.count) "
                  + "p50_ms=\(times[49]) p95_ms=\(times[94]) p99_ms=\(times[98])")
        }
        print("Scope: synchronous NSTextView.insertText calls; debug build; no display timing or cross-app comparison.")
    }

    static func writingSmoke(destination: URL) async throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let document = WritingDocument()
        document.makeWindowControllers()
        guard let editor = document.testEditor, editor.layoutManager != nil || editor.textLayoutManager != nil else {
            throw BackendError(message: "Paginated editor did not initialize.")
        }
        let opening = "第一段可以在任何位置编辑。\n\n第二段正文。\n第三段 😀"
        editor.insertText(opening, replacementRange: NSRange(location: 0, length: 0))
        editor.insertText("新增：", replacementRange: NSRange(location: 0, length: 0))
        let edited = "新增：" + opening
        guard editor.string == edited, document.isDocumentEdited else {
            throw BackendError(message: "Continuous text or native change tracking did not match.")
        }
        let file = destination.appendingPathComponent("Writing.md")
        try document.data(ofType: UTType.canWordMarkdown.identifier).write(to: file, options: .withoutOverwriting)
        let reopened = WritingDocument()
        try reopened.read(from: Data(contentsOf: file), ofType: UTType.canWordMarkdown.identifier)
        reopened.makeWindowControllers()
        guard reopened.testEditor?.string == edited else {
            throw BackendError(message: "Reopened Markdown did not match the typed document.")
        }
        try await Backend().exportText(edited, to: destination.appendingPathComponent("Writing.docx"))
        print("Verified TextKit 2 multiline input, insertion, dirty tracking, Markdown reopen and literal DOCX export.")
    }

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
        let changed = "这一段在 CAN WORD 桌面端保存。"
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

private struct ImportedProject: Sendable {
    let project: URL
    let sourceHash: String

    static func location(for input: URL) async throws -> ImportedProject {
        try await Task.detached(priority: .userInitiated) {
            let file = input.resolvingSymlinksInPath().standardizedFileURL
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            let limit = 64 * 1024 * 1024
            guard values.isRegularFile == true, let size = values.fileSize, size <= limit else {
                throw BackendError(message: "请选择 64 MiB 以内的 Word 文件。")
            }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var hash = SHA256()
            var bytesRead = 0
            while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
                bytesRead += chunk.count
                guard bytesRead <= limit else { throw BackendError(message: "Word 文件大小超出限制。") }
                hash.update(data: chunk)
            }
            let contents = hash.finalize().map { String(format: "%02x", $0) }.joined()
            let identity = SHA256.hash(data: Data((file.path + "\0" + contents).utf8))
                .prefix(12).map { String(format: "%02x", $0) }.joined()
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
                .appendingPathComponent("CAN WORD", isDirectory: true)
                .appendingPathComponent("Imported Documents", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let stem = String(file.deletingPathExtension().lastPathComponent.prefix(48))
            let name = stem.isEmpty ? "Word" : stem
            return ImportedProject(project: root.appendingPathComponent("\(name)-\(identity).canword", isDirectory: true),
                                   sourceHash: contents)
        }.value
    }
}
