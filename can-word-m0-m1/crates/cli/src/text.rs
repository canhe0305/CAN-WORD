//! `canword text`: extract plain text for pipelines such as
//! `canword text paper.docx | cantranslate translate --to en`.
//!
//! Unlike other commands, the default output is the plain text itself (stdout),
//! so it can be piped. `--json` prints a report with the text instead.
//! Read-only: never writes files.

use crate::project::{sha, MARKDOWN_PATH};
use crate::storage::{read, read_within};
use can_format::{Document, Inline, Kind, MAX_MARKDOWN};
use can_ooxml::{Package, Result, MAX_PACKAGE};
use serde_json::json;
use std::{ffi::OsString, path::Path};

/// Entry point for `canword text <input> [--json]`. Returns the process exit code.
pub fn cli(mut args: impl Iterator<Item = OsString>) -> i32 {
    let mut input = None;
    let mut as_json = false;
    for arg in args.by_ref() {
        match arg.to_str() {
            Some("--json") => as_json = true,
            Some(flag) if flag.starts_with("--") => {
                return fail(as_json, &format!("unknown option: {flag}"));
            }
            _ if input.is_none() => input = Some(arg),
            _ => return fail(as_json, "text takes exactly one input path"),
        }
    }
    let Some(input) = input else {
        return fail(as_json, "missing input path");
    };

    match extract(Path::new(&input)) {
        Ok((text, source_hash, blocks)) => {
            if as_json {
                let report = json!({
                    "reportVersion": "0.1", "operation": "text", "status": "ok",
                    "sourceHash": source_hash, "blocks": blocks,
                    "chars": text.chars().count(), "text": text
                });
                println!("{report}");
            } else {
                print!("{text}");
            }
            0
        }
        Err(error) => fail(as_json, &error.to_string()),
    }
}

fn fail(as_json: bool, message: &str) -> i32 {
    if as_json {
        let report = json!({
            "reportVersion": "0.1", "operation": "text", "status": "error",
            "diagnostics": [{ "severity": "error", "action": "blocked", "feature": "text", "message": message }]
        });
        println!("{report}");
    } else {
        eprintln!("canword text: {message}");
    }
    1
}

/// Accepts a `.docx`, a Markdown file, or an imported project directory.
/// Returns (plain text, source hash, block count).
pub(crate) fn extract(path: &Path) -> Result<(String, String, usize)> {
    let (markdown, source_hash) = if path.is_dir() {
        let bytes = read_within(path, Path::new(MARKDOWN_PATH), MAX_MARKDOWN)?;
        let hash = sha(&bytes);
        (String::from_utf8(bytes)?, hash)
    } else if is_docx(path) {
        let raw = read(path, MAX_PACKAGE)?;
        let markdown = Package::read(&raw)?.project()?.markdown();
        if markdown.len() > MAX_MARKDOWN {
            return Err("document exceeds size limits".into());
        }
        (markdown, sha(&raw))
    } else {
        let bytes = read(path, MAX_MARKDOWN)?;
        let hash = sha(&bytes);
        (String::from_utf8(bytes)?, hash)
    };
    let document = Document::parse(&markdown)?;
    Ok((render(&document), source_hash, document.blocks.len()))
}

fn is_docx(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case("docx"))
}

/// Blocks separated by a blank line; table cells by tabs; list items one per line.
/// Images, opaque and unsupported objects are skipped.
fn render(document: &Document<'_>) -> String {
    let mut parts: Vec<String> = Vec::new();
    for block in &document.blocks {
        let text = match &block.kind {
            Kind::Paragraph(items) | Kind::Heading(_, items) => inline_text(items),
            Kind::List { items, .. } => items
                .iter()
                .map(|item| inline_text(item))
                .filter(|line| !line.trim().is_empty())
                .collect::<Vec<_>>()
                .join("\n"),
            Kind::Table(table) => table
                .rows
                .iter()
                .map(|row| {
                    row.iter()
                        .map(|cell| inline_text(&cell.content))
                        .collect::<Vec<_>>()
                        .join("\t")
                })
                .collect::<Vec<_>>()
                .join("\n"),
            Kind::PageBreak | Kind::Float(_) | Kind::Opaque(_) | Kind::Unsupported(_) => {
                String::new()
            }
        };
        if !text.trim().is_empty() {
            parts.push(text);
        }
    }
    let mut out = parts.join("\n\n");
    if !out.is_empty() {
        out.push('\n');
    }
    out
}

fn inline_text(items: &[Inline]) -> String {
    let mut out = String::new();
    for item in items {
        match item {
            Inline::Text(text, _) => out.push_str(text),
            Inline::Break => out.push('\n'),
            Inline::Link { content, .. } => out.push_str(&inline_text(content)),
            Inline::Image(_) => {}
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn renders_headings_paragraphs_lists_and_tables() {
        let md = "# 标题\n\n第一段 **加粗** 和 [链接](https://example.com)。\n\n- 甲\n- 乙\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n";
        let doc = Document::parse(md).unwrap();
        let text = render(&doc);
        assert!(text.starts_with("标题\n\n第一段 加粗 和 链接。"), "{text}");
        assert!(text.contains("甲\n乙"), "{text}");
        assert!(text.contains("A\tB\n1\t2"), "{text}");
        assert!(!text.contains("**") && !text.contains("https://"), "{text}");
    }

    #[test]
    fn empty_document_is_empty_text() {
        assert_eq!(render(&Document::parse("").unwrap()), "");
    }
}
