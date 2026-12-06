import CCanEngine
import Foundation

struct RustLayoutPlan: Decodable, Sendable {
    let pageWidthPt: Float
    let pageHeightPt: Float
    let marginPt: [Float]
    let landscape: Bool
    let pageCount: Int
}

struct RustHeading: Decodable, Sendable {
    let level: Int
    let title: String
    let byteStart: Int
}

struct RustAnalysisReport: Decodable, Sendable {
    let ok: Bool
    let error: String?
    let elapsedUs: UInt64?
    let bytes: Int?
    let chars: Int?
    let nonWhitespaceChars: Int?
    let blocks: Int?
    let headings: [RustHeading]?
    let layout: RustLayoutPlan?
}

struct RustExportReport: Decodable, Sendable {
    let ok: Bool
    let error: String?
    let bytes: Int?
    let elapsedUs: UInt64?
}

struct RustImportReport: Decodable, Sendable {
    let ok: Bool
    let error: String?
    let sourceHash: String?
    let markdownPath: String?
    let assets: Int?
    let landscape: Bool?
    let pageWidthPt: Float?
    let pageHeightPt: Float?
    let marginLeftPt: Float?
    let marginRightPt: Float?
    let marginTopPt: Float?
    let marginBottomPt: Float?
    let defaultFontFamily: String?
    let defaultFontSizePt: Float?
    let headerText: String?
    let footerText: String?
    let differentFirstPage: Bool?
    let docGridLinePitchPt: Float?
    let elapsedUs: UInt64?
}

enum RustEngineFFI {
    static func analyzeMarkdown(_ markdown: String) -> RustAnalysisReport? {
        markdown.withCString { cstr in
            guard let rawPtr = can_engine_analyze_markdown(cstr) else { return nil }
            defer { can_engine_free_string(rawPtr) }
            let jsonText = String(cString: rawPtr)
            return try? JSONDecoder().decode(RustAnalysisReport.self, from: Data(jsonText.utf8))
        }
    }

    static func exportDOCX(markdown: String, assetsRoot: URL, destination: URL) throws -> RustExportReport {
        let jsonText: String = markdown.withCString { mdPtr in
            assetsRoot.path.withCString { rootPtr in
                destination.path.withCString { outPtr in
                    guard let rawPtr = can_engine_export_docx(mdPtr, rootPtr, outPtr) else {
                        return #"{"ok":false,"error":"FFI returned null"}"#
                    }
                    defer { can_engine_free_string(rawPtr) }
                    return String(cString: rawPtr)
                }
            }
        }
        let report = try JSONDecoder().decode(RustExportReport.self, from: Data(jsonText.utf8))
        if !report.ok {
            throw BackendError(message: report.error ?? "Rust FFI 导出 DOCX 失败")
        }
        return report
    }

    static func importDOCX(source: URL, to projectDir: URL) throws -> RustImportReport {
        let jsonText: String = source.path.withCString { srcPtr in
            projectDir.path.withCString { outPtr in
                guard let rawPtr = can_engine_import_docx(srcPtr, outPtr) else {
                    return #"{"ok":false,"error":"FFI returned null"}"#
                }
                defer { can_engine_free_string(rawPtr) }
                return String(cString: rawPtr)
            }
        }
        let report = try JSONDecoder().decode(RustImportReport.self, from: Data(jsonText.utf8))
        if !report.ok {
            throw BackendError(message: report.error ?? "Rust FFI 导入 DOCX 失败")
        }
        return report
    }
}
