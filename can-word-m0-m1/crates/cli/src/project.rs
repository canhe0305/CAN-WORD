use crate::storage::{read, read_within, sync_dir, write_new};
use can_document_core::{Block, Core, Replace};
use can_format::{plain, Document, Image, Inline, Kind, MAX_MARKDOWN};
use can_ooxml::{Origin, Package, Projection, Result, MAX_PACKAGE};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{collections::BTreeMap, fs, path::Path, sync::Arc};

const MAP_LIMIT: usize = 16 * 1024 * 1024;
const MAP_PATH: &str = ".can/source-map.json";
const MANIFEST_PATH: &str = ".can/manifest.json";
const ORIGINAL_PATH: &str = ".can/original.docx";
pub const MARKDOWN_PATH: &str = "document.md";
const VERSION: &str = "0.1";

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Manifest {
    format: String,
    original_sha256: String,
    assets: BTreeMap<String, String>,
}

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SourceMap {
    part: String,
    nodes: Vec<Mapping>,
}

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Mapping {
    id: String,
    xml_range: [usize; 2],
    text_range: Option<[usize; 2]>,
    opaque: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LegacyMap {
    format: String,
    original_sha: String,
    nodes: Vec<LegacyNode>,
}

#[derive(Deserialize)]
struct LegacyNode {
    id: String,
    source: String,
    index: usize,
    editable: bool,
}

fn source_map(package: &Package, projection: &Projection) -> SourceMap {
    SourceMap {
        part: package.main_part().to_owned(),
        nodes: projection
            .nodes
            .iter()
            .map(|origin| Mapping {
                id: origin.id.clone(),
                xml_range: [origin.element_range.start, origin.element_range.end],
                text_range: origin.text_range.as_ref().map(|r| [r.start, r.end]),
                opaque: origin.opaque,
            })
            .collect(),
    }
}

fn manifest(raw: &[u8], projection: &Projection) -> Manifest {
    Manifest {
        format: VERSION.to_owned(),
        original_sha256: sha(raw),
        assets: projection
            .assets
            .iter()
            .map(|(path, bytes)| (path.clone(), sha(bytes)))
            .collect(),
    }
}

pub fn sha(bytes: &[u8]) -> String {
    use std::fmt::Write as _;
    let mut hash = String::with_capacity(64);
    for byte in Sha256::digest(bytes) {
        write!(hash, "{byte:02x}").expect("writing to a String");
    }
    hash
}

pub fn import(source: &Path, project: &Path) -> Result<Value> {
    let raw = read(source, MAX_PACKAGE)?;
    let package = Package::read(&raw)?;
    let projection = package.project()?;
    let markdown = projection.markdown();
    let manifest = manifest(&raw, &projection);
    let map_bytes = serde_json::to_vec_pretty(&source_map(&package, &projection))?;
    let manifest_bytes = serde_json::to_vec_pretty(&manifest)?;
    if markdown.len() > MAX_MARKDOWN
        || map_bytes.len() > MAP_LIMIT
        || manifest_bytes.len() > MAP_LIMIT
    {
        return Err("imported project exceeds size limits".into());
    }

    // Reserve the project directory without replacing an existing directory, even if empty.
    fs::create_dir(project)?;
    fs::create_dir(project.join(".can"))?;
    if !projection.assets.is_empty() {
        fs::create_dir(project.join("assets"))?;
        for (path, bytes) in &projection.assets {
            write_new(&project.join(path), bytes)?;
        }
    }
    write_new(&project.join(MARKDOWN_PATH), markdown.as_bytes())?;
    write_new(&project.join(ORIGINAL_PATH), &raw)?;
    write_new(&project.join(MAP_PATH), &map_bytes)?;
    // An incomplete import has no commit marker and is rejected on export.
    write_new(&project.join(MANIFEST_PATH), &manifest_bytes)?;
    sync_dir(project)?;
    sync_dir(
        project
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new(".")),
    )?;
    Ok(describe(&projection, &manifest.original_sha256, "import"))
}

pub fn inspect(source: &Path) -> Result<Value> {
    if source.is_dir() {
        let export = prepare_export(source)?;
        let mut info = describe(&export.projection, &export.source_sha, "inspect");
        info["changed"] = json!(export.changed);
        return Ok(info);
    }
    let raw = read(source, MAX_PACKAGE)?;
    let package = Package::read(&raw)?;
    Ok(describe(&package.project()?, &sha(&raw), "inspect"))
}

fn describe(projection: &Projection, source_sha: &str, operation: &str) -> Value {
    let diagnostics: Vec<_> = projection.nodes.iter().filter(|node| node.opaque).map(|node| {
        json!({
            "feature": "opaque-ooxml", "nodeId": node.id, "severity": "info", "action": "preserve",
            "origin": { "xmlBytes": [node.element_range.start, node.element_range.end] },
            "message": "Original package retains this object; strict edits are unavailable."
        })
    }).collect();
    json!({
        "operation": operation,
        "sourceHash": source_sha,
        "blocks": projection.nodes.len(),
        "assets": projection.assets.keys().collect::<Vec<_>>(),
        "diagnostics": diagnostics
    })
}

pub struct Export {
    raw: Vec<u8>,
    source_sha: String,
    changed: Vec<String>,
    projection: Projection,
    markdown: Vec<u8>,
    editable: Vec<String>,
    protected: bool,
}

pub fn export(project: &Path, output: Option<&Path>) -> Result<Value> {
    let prepared = prepare_export(project)?;
    if let Some(output) = output {
        if read_within(project, Path::new(MARKDOWN_PATH), MAX_MARKDOWN)? != prepared.markdown {
            return Err("Markdown changed while preparing export".into());
        }
        write_new(output, &prepared.raw)?;
    }
    Ok(export_report(
        &prepared,
        if output.is_some() {
            "export"
        } else {
            "validate"
        },
    ))
}

pub fn export_committed(project: &Path, output: &Path, base: u64) -> Result<Value> {
    let (markdown, status) = crate::revisions::snapshot(project)?;
    if status["revision"] != base
        || status["draft"] != "clean"
        || status["recoveryPending"] != false
    {
        return Err(
            "project changed or contains a draft; reload and resolve the draft before exporting"
                .into(),
        );
    }
    let prepared = prepare_markdown(project, markdown)?;
    write_new(output, &prepared.raw)?;
    let mut report = export_report(&prepared, "export");
    report["revision"] = json!(base);
    Ok(report)
}

fn export_report(prepared: &Export, operation: &str) -> Value {
    let mut info = describe(&prepared.projection, &prepared.source_sha, operation);
    info["changed"] = json!(prepared.changed);
    info["targetHash"] = json!(sha(&prepared.raw));
    info
}

fn prepare_export(project: &Path) -> Result<Export> {
    let markdown = read_within(project, Path::new(MARKDOWN_PATH), MAX_MARKDOWN)?;
    prepare_markdown(project, markdown)
}

/// Validate a proposed Markdown snapshot through the existing strict DOCX export boundary.
pub fn verify_edit(project: &Path, markdown: Vec<u8>) -> Result<Vec<u8>> {
    Ok(prepare_markdown(project, markdown)?.markdown)
}

/// Reconstruct revision zero of an imported project without adopting its working draft.
pub fn initial_markdown(project: &Path) -> Result<Vec<u8>> {
    let original = read_within(project, Path::new(ORIGINAL_PATH), MAX_PACKAGE)?;
    let projection = Package::read(&original)?.project()?;
    let markdown = match fs::symlink_metadata(project.join(MANIFEST_PATH)) {
        Ok(_) => projection.markdown(),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            let bytes = read_within(project, Path::new(MAP_PATH), MAP_LIMIT)?;
            let legacy: LegacyMap = serde_json::from_slice(&bytes)
                .map_err(|_| "incomplete project: missing commit manifest")?;
            use std::fmt::Write;
            let mut markdown = String::new();
            for (index, node) in legacy.nodes.iter().enumerate() {
                if index > 0 {
                    markdown.push('\n');
                }
                writeln!(markdown, "<!-- can:id={} -->\n{}", node.id, node.source)?;
            }
            markdown
        }
        Err(error) => return Err(error.into()),
    };
    verify_edit(project, markdown.into_bytes())
}

fn prepare_markdown(project: &Path, markdown: Vec<u8>) -> Result<Export> {
    let original = read_within(project, Path::new(ORIGINAL_PATH), MAX_PACKAGE)?;
    let source_sha = sha(&original);
    let package = Package::read(&original)?;
    let projection = package.project()?;
    let map = read_within(project, Path::new(MAP_PATH), MAP_LIMIT)?;
    let source = std::str::from_utf8(&markdown)?;
    let document = Document::parse(source)?;
    // Unrepresented additions such as reference definitions must not disappear on export.
    let (changed, editable) = match fs::symlink_metadata(project.join(MANIFEST_PATH)) {
        Ok(_) => {
            verify_gaps(&document, &projection.front_matter)?;
            let stored: Manifest = serde_json::from_slice(&read_within(
                project,
                Path::new(MANIFEST_PATH),
                MAP_LIMIT,
            )?)?;
            let actual = manifest(&original, &projection);
            let stored_map: SourceMap = serde_json::from_slice(&map)?;
            if stored != actual || stored_map != source_map(&package, &projection) {
                return Err(
                    "original DOCX or source map does not match the project manifest".into(),
                );
            }
            for (path, checksum) in stored.assets {
                let bytes = read_within(project, Path::new(&path), MAX_PACKAGE)?;
                if sha(&bytes) != checksum {
                    return Err(format!("strict import asset changed: {path}").into());
                }
            }
            edits(&projection, &document, None)?
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            let legacy: LegacyMap = serde_json::from_slice(&map)
                .map_err(|_| "incomplete project: missing commit manifest")?;
            if legacy.format != "experimental-0.0.1" || legacy.original_sha != source_sha {
                return Err("unsupported project manifest or original hash mismatch".into());
            }
            verify_gaps(&document, "")?;
            edits(&projection, &document, Some(&legacy.nodes))?
        }
        Err(error) => return Err(error.into()),
    };
    let (changes, changed): (Vec<_>, Vec<_>) = changed.into_iter().unzip();
    let protected = package.protected_for_edits()?;
    let raw = if changes.is_empty() {
        original
    } else {
        package.patch_text(&changes)?
    };
    Ok(Export {
        raw,
        source_sha,
        changed,
        projection,
        markdown,
        editable,
        protected,
    })
}

pub fn view(project: &Path) -> Result<Value> {
    let (markdown, mut report) = crate::revisions::snapshot(project)?;
    let prepared = prepare_markdown(project, markdown)?;
    let document = Document::parse(std::str::from_utf8(&prepared.markdown)?)?;
    let can_edit =
        report["draft"] == "clean" && report["recoveryPending"] == false && !prepared.protected;
    let editable: std::collections::BTreeSet<_> =
        prepared.editable.iter().map(String::as_str).collect();
    let mut blocks = Vec::with_capacity(document.blocks.len());
    for block in document.blocks {
        let id = block.id.as_deref().ok_or("missing imported block ID")?;
        let mut row = json!({"id": id, "editable": can_edit && editable.contains(id)});
        match &block.kind {
            Kind::Paragraph(items) | Kind::Heading(_, items) => {
                let (text, images) = preview_inlines(items);
                if let Kind::Heading(level, _) = block.kind {
                    row["kind"] = json!("heading");
                    row["level"] = json!(level);
                } else {
                    row["kind"] = json!("paragraph");
                }
                row["text"] = json!(text);
                row["images"] = json!(images);
            }
            Kind::Table(table) => {
                row["kind"] = json!("table");
                row["header"] = json!(table.header);
                row["rows"] = json!(table
                    .rows
                    .iter()
                    .map(|row| row
                        .iter()
                        .map(|cell| {
                            let (text, images) = preview_inlines(&cell.content);
                            json!({"text": text, "span": cell.span, "images": images})
                        })
                        .collect::<Vec<_>>())
                    .collect::<Vec<_>>());
            }
            Kind::Float(image) => {
                row["kind"] = json!("image");
                row["images"] = json!([preview_image(image)]);
            }
            Kind::PageBreak => row["kind"] = json!("pageBreak"),
            Kind::List { start, items } => {
                row["kind"] = json!("list");
                row["start"] = json!(start);
                row["items"] = json!(items
                    .iter()
                    .map(|items| preview_inlines(items).0)
                    .collect::<Vec<_>>());
            }
            Kind::Opaque(_) | Kind::Unsupported(_) => row["kind"] = json!("opaque"),
        }
        blocks.push(row);
    }
    report["operation"] = json!("view");
    report["blocks"] = json!(blocks);
    Ok(report)
}

fn preview_inlines(items: &[Inline]) -> (String, Vec<Value>) {
    let mut text = String::new();
    let mut images = Vec::new();
    for item in items {
        match item {
            Inline::Text(value, _) => text.push_str(value),
            Inline::Break => text.push('\n'),
            Inline::Link { content, .. } => {
                let (label, nested) = preview_inlines(content);
                text.push_str(&label);
                images.extend(nested);
            }
            Inline::Image(image) => images.push(preview_image(image)),
        }
    }
    (text, images)
}

fn preview_image(image: &Image) -> Value {
    json!({"path": image.path, "alt": image.alt, "anchor": image.anchor})
}

fn verify_gaps(document: &Document<'_>, header: &str) -> Result<()> {
    let mut cursor = 0;
    let mut source_lines = document.source().split_inclusive('\n');
    for expected in header.trim_end().lines() {
        let actual = source_lines
            .next()
            .ok_or("missing imported page or style metadata")?;
        if actual.trim_end_matches(['\r', '\n']) != expected {
            return Err("strict imported edit cannot change page or style metadata".into());
        }
        cursor += actual.len();
    }
    for block in &document.blocks {
        let gap = &document.source()[cursor..block.range.start];
        let id = block
            .id
            .as_deref()
            .ok_or("imported blocks require explicit IDs")?;
        let expected = format!("<!-- can:id={id} -->");
        let mut lines = gap.lines().map(str::trim).filter(|line| !line.is_empty());
        if lines.next() != Some(expected.as_str()) || lines.next().is_some() {
            return Err(
                "unexpected metadata, reference definitions or content outside imported block"
                    .into(),
            );
        }
        cursor = block.range.end;
    }
    if !document.source()[cursor..].trim().is_empty() {
        return Err("unexpected content after imported blocks".into());
    }
    Ok(())
}

type Patch = ((std::ops::Range<usize>, String), String);
type EditProjection = (Vec<Patch>, Vec<String>);

fn edits(
    projection: &Projection,
    document: &Document<'_>,
    legacy: Option<&[LegacyNode]>,
) -> Result<EditProjection> {
    let by_id: BTreeMap<_, _> = projection
        .nodes
        .iter()
        .map(|node| (node.id.as_str(), node))
        .collect();
    // The prototype exposed one ID per original body element, including each opaque list item.
    let legacy_origins: Vec<Origin> = projection
        .original_elements
        .iter()
        .map(|(id, range)| Origin {
            id: id.clone(),
            source: format!("::opaque[{id}]"),
            element_range: range.clone(),
            text_range: None,
            opaque: true,
        })
        .collect();
    let nodes: Vec<(&Origin, &str, bool)> = if let Some(legacy) = legacy {
        if legacy.len() != legacy_origins.len() {
            return Err("legacy source map block count mismatch".into());
        }
        legacy
            .iter()
            .zip(&legacy_origins)
            .map(|(node, original)| {
                if node.id != original.id
                    || node.id
                        != format!(
                            "p-{:06}",
                            node.index.checked_add(1).ok_or("invalid legacy index")?
                        )
                {
                    return Err("legacy source map has an invalid ID or index".into());
                }
                let opaque = node.source == original.source;
                let origin = by_id.get(node.id.as_str()).copied().unwrap_or(original);
                if !opaque && origin.source != node.source {
                    let old = Document::parse(&node.source)?;
                    let new = Document::parse(&origin.source)?;
                    let (Some(old), Some(new)) = (old.blocks.first(), new.blocks.first()) else {
                        return Err("legacy source map does not match its original".into());
                    };
                    if !same_text_block(&old.kind, &new.kind) {
                        return Err("legacy source map does not match its original".into());
                    }
                }
                Ok((origin, node.source.as_str(), node.editable && !opaque))
            })
            .collect::<Result<_>>()?
    } else {
        projection
            .nodes
            .iter()
            .map(|origin| (origin, origin.source.as_str(), true))
            .collect()
    };

    if document.blocks.len() != nodes.len()
        || document
            .blocks
            .iter()
            .zip(&nodes)
            .any(|(block, (node, _, _))| block.id.as_deref() != Some(node.id.as_str()))
    {
        return Err("strict export refuses inserted, deleted or reordered imported blocks".into());
    }
    let mut core = Core::new(
        nodes
            .iter()
            .map(|(node, source, _)| Block {
                id: node.id.clone(),
                text: Arc::from(*source),
            })
            .collect(),
    )?;
    let old = core.snapshot();
    let mut result = Vec::new();
    let mut editable = Vec::new();
    let mut updates = Vec::new();
    for (block, (node, source, allow_edit)) in document.blocks.iter().zip(nodes) {
        if allow_edit
            && node.text_range.is_some()
            && matches!(&block.kind, Kind::Paragraph(items) | Kind::Heading(_, items) if plain(items).is_some())
        {
            editable.push(node.id.clone());
        }
        if block.source == source {
            continue;
        }
        let Some(range) = node.text_range.clone().filter(|_| allow_edit) else {
            return Err(format!("strict export cannot edit node {}", node.id).into());
        };
        let original_doc = Document::parse(source)?;
        let old_kind = original_doc
            .blocks
            .first()
            .ok_or("original block missing")?;
        let (before, after) = match (&old_kind.kind, &block.kind) {
            (Kind::Paragraph(before), Kind::Paragraph(after)) => (before, after),
            (Kind::Heading(a, before), Kind::Heading(b, after)) if a == b => (before, after),
            _ => {
                return Err(
                    format!("strict export cannot change block kind for {}", node.id).into(),
                )
            }
        };
        let text = plain(after).ok_or("strict imported edit requires plain text")?;
        if plain(before).as_ref() != Some(&text) {
            result.push(((range, text), node.id.clone()));
        }
        updates.push(Replace {
            id: node.id.clone(),
            text: block.source.to_owned(),
        });
    }
    if !updates.is_empty() {
        core.replace(old.revision, updates)?;
    }
    result.sort_by_key(|(change, _)| change.0.start);
    Ok((result, editable))
}

fn same_text_block(left: &Kind, right: &Kind) -> bool {
    fn normalized(inlines: &[can_format::Inline]) -> Vec<(char, can_format::Marks)> {
        inlines
            .iter()
            .flat_map(|item| match item {
                can_format::Inline::Text(text, marks) => {
                    text.chars().map(|ch| (ch, marks.clone())).collect()
                }
                _ => Vec::new(),
            })
            .collect()
    }
    let all_text = |items: &[can_format::Inline]| {
        items
            .iter()
            .all(|item| matches!(item, can_format::Inline::Text(..)))
    };
    match (left, right) {
        (Kind::Paragraph(a), Kind::Paragraph(b)) => {
            all_text(a) && all_text(b) && normalized(a) == normalized(b)
        }
        (Kind::Heading(a, left), Kind::Heading(b, right)) => {
            a == b && all_text(left) && all_text(right) && normalized(left) == normalized(right)
        }
        _ => false,
    }
}
