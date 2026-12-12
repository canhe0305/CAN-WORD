mod mcp;
mod project;
mod revisions;
mod storage;
mod text;

use can_format::{Document, Inline, Kind, MAX_MARKDOWN};
use can_ooxml::Result;
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    ffi::OsString,
    path::{Path, PathBuf},
};

const HELP: &str = "Can.word headless conversion prototype
  canword import input.docx --out project/
  canword new document.md --out output.docx [--plain-text]
  canword format document.md --out formatted.md
  canword status project/ [--json]
  canword view project/ [--json]
  canword apply project/ --base REV --patch changes.json [--json]
  canword recover project/ [--json]
  canword export project/ --format docx --mode strict [--base REV] --out output.docx
  canword validate document.md|project/ [--json]
  canword inspect input.docx|project/ [--json]
  canword outline document.md [--json]
  canword stats document.md [--json]
  canword text input.docx|document.md|project/ [--json]
  canword mcp                  (MCP JSON-RPC 2.0 over stdio)
  canword plugins <plugins-dir> [--json]

Reports are JSON (except `text`, which prints plain text unless --json). Output paths must be new.";

fn main() {
    let mut args = std::env::args_os().skip(1);
    let command = args.next();
    let operation = command
        .as_deref()
        .and_then(|arg| arg.to_str())
        .unwrap_or("");
    if matches!(operation, "-h" | "--help" | "help") {
        println!("{HELP}");
        return;
    }
    if operation == "text" {
        std::process::exit(text::cli(args));
    }
    if operation == "mcp" {
        std::process::exit(mcp::run_stdio());
    }
    let mode = if operation == "format" {
        "canonical"
    } else {
        "strict"
    };
    match run(operation, args) {
        Ok(mut report) => {
            report["reportVersion"] = json!("0.1");
            report["mode"] = json!(mode);
            report["status"] = json!("ok");
            println!("{report}");
        }
        Err(error) => {
            let conflict = error.downcast_ref::<revisions::Conflict>();
            let location = error
                .downcast_ref::<can_format::Error>()
                .and_then(|error| error.range.as_ref())
                .map(|range| [range.start, range.end]);
            println!(
                "{}",
                json!({
                    "reportVersion": "0.1", "operation": operation, "mode": mode, "status": if conflict.is_some() { "conflict" } else { "error" },
                    "diagnostics": [{
                        "severity": "error", "action": "blocked", "feature": "conversion",
                        "message": error.to_string(), "sourceLocation": location,
                        "code": conflict.map(|item| item.code), "draftBackup": conflict.and_then(|item| item.backup.as_ref())
                    }]
                })
            );
            std::process::exit(if conflict.is_some() { 3 } else { 1 });
        }
    }
}

fn run(operation: &str, mut args: impl Iterator<Item = OsString>) -> Result<Value> {
    if !matches!(
        operation,
        "import"
            | "new"
            | "format"
            | "export"
            | "validate"
            | "inspect"
            | "apply"
            | "status"
            | "view"
            | "recover"
            | "outline"
            | "stats"
            | "plugins"
    ) {
        return Err("unknown or missing command; run canword --help".into());
    }
    let path = PathBuf::from(args.next().ok_or("missing input path")?);
    let mut options = BTreeMap::new();
    while let Some(option) = args.next() {
        let flag = option.to_str().ok_or("option must be UTF-8")?;
        let option = match flag {
            "--out" | "--format" | "--mode" | "--base" | "--patch" => {
                args.next().ok_or("missing option value")?
            }
            "--json" | "--plain-text" => OsString::new(),
            _ => return Err(format!("unknown option: {flag}").into()),
        };
        if options.insert(flag.to_owned(), option).is_some() {
            return Err(format!("duplicate option: {flag}").into());
        }
    }
    options.remove("--json");
    let out = options.remove("--out").map(PathBuf::from);
    if operation == "export"
        && (options
            .remove("--format")
            .is_some_and(|value| value != "docx")
            || options
                .remove("--mode")
                .is_some_and(|value| value != "strict"))
    {
        return Err("supported output is --format docx --mode strict".into());
    }
    let plain_text = operation == "new" && options.remove("--plain-text").is_some();
    if operation == "apply" {
        let base = options.remove("--base").ok_or("--base is required")?;
        let base = base.to_str().ok_or("revision must be UTF-8")?.parse()?;
        let patch = options
            .remove("--patch")
            .map(PathBuf::from)
            .ok_or("--patch is required")?;
        if !options.is_empty() || out.is_some() {
            return Err("unexpected option for apply".into());
        }
        return revisions::apply(&path, base, &patch);
    }
    if operation == "export" {
        if let Some(base) = options.remove("--base") {
            if !options.is_empty() {
                return Err("unexpected option for export".into());
            }
            let base = base.to_str().ok_or("revision must be UTF-8")?.parse()?;
            let output = out.as_deref().ok_or("--out is required")?;
            return project::export_committed(&path, output, base);
        }
    }
    if !options.is_empty()
        || out.is_some()
            && matches!(
                operation,
                "validate"
                    | "inspect"
                    | "status"
                    | "view"
                    | "recover"
                    | "outline"
                    | "stats"
                    | "plugins"
            )
    {
        return Err("unexpected option for the selected command".into());
    }

    let output = || out.as_deref().ok_or("--out is required");
    match operation {
        "import" => project::import(&path, output()?),
        "new" => new_document(&path, Some(output()?), plain_text),
        "format" => format_document(&path, output()?),
        "export" => project::export(&path, Some(output()?)),
        "validate" if path.is_dir() => project::export(&path, None),
        "validate" => new_document(&path, None, false),
        "inspect" => project::inspect(&path),
        "status" => revisions::status(&path),
        "view" => project::view(&path),
        "recover" => revisions::recover(&path),
        "outline" => outline_document(&path),
        "stats" => stats_document(&path),
        "plugins" => list_plugins(&path),
        _ => unreachable!(),
    }
}

fn outline_document(path: &Path) -> Result<Value> {
    let source = storage::read(path, MAX_MARKDOWN)?;
    let text = std::str::from_utf8(&source)?;
    let document = Document::parse(text)?;
    let headings: Vec<Value> = document
        .blocks
        .iter()
        .filter_map(|block| match &block.kind {
            Kind::Heading(level, inlines) => {
                let title: String = inlines
                    .iter()
                    .filter_map(|i| match i {
                        Inline::Text(t, _) => Some(t.as_str()),
                        _ => None,
                    })
                    .collect();
                Some(json!({
                    "id": block.id,
                    "level": level,
                    "title": title,
                    "bytes": [block.range.start, block.range.end]
                }))
            }
            _ => None,
        })
        .collect();
    Ok(json!({
        "operation": "outline",
        "headings": headings,
        "count": headings.len()
    }))
}

fn stats_document(path: &Path) -> Result<Value> {
    let source = storage::read(path, MAX_MARKDOWN)?;
    let text = std::str::from_utf8(&source)?;
    let document = Document::parse(text)?;
    let chars = text.chars().count();
    let non_space_chars = text.chars().filter(|c| !c.is_whitespace()).count();
    let lines = if text.is_empty() {
        0
    } else {
        text.lines().count()
    };
    Ok(json!({
        "operation": "stats",
        "bytes": source.len(),
        "chars": chars,
        "nonWhitespaceChars": non_space_chars,
        "lines": lines,
        "blocks": document.blocks.len()
    }))
}

fn list_plugins(dir: &Path) -> Result<Value> {
    let mut plugins = Vec::new();
    if dir.is_dir() {
        for entry in std::fs::read_dir(dir)? {
            let entry = entry?;
            let path = entry.path();
            if path.extension().and_then(|e| e.to_str()) == Some("json") {
                if let Ok(raw) = std::fs::read_to_string(&path) {
                    if let Ok(manifest) = serde_json::from_str::<Value>(&raw) {
                        plugins.push(manifest);
                    }
                }
            }
        }
    }
    Ok(json!({
        "operation": "plugins",
        "directory": dir,
        "plugins": plugins
    }))
}

fn format_document(path: &Path, output: &Path) -> Result<Value> {
    let source = storage::read(path, MAX_MARKDOWN)?;
    let document = Document::parse(std::str::from_utf8(&source)?)?;
    let formatted = document.canonical_markdown()?;
    if storage::read(path, MAX_MARKDOWN)? != source {
        return Err("Markdown changed while preparing formatted output".into());
    }
    let bytes = formatted.markdown.as_bytes();
    storage::write_new(output, bytes)?;
    let diagnostics = if formatted.skipped_rewrites {
        vec![json!({
            "severity": "warning", "feature": "markdown-format", "action": "preserve",
            "message": "Rewriting the source would change parsing. Only line endings were normalized."
        })]
    } else {
        Vec::new()
    };
    Ok(json!({
        "operation": "format", "targetFormat": "markdown",
        "sourceHash": project::sha(&source), "targetHash": project::sha(bytes),
        "changed": source != bytes, "diagnostics": diagnostics
    }))
}

fn new_document(path: &Path, output: Option<&Path>, plain_text: bool) -> Result<Value> {
    let source = storage::read(path, MAX_MARKDOWN)?;
    let text = std::str::from_utf8(&source)?;
    let normalized;
    let document = if plain_text {
        normalized = text.replace("\r\n", "\n").replace('\r', "\n");
        Document::from_plain_text(&normalized)?
    } else {
        Document::parse(text)?
    };
    let root = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let raw = can_ooxml::generate(&document, |asset| {
        storage::read_within(root, asset, 16 * 1024 * 1024)
    })?;
    if let Some(output) = output {
        if storage::read(path, MAX_MARKDOWN)? != source {
            return Err("Markdown changed while preparing new DOCX".into());
        }
        storage::write_new(output, &raw)?;
    }
    let mut diagnostics = Vec::new();
    for block in &document.blocks {
        let image = match &block.kind {
            Kind::Float(image) => Some(image),
            Kind::Paragraph(items) => match items.as_slice() {
                [Inline::Image(image)] => Some(image),
                _ => None,
            },
            _ => None,
        };
        if let Some(image) = image.filter(|image| image.percentage) {
            diagnostics.push(json!({
                "severity": "warning", "feature": "image-width", "nodeId": image.id, "action": "resolve-extent",
                "lossType": "dynamic-layout", "message": "DOCX stores the resolved width in EMU; Markdown retains the percentage.",
                "sourceLocation": [block.range.start, block.range.end]
            }));
        }
    }
    Ok(json!({
        "operation": if output.is_some() { "new" } else { "validate" },
        "targetFormat": "docx", "sourceHash": project::sha(&source), "targetHash": project::sha(&raw),
        "blocks": document.blocks.len(), "diagnostics": diagnostics
    }))
}
