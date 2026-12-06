import AppKit
import Foundation

struct CanWordPluginManifest: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let description: String?
    let command: String
    let args: [String]?
}

struct CanWordPluginInput: Encodable, Sendable {
    let documentText: String
    let selectionText: String
    let filePath: String?
}

struct CanWordPluginOutput: Decodable, Sendable {
    let replaceSelection: String?
    let insertText: String?
    let appendText: String?
    let message: String?
}

@MainActor
final class PluginManager {
    static let shared = PluginManager()

    var pluginsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
        return base.appendingPathComponent("CAN WORD/Plugins", isDirectory: true)
    }

    func ensureDirectoryAndSample() {
        try? FileManager.default.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
        let sampleManifest = pluginsDirectory.appendingPathComponent("word-clean.json")
        let sampleScript = pluginsDirectory.appendingPathComponent("word_clean.py")
        if !FileManager.default.fileExists(atPath: sampleManifest.path) {
            let manifest = CanWordPluginManifest(
                id: "word-clean",
                name: "规范化空白 (示例插件)",
                description: "清除多余行尾空格并统计字符",
                command: "/usr/bin/python3",
                args: [sampleScript.path]
            )
            if let data = try? JSONEncoder().encode(manifest) {
                try? data.write(to: sampleManifest)
            }
            let py = """
            import json, sys
            req = json.load(sys.stdin)
            sel = req.get("selectionText") or ""
            if sel:
                cleaned = "\\n".join(line.rstrip() for line in sel.splitlines())
                print(json.dumps({"replaceSelection": cleaned, "message": "已清理选中文本的行尾空格"}))
            else:
                doc = req.get("documentText") or ""
                print(json.dumps({"message": f"插件收到文档，共 {len(doc)} 个字符。选中文本后再运行可清理行尾空格。"}))
            """
            try? py.write(to: sampleScript, atomically: true, encoding: .utf8)
        }
    }

    func loadManifests() -> [CanWordPluginManifest] {
        ensureDirectoryAndSample()
        let files = (try? FileManager.default.contentsOfDirectory(at: pluginsDirectory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? JSONDecoder().decode(CanWordPluginManifest.self, from: data)
            }
            .sorted { $0.name < $1.name }
    }

    func run(_ plugin: CanWordPluginManifest, input: CanWordPluginInput) async throws -> CanWordPluginOutput {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: plugin.command)
            process.arguments = plugin.args ?? []
            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardInput = inPipe
            process.standardOutput = outPipe
            process.standardError = errPipe
            try process.run()
            let encoded = try JSONEncoder().encode(input)
            inPipe.fileHandleForWriting.write(encoded)
            try? inPipe.fileHandleForWriting.close()
            let stdoutData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let stderrData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let errText = String(data: stderrData, encoding: .utf8) ?? "插件运行失败"
                throw BackendError(message: errText)
            }
            return try JSONDecoder().decode(CanWordPluginOutput.self, from: stdoutData)
        }.value
    }
}
