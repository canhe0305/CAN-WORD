import Foundation

/// CAN SERIES registration: on launch, write `~/.can/apps/can-word.json` so CAN HUB and
/// sibling CAN apps can discover CAN WORD.
///
/// The file format matches `AppManifest` in `CAN-TRANSLATION/crates/can-protocol`
/// (the single definition). Capability names follow CAN-HUB/docs/series/CAPABILITIES.md.
/// Capabilities are only declared when the `canword` CLI (which serves them via CLI/MCP)
/// sits next to the app executable; the default app bundle does not ship it.
enum CanSuiteRegistration {
    static let appID = "can-word"
    static let capabilities = [
        "word.extract_text", "word.outline", "word.stats",
        "word.inspect", "word.import_docx", "word.export",
    ]

    /// Runs on a background queue; failures are logged and never affect the app.
    static func registerInBackground() {
        DispatchQueue.global(qos: .utility).async {
            do {
                try register()
            } catch {
                FileHandle.standardError.write(Data("[can-suite] register failed: \(error)\n".utf8))
            }
        }
    }

    static func canHome() -> URL {
        if let custom = ProcessInfo.processInfo.environment["CAN_SUITE_HOME"],
           !custom.trimmingCharacters(in: .whitespaces).isEmpty {
            return URL(fileURLWithPath: custom, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".can", isDirectory: true)
    }

    static func register() throws {
        guard let executable = Bundle.main.executablePath else { return }
        let cli = URL(fileURLWithPath: executable).deletingLastPathComponent().appendingPathComponent("canword").path
        let hasCLI = FileManager.default.isExecutableFile(atPath: cli)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

        let manifest: [String: Any] = [
            "protocol": 1,
            "id": appID,
            "name": "CAN WORD",
            "version": version,
            "executable": executable,
            "cli": hasCLI ? cli : NSNull(),
            "url_scheme": "canword",
            "capabilities": hasCLI ? capabilities : [],
            "updated_at_ms": UInt64(Date().timeIntervalSince1970 * 1000),
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])

        let dir = canHome().appendingPathComponent("apps", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // `.atomic` writes to a temporary file and renames it into place.
        try data.write(to: dir.appendingPathComponent("\(appID).json"), options: .atomic)
    }
}
