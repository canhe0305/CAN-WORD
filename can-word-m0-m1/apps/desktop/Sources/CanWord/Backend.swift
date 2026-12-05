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

struct BackendError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct Failure: Decodable {
    struct Diagnostic: Decodable { let message: String }
    let diagnostics: [Diagnostic]
}

struct Backend: Sendable {
    let executable: URL

    init(executable: URL? = nil) throws {
        guard let url = executable ?? Bundle.main.url(forAuxiliaryExecutable: "canword-engine"),
              FileManager.default.isExecutableFile(atPath: url.path) else {
            throw BackendError(message: "应用内的 Can.word 文档引擎不可用，请重新构建应用。")
        }
        self.executable = url
    }

    func open(_ project: URL) async throws -> DocumentSnapshot {
        try await request(["view", project.path])
    }

    func importDocument(_ docx: URL, to project: URL) async throws {
        let _: EmptyReport = try await request(["import", docx.path, "--out", project.path])
    }

    func save(_ edits: [Edit], in project: URL, base: UInt64) async throws -> SaveResult {
        struct Patch: Encodable { let edits: [Edit] }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CanWord-edits-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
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

    private func request<Response: Decodable & Sendable>(_ arguments: [String]) async throws -> Response {
        let processURL = executable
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
