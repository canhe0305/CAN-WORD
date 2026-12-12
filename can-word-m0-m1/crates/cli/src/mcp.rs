//! `canword mcp`: MCP (JSON-RPC 2.0 over stdio, protocol 2024-11-05).
//!
//! Tool names follow the CAN SERIES rule "capability ID with `.` replaced by `_`"
//! (see CAN-HUB/docs/series/CAPABILITIES.md). Tool failures return `isError: true`
//! with a structured `{ code, message, retryable }` in `structuredContent`.
//! Write tools only create new paths; they never overwrite existing files.

use crate::{outline_document, project, stats_document, text};
use can_ooxml::Result;
use serde::Deserialize;
use serde_json::{json, Value};
use std::io::{BufRead, Write};
use std::path::{Path, PathBuf};

const PROTOCOL_VERSION: &str = "2024-11-05";

#[derive(Deserialize)]
struct JsonRpcRequest {
    id: Option<Value>,
    method: String,
    #[serde(default)]
    params: Value,
}

#[derive(Deserialize)]
struct ToolCall {
    name: String,
    #[serde(default)]
    arguments: Value,
}

#[derive(Deserialize)]
struct PathArgs {
    path: String,
}

#[derive(Deserialize)]
struct ImportArgs {
    input: String,
    output: String,
}

#[derive(Deserialize)]
struct ExportArgs {
    project: String,
    output: String,
}

fn path_tool(name: &str, description: &str, path_help: &str) -> Value {
    json!({
        "name": name,
        "description": description,
        "inputSchema": {
            "type": "object",
            "properties": { "path": { "type": "string", "description": path_help } },
            "required": ["path"]
        }
    })
}

fn tool_definitions() -> Value {
    json!({ "tools": [
        path_tool(
            "word_extract_text",
            "Extract plain text from a .docx, a Markdown document, or an imported CAN WORD project directory. Read-only.",
            "Path to .docx, .md, or project directory."
        ),
        path_tool(
            "word_outline",
            "List the headings (level, title) of a Markdown document. Read-only.",
            "Path to a Markdown document."
        ),
        path_tool(
            "word_stats",
            "Count bytes, characters, non-whitespace characters, lines and blocks of a Markdown document. Read-only.",
            "Path to a Markdown document."
        ),
        path_tool(
            "word_inspect",
            "Inspect a .docx or project: block count, assets, and objects preserved as opaque. Read-only.",
            "Path to .docx or project directory."
        ),
        {
            "name": "word_import_docx",
            "description": "Import a .docx into a new CAN WORD project directory (Markdown + original package). The output directory must not exist.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "input": { "type": "string", "description": "Source .docx path." },
                    "output": { "type": "string", "description": "New project directory to create." }
                },
                "required": ["input", "output"]
            }
        },
        {
            "name": "word_export",
            "description": "Export a CAN WORD project to a new .docx in strict mode (blocks on lossy changes). The output file must not exist.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "project": { "type": "string", "description": "Project directory." },
                    "output": { "type": "string", "description": "New .docx path to create." }
                },
                "required": ["project", "output"]
            }
        }
    ]})
}

fn parse<T: for<'de> Deserialize<'de>>(arguments: Value) -> Result<T> {
    serde_json::from_value(arguments).map_err(|e| format!("invalid arguments: {e}").into())
}

fn run_tool(name: &str, arguments: Value) -> std::result::Result<Value, ToolError> {
    let result = match name {
        "word_extract_text" => parse::<PathArgs>(arguments).and_then(|a| {
            let (text, source_hash, blocks) = text::extract(Path::new(&a.path))?;
            Ok(json!({ "text": text, "sourceHash": source_hash, "blocks": blocks }))
        }),
        "word_outline" => {
            parse::<PathArgs>(arguments).and_then(|a| outline_document(Path::new(&a.path)))
        }
        "word_stats" => {
            parse::<PathArgs>(arguments).and_then(|a| stats_document(Path::new(&a.path)))
        }
        "word_inspect" => {
            parse::<PathArgs>(arguments).and_then(|a| project::inspect(Path::new(&a.path)))
        }
        "word_import_docx" => parse::<ImportArgs>(arguments)
            .and_then(|a| project::import(Path::new(&a.input), &PathBuf::from(a.output))),
        "word_export" => parse::<ExportArgs>(arguments)
            .and_then(|a| project::export(Path::new(&a.project), Some(&PathBuf::from(a.output)))),
        other => {
            return Err(ToolError {
                code: "INVALID_REQUEST",
                message: format!("unknown tool: {other}"),
            })
        }
    };
    result.map_err(ToolError::from)
}

/// Error mapped to the CAN SERIES error codes.
struct ToolError {
    code: &'static str,
    message: String,
}

impl From<Box<dyn std::error::Error>> for ToolError {
    fn from(error: Box<dyn std::error::Error>) -> Self {
        let message = error.to_string();
        let io_kind = error
            .downcast_ref::<std::io::Error>()
            .map(|e| e.kind())
            .or_else(|| {
                error
                    .downcast_ref::<crate::storage::PublishError>()
                    .map(|e| e.kind())
            });
        let code = match io_kind {
            Some(std::io::ErrorKind::AlreadyExists) => "CONFLICT",
            Some(std::io::ErrorKind::NotFound | std::io::ErrorKind::InvalidInput) => {
                "INVALID_REQUEST"
            }
            _ if message.starts_with("invalid arguments") => "INVALID_REQUEST",
            _ if error.downcast_ref::<crate::revisions::Conflict>().is_some() => "CONFLICT",
            _ => "INTERNAL_ERROR",
        };
        Self { code, message }
    }
}

fn call_tool(name: &str, arguments: Value) -> Value {
    match run_tool(name, arguments) {
        Ok(data) => json!({
            "content": [{ "type": "text", "text": data.to_string() }],
            "structuredContent": data,
            "isError": false
        }),
        Err(err) => json!({
            "content": [{ "type": "text", "text": err.message }],
            "structuredContent": { "code": err.code, "message": err.message, "retryable": false },
            "isError": true
        }),
    }
}

fn ok(id: Value, result: Value) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "result": result })
}

fn err(id: Value, code: i64, message: String) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })
}

/// Handle one JSON-RPC line. Notifications (no id) return `None`.
pub fn handle_message(line: &str) -> Option<Value> {
    let line = line.trim();
    if line.is_empty() {
        return None;
    }
    let request: JsonRpcRequest = match serde_json::from_str(line) {
        Ok(request) => request,
        Err(e) => return Some(err(Value::Null, -32700, format!("parse error: {e}"))),
    };
    let id = request.id.filter(|id| !id.is_null())?;
    Some(match request.method.as_str() {
        "initialize" => ok(
            id,
            json!({
                "protocolVersion": PROTOCOL_VERSION,
                "capabilities": { "tools": {} },
                "serverInfo": { "name": "canword", "version": env!("CARGO_PKG_VERSION") }
            }),
        ),
        "ping" => ok(id, json!({})),
        "tools/list" => ok(id, tool_definitions()),
        "tools/call" => match serde_json::from_value::<ToolCall>(request.params) {
            Ok(call) => ok(id, call_tool(&call.name, call.arguments)),
            Err(e) => err(id, -32602, format!("invalid tools/call params: {e}")),
        },
        other => err(id, -32601, format!("method not supported: {other}")),
    })
}

/// Serve MCP over stdin/stdout until stdin closes. Returns the process exit code.
pub fn run_stdio() -> i32 {
    let stdin = std::io::stdin();
    let mut out = std::io::BufWriter::new(std::io::stdout().lock());
    for line in stdin.lock().lines() {
        let Ok(line) = line else { return 1 };
        if let Some(response) = handle_message(&line) {
            if serde_json::to_writer(&mut out, &response).is_err()
                || out.write_all(b"\n").is_err()
                || out.flush().is_err()
            {
                return 1;
            }
        }
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(name: &str, arguments: Value) -> Value {
        let line = json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                           "params": { "name": name, "arguments": arguments } });
        handle_message(&line.to_string()).unwrap()["result"].clone()
    }

    #[test]
    fn initialize_list_and_notifications() {
        let init = handle_message(r#"{"jsonrpc":"2.0","id":1,"method":"initialize"}"#).unwrap();
        assert_eq!(init["result"]["serverInfo"]["name"], "canword");
        assert!(
            handle_message(r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#).is_none()
        );

        let list = handle_message(r#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#).unwrap();
        let names: Vec<&str> = list["result"]["tools"]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| t["name"].as_str().unwrap())
            .collect();
        assert_eq!(
            names,
            [
                "word_extract_text",
                "word_outline",
                "word_stats",
                "word_inspect",
                "word_import_docx",
                "word_export"
            ]
        );
    }

    #[test]
    fn extract_text_and_structured_errors() {
        let dir = tempfile::TempDir::new().unwrap();
        let md = dir.path().join("a.md");
        std::fs::write(&md, "# 标题\n\n正文\n").unwrap();

        let ok = call("word_extract_text", json!({ "path": md }));
        assert_eq!(ok["isError"], false);
        assert_eq!(ok["structuredContent"]["text"], "标题\n\n正文\n");

        let missing = call(
            "word_extract_text",
            json!({ "path": dir.path().join("none.md") }),
        );
        assert_eq!(missing["isError"], true);
        assert_eq!(missing["structuredContent"]["code"], "INVALID_REQUEST");

        let bad_args = call("word_outline", json!({}));
        assert_eq!(bad_args["structuredContent"]["code"], "INVALID_REQUEST");

        let unknown = call("word_nope", json!({}));
        assert_eq!(unknown["structuredContent"]["code"], "INVALID_REQUEST");
    }

    #[test]
    fn import_refuses_existing_output() {
        let dir = tempfile::TempDir::new().unwrap();
        let md = dir.path().join("a.md");
        std::fs::write(&md, "# 标题\n").unwrap();
        let docx = dir.path().join("a.docx");
        crate::new_document(&md, Some(&docx), false).unwrap();

        let first = call(
            "word_import_docx",
            json!({ "input": docx, "output": dir.path().join("p") }),
        );
        assert_eq!(first["isError"], false, "{first}");
        let again = call(
            "word_import_docx",
            json!({ "input": docx, "output": dir.path().join("p") }),
        );
        assert_eq!(again["structuredContent"]["code"], "CONFLICT", "{again}");
    }
}
