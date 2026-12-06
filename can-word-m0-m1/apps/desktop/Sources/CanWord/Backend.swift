import AppKit
import Foundation

struct DocumentSnapshot: Decodable, Sendable {
    let revision: UInt64
    let draft: String
    let recoveryPending: Bool
    let blocks: [DocumentBlock]

    var isCurrent: Bool { draft == "clean" && !recoveryPending }
}

struct DocumentBlock: Decodable, Identifiable, Sendable {
    let id: String
    let kind: String
    let editable: Bool
    let text: String?
    let level: Int?
    let images: [DocumentImage]?
    let header: Bool?
    let rows: [[DocumentCell]]?
    let start: UInt64?
    let items: [String]?

    var label: String {
        let preview = text?.replacingOccurrences(of: "\n", with: " ")
        switch kind {
        case "heading": return preview ?? "标题"
        case "paragraph": return preview.flatMap { $0.isEmpty ? nil : $0 } ?? images?.first?.alt ?? "正文"
        case "table": return "表格"
        case "image": return images?.first?.alt ?? "图片"
        case "list": return "列表"
        case "pageBreak": return "手动分页符"
        default: return "保留的 Word 对象"
        }
    }
}

struct DocumentImage: Decodable, Hashable, Sendable {
    let path: String
    let alt: String
    let anchor: String?
}

struct DocumentCell: Decodable, Sendable {
    let text: String
    let span: Int
    let images: [DocumentImage]
}

struct Edit: Encodable, Sendable {
    let id: String
    let text: String
}

struct SaveResult: Decodable, Sendable {
    let revision: UInt64
    let draft: String
}

struct EmptyReport: Decodable, Sendable {}

struct ImportReport: Decodable, Sendable {
    let sourceHash: String
}

struct BackendError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct Failure: Decodable {
    struct Diagnostic: Decodable { let message: String }
    let diagnostics: [Diagnostic]
}

struct Backend: Sendable {
    let executable: URL?

    init(executable: URL? = nil) throws {
        if let explicit = executable, FileManager.default.isExecutableFile(atPath: explicit.path) {
            self.executable = explicit
        } else if let bundled = Bundle.main.url(forAuxiliaryExecutable: "canword-engine"),
                  FileManager.default.isExecutableFile(atPath: bundled.path) {
            self.executable = bundled
        } else {
            self.executable = nil
        }
    }

    func open(_ project: URL) async throws -> DocumentSnapshot {
        try await request(["view", project.path])
    }

    @discardableResult
    func importDocument(_ docx: URL, to project: URL) async throws -> ImportReport {
        let report = try await Task.detached(priority: .userInitiated) {
            try RustEngineFFI.importDOCX(source: docx, to: project)
        }.value
        guard let hash = report.sourceHash else {
            throw BackendError(message: "Rust FFI 导入缺少源文件校验摘要。")
        }
        return ImportReport(sourceHash: hash)
    }

    func exportText(_ text: String, to destination: URL) async throws {
        try await exportMarkdown(text, documentURL: nil, to: destination)
    }

    func exportMarkdown(_ text: String, documentURL: URL? = nil, to destination: URL) async throws {
        let temporary = try privateDirectory("CanWord-markdown-")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let assetsDir = temporary.appendingPathComponent("assets", isDirectory: true)
        // Carry over the original Word package template (.can/original.docx) if this document was imported from DOCX,
        // preserving Word theme1.xml, styles.xml, settings.xml, fontTable.xml, headers & footers on re-export.
        if let docDir = documentURL?.deletingLastPathComponent() {
            let originalTemplate = docDir.appendingPathComponent(".can/original.docx")
            if FileManager.default.fileExists(atPath: originalTemplate.path) {
                let targetCanDir = temporary.appendingPathComponent(".can", isDirectory: true)
                try? FileManager.default.createDirectory(at: targetCanDir, withIntermediateDirectories: true)
                try? FileManager.default.copyItem(at: originalTemplate, to: targetCanDir.appendingPathComponent("original.docx"))
            }
        }
        let normalized = normalizeForCommonMarkExport(text)
        let stagedText = try stageMarkdownAssets(in: normalized, documentURL: documentURL, assetsDir: assetsDir)
        _ = try await Task.detached(priority: .userInitiated) {
            try RustEngineFFI.exportDOCX(markdown: stagedText, assetsRoot: temporary, destination: destination)
        }.value
    }

    /// Ensures consecutive single-newline paragraphs stay distinct blocks when parsed by CommonMark,
    /// while keeping `<!-- can:p ... -->` / `<!-- can:tbl ... -->` / `<!-- can:id=... -->` comments attached
    /// to their target block and keeping GFM table rows contiguous.
    private func normalizeForCommonMarkExport(_ text: String) -> String {
        let rawLines = text.components(separatedBy: "\n")
        var out = [String]()
        out.reserveCapacity(rawLines.count * 2)
        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let prev = out.last {
                let prevTrimmed = prev.trimmingCharacters(in: .whitespaces)
                let prevIsEmpty = prevTrimmed.isEmpty
                let currIsEmpty = trimmed.isEmpty
                let prevIsComment = prevTrimmed.hasPrefix("<!-- can:") && prevTrimmed.hasSuffix(" -->")
                let bothTable = prevTrimmed.hasPrefix("|") && trimmed.hasPrefix("|")
                if !prevIsEmpty && !currIsEmpty && !prevIsComment && !bothTable {
                    out.append("")
                }
            }
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    private func stageMarkdownAssets(in text: String, documentURL: URL?, assetsDir: URL) throws -> String {
        let pattern = "!\\[([^\\]\\n]*)\\]\\(([^)\\n]+)\\)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        let baseDir = documentURL?.deletingLastPathComponent()
        let result = NSMutableString(string: text)
        var imageIndex = 0
        for match in matches.reversed() {
            let alt = ns.substring(with: match.range(at: 1))
            let rawPath = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            let resolvedURL: URL? = if rawPath.hasPrefix("/") {
                URL(fileURLWithPath: rawPath)
            } else if rawPath.hasPrefix("file://") {
                URL(string: rawPath)
            } else if let baseDir {
                baseDir.appendingPathComponent(rawPath)
            } else {
                nil
            }
            guard let fileURL = resolvedURL,
                  FileManager.default.fileExists(atPath: fileURL.path),
                  let image = NSImage(contentsOf: fileURL),
                  let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let pngData = bitmap.representation(using: .png, properties: [:]) else {
                continue
            }
            imageIndex += 1
            try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            let fileName = "image-\(imageIndex).png"
            try pngData.write(to: assetsDir.appendingPathComponent(fileName))
            let replacement = "![\(alt)](assets/\(fileName))"
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }

    func save(_ edits: [Edit], in project: URL, base: UInt64) async throws -> SaveResult {
        struct Patch: Encodable { let edits: [Edit] }
        let directory = try privateDirectory("CanWord-edits-")
        defer { try? FileManager.default.removeItem(at: directory) }
        let patch = directory.appendingPathComponent("patch.json")
        try JSONEncoder().encode(Patch(edits: edits)).write(to: patch)
        return try await request(["apply", project.path, "--base", String(base), "--patch", patch.path])
    }

    func recover(_ project: URL) async throws {
        let _: EmptyReport = try await request(["recover", project.path])
    }

    func export(_ project: URL, revision: UInt64, to docx: URL) async throws {
        let _: EmptyReport = try await request([
            "export", project.path, "--base", String(revision), "--format", "docx",
            "--mode", "strict", "--out", docx.path
        ])
    }

    private func privateDirectory(_ prefix: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    private func request<Response: Decodable & Sendable>(_ arguments: [String]) async throws -> Response {
        guard let processURL = executable else {
            throw BackendError(message: "该高级项目操作需要外部 CLI 引擎 canword-engine。")
        }
        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = processURL
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let decoder = JSONDecoder()
            if process.terminationStatus != 0 {
                let failure = try? decoder.decode(Failure.self, from: bytes)
                let message = failure?.diagnostics.first?.message
                throw BackendError(message: message ?? "文档引擎意外退出（\(process.terminationStatus)）。")
            }
            do {
                return try decoder.decode(Response.self, from: bytes)
            } catch {
                throw BackendError(message: "无法读取文档引擎返回的结果。")
            }
        }.value
    }
}
