use crate::{fail, Result, R, W};
use roxmltree::{Document, ParsingOptions};
use std::{
    collections::{BTreeMap, BTreeSet},
    io::{Cursor, Read, Write},
};
use zip::{write::SimpleFileOptions, CompressionMethod, ZipArchive, ZipWriter};

pub const MAX_PACKAGE: usize = 64 * 1024 * 1024;
const MAX_PARTS: usize = 4096;
const MAX_XML: usize = 16 * 1024 * 1024;
const RELS: &str = "http://schemas.openxmlformats.org/package/2006/relationships";
const TYPES: &str = "http://schemas.openxmlformats.org/package/2006/content-types";
pub(crate) const MAIN_TYPE: &str =
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml";
const REL_TYPE: &str = "application/vnd.openxmlformats-package.relationships+xml";

#[derive(Debug)]
pub struct Package {
    pub(crate) parts: BTreeMap<String, Vec<u8>>,
    pub(crate) relationships: BTreeMap<String, BTreeMap<String, Relationship>>,
    pub(crate) types: BTreeMap<String, String>,
    pub(crate) main: String,
}

#[derive(Debug)]
pub(crate) struct Relationship {
    pub(crate) kind: String,
    pub(crate) target: String,
    pub(crate) external: bool,
}

impl Package {
    pub fn read(raw: &[u8]) -> Result<Self> {
        if raw.len() > MAX_PACKAGE {
            return fail("compressed DOCX size limit exceeded");
        }
        let mut archive = ZipArchive::new(Cursor::new(raw))?;
        if archive.len() > MAX_PARTS {
            return fail("ZIP entry limit exceeded");
        }
        let mut parts = BTreeMap::new();
        let mut seen = BTreeSet::new();
        let mut total = 0usize;
        for index in 0..archive.len() {
            let mut entry = archive.by_index(index)?;
            let name = std::str::from_utf8(entry.name_raw())?.to_owned();
            let trimmed = name.strip_suffix('/').unwrap_or(&name);
            if !valid_path(trimmed)
                || entry.is_symlink()
                || entry.encrypted()
                || !seen.insert(trimmed.to_ascii_lowercase())
            {
                return fail(format!("unsafe or duplicate ZIP path: {name}"));
            }
            let lower = trimmed.to_ascii_lowercase();
            if lower.contains("vbaproject") || lower.starts_with("_xmlsignatures/") {
                return fail("macro-enabled or signed packages are unsupported");
            }
            let size = usize::try_from(entry.size())?;
            if size > MAX_PACKAGE - total {
                return fail("ZIP expansion limit exceeded");
            }
            if entry.is_dir() {
                if size != 0 {
                    return fail("ZIP directory has unexpected payload");
                }
                continue;
            }
            let mut bytes = Vec::with_capacity(size.min(256 * 1024));
            (&mut entry).take(size as u64 + 1).read_to_end(&mut bytes)?;
            if bytes.len() != size {
                return fail("ZIP entry size mismatch");
            }
            total += size;
            parts.insert(name, bytes);
        }
        Self::check(parts)
    }

    fn check(parts: BTreeMap<String, Vec<u8>>) -> Result<Self> {
        let types_xml = parts
            .get("[Content_Types].xml")
            .ok_or("missing [Content_Types].xml")?;
        let types = types_for(&parts, types_xml)?;
        let mut relationships = BTreeMap::new();
        for (name, data) in &parts {
            if name == "[Content_Types].xml" {
                continue;
            }
            if name.ends_with(".rels") {
                if types[name] != REL_TYPE {
                    return fail("relationship part has incorrect content type");
                }
                let owner = owner_of(name)?;
                if !owner.is_empty()
                    && (!parts.contains_key(&owner)
                        || owner.ends_with(".rels")
                        || owner == "[Content_Types].xml")
                {
                    return fail(format!("relationship owner is missing or invalid: {owner}"));
                }
                let rels = parse_relationships(&owner, data, &parts)?;
                if relationships.insert(owner, rels).is_some() {
                    return fail("duplicate relationship owner");
                }
            } else if types[name] == REL_TYPE {
                return fail("relationship content type outside relationship part");
            }
        }
        let root = relationships
            .get("")
            .ok_or("missing package relationships")?;
        let kind = format!("{R}/officeDocument");
        let mut document_links = root.values().filter(|rel| rel.kind == kind);
        let source = document_links
            .next()
            .ok_or("missing Transitional Office document relationship")?;
        if source.external || document_links.next().is_some() || types[&source.target] != MAIN_TYPE
        {
            return fail("expected a single internal WordprocessingML DOCX main part");
        }
        for (name, data) in &parts {
            if name == "[Content_Types].xml" || name.ends_with(".rels") {
                continue;
            }
            let content_type = &types[name];
            if name.ends_with(".xml")
                || content_type.ends_with("+xml")
                || content_type.ends_with("/xml")
            {
                let parsed = xml(data)?;
                for node in parsed.descendants().filter(roxmltree::Node::is_element) {
                    for attr in node.attributes().filter(|a| a.namespace() == Some(R)) {
                        if !relationships
                            .get(name)
                            .is_some_and(|rels| rels.contains_key(attr.value()))
                        {
                            return fail(format!(
                                "undeclared XML relationship in {name}: {}",
                                attr.value()
                            ));
                        }
                    }
                }
            }
        }
        let main = source.target.clone();
        let parsed = xml(&parts[&main])?;
        body(&parsed)?;
        Ok(Self {
            parts,
            relationships,
            types,
            main,
        })
    }

    pub fn main_part(&self) -> &str {
        &self.main
    }

    pub fn parts(&self) -> &BTreeMap<String, Vec<u8>> {
        &self.parts
    }

    pub(crate) fn relationship(&self, owner: &str, id: &str) -> Option<&Relationship> {
        self.relationships.get(owner)?.get(id)
    }

    pub(crate) fn protected_for_edits(&self) -> Result<bool> {
        let Some(rels) = self.relationships.get(&self.main) else {
            return Ok(false);
        };
        for rel in rels
            .values()
            .filter(|r| r.kind == format!("{R}/settings") && !r.external)
        {
            let parsed = xml(&self.parts[&rel.target])?;
            for node in parsed.descendants() {
                if node.has_tag_name((W, "writeProtection"))
                    || node.has_tag_name((W, "documentProtection"))
                        && !matches!(
                            node.attribute((W, "enforcement")),
                            Some("0" | "false" | "off")
                        )
                {
                    return Ok(true);
                }
                if node.has_tag_name((W, "trackRevisions"))
                    && !matches!(node.attribute((W, "val")), Some("0" | "false" | "off"))
                {
                    return Ok(true);
                }
            }
        }
        Ok(false)
    }
}

pub(crate) fn zip_parts(parts: &BTreeMap<String, Vec<u8>>) -> Result<Vec<u8>> {
    if parts.len() > MAX_PARTS || parts.values().map(Vec::len).sum::<usize>() > MAX_PACKAGE {
        return fail("output DOCX exceeds package limits");
    }
    let mut writer = ZipWriter::new(Cursor::new(Vec::new()));
    let options = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
    for (name, data) in parts {
        writer.start_file(name, options)?;
        writer.write_all(data)?;
    }
    Ok(writer.finish()?.into_inner())
}

pub(crate) fn xml(bytes: &[u8]) -> Result<Document<'_>> {
    if bytes.len() > MAX_XML {
        return fail("XML part size limit exceeded");
    }
    let text = std::str::from_utf8(bytes)?;
    if text.contains("<!DOCTYPE") {
        return fail("XML DTD is forbidden");
    }
    let doc = Document::parse_with_options(
        text,
        ParsingOptions {
            nodes_limit: 500_000,
            ..ParsingOptions::default()
        },
    )?;
    let mut ancestors = Vec::new();
    for node in doc.descendants().filter(roxmltree::Node::is_element) {
        while ancestors
            .last()
            .is_some_and(|&end| end <= node.range().start)
        {
            ancestors.pop();
        }
        ancestors.push(node.range().end);
        if ancestors.len() > 128 {
            return fail("XML depth limit exceeded");
        }
    }
    Ok(doc)
}

pub(crate) fn body<'a, 'b>(doc: &'a Document<'b>) -> Result<roxmltree::Node<'a, 'b>> {
    let root = doc.root_element();
    let mut bodies = root.children().filter(|n| n.has_tag_name((W, "body")));
    let Some(body) = bodies.next().filter(|_| root.has_tag_name((W, "document"))) else {
        return fail("missing Transitional WordprocessingML body");
    };
    if bodies.next().is_some() {
        return fail("multiple document bodies");
    }
    Ok(body)
}

fn valid_path(path: &str) -> bool {
    !path.is_empty()
        && !path.contains(['\\', ':', '?', '#'])
        && !path.chars().any(char::is_control)
        && path.split('/').all(|part| !matches!(part, "" | "." | ".."))
}

fn sensitive_type(value: &str) -> bool {
    let lower = value.to_ascii_lowercase();
    [
        "macroenabled",
        "vbaproject",
        "digital-signature",
        "encryptedpackage",
        "activex",
    ]
    .iter()
    .any(|part| lower.contains(part))
}

fn types_for(parts: &BTreeMap<String, Vec<u8>>, data: &[u8]) -> Result<BTreeMap<String, String>> {
    let doc = xml(data)?;
    let root = doc.root_element();
    if !root.has_tag_name((TYPES, "Types")) {
        return fail("invalid content types root");
    }
    let mut defaults = BTreeMap::new();
    let mut overrides = BTreeMap::new();
    for node in root.children().filter(roxmltree::Node::is_element) {
        let content_type = node
            .attribute("ContentType")
            .ok_or("missing content type")?;
        if !content_type.contains('/') || sensitive_type(content_type) {
            return fail(format!(
                "invalid or unsupported content type: {content_type}"
            ));
        }
        let duplicate = if node.has_tag_name((TYPES, "Default")) {
            let ext = node
                .attribute("Extension")
                .ok_or("missing default extension")?;
            defaults
                .insert(ext.to_ascii_lowercase(), content_type)
                .is_some()
        } else if node.has_tag_name((TYPES, "Override")) {
            let part = node
                .attribute("PartName")
                .and_then(|name| name.strip_prefix('/'))
                .ok_or("invalid override part name")?;
            let target = part_name(part, parts)?;
            overrides.insert(target, content_type).is_some()
        } else {
            return fail("unknown content types entry");
        };
        if duplicate {
            return fail("duplicate content type declaration");
        }
    }
    let mut types = BTreeMap::new();
    for name in parts.keys().filter(|name| *name != "[Content_Types].xml") {
        let ext = name.rsplit_once('.').map_or("", |(_, ext)| ext);
        let value = overrides
            .get(name)
            .or_else(|| defaults.get(&ext.to_ascii_lowercase()))
            .ok_or_else(|| format!("missing content type for {name}"))?;
        types.insert(name.to_owned(), (*value).to_owned());
    }
    Ok(types)
}

fn owner_of(name: &str) -> Result<String> {
    if name == "_rels/.rels" {
        return Ok(String::new());
    }
    let (directory, filename) = if let Some(filename) = name.strip_prefix("_rels/") {
        ("", filename)
    } else {
        name.rsplit_once("/_rels/")
            .ok_or("invalid relationship part path")?
    };
    let file = filename
        .strip_suffix(".rels")
        .ok_or("invalid relationship part suffix")?;
    if file.is_empty() || file.contains('/') {
        return fail("invalid relationship part name");
    }
    let separator = if directory.is_empty() { "" } else { "/" };
    Ok(format!("{directory}{separator}{file}"))
}

fn parse_relationships(
    owner: &str,
    data: &[u8],
    parts: &BTreeMap<String, Vec<u8>>,
) -> Result<BTreeMap<String, Relationship>> {
    let doc = xml(data)?;
    let root = doc.root_element();
    if !root.has_tag_name((RELS, "Relationships")) {
        return fail("invalid relationship root");
    }
    let mut result = BTreeMap::new();
    for node in root.children().filter(roxmltree::Node::is_element) {
        if !node.has_tag_name((RELS, "Relationship")) {
            return fail("invalid relationship entry");
        }
        let id = node
            .attribute("Id")
            .filter(|id| !id.is_empty())
            .ok_or("missing relationship ID")?;
        let kind = node
            .attribute("Type")
            .filter(|s| s.contains(':'))
            .ok_or("missing relationship type URI")?;
        if sensitive_type(kind) || kind.to_ascii_lowercase().contains("vbaproject") {
            return fail("macro, signature or ActiveX relationship is unsupported");
        }
        let value = node
            .attribute("Target")
            .filter(|target| !target.is_empty())
            .ok_or("missing relationship target")?;
        let external = match node.attribute("TargetMode") {
            Some("External") => true,
            Some("Internal") | None => false,
            _ => return fail("unknown relationship target mode"),
        };
        let target = if external {
            value.to_owned()
        } else {
            resolve_target(owner, value, parts)?
        };
        if result
            .insert(
                id.to_owned(),
                Relationship {
                    kind: kind.to_owned(),
                    target,
                    external,
                },
            )
            .is_some()
        {
            return fail(format!("duplicate relationship ID in {owner}: {id}"));
        }
    }
    Ok(result)
}

fn resolve_target(owner: &str, value: &str, parts: &BTreeMap<String, Vec<u8>>) -> Result<String> {
    let path = value.split_once('#').map_or(value, |(path, _)| path);
    if path.is_empty() && !owner.is_empty() {
        return Ok(owner.to_owned());
    }
    let parent = owner.rsplit_once('/').map_or("", |(dir, _)| dir);
    let (base, path) = if let Some(absolute) = path.strip_prefix('/') {
        ("", absolute)
    } else {
        (parent, path)
    };
    let mut normalized: Vec<&str> = base.split('/').filter(|s| !s.is_empty()).collect();
    for segment in path.split('/') {
        match segment {
            ".." if normalized.pop().is_some() => {}
            "." => {}
            ".." | "" => return fail("unsafe internal relationship target"),
            _ => normalized.push(segment),
        }
    }
    let target = part_name(&normalized.join("/"), parts)?;
    if target.ends_with(".rels") || target == "[Content_Types].xml" {
        return fail("relationship targets a reserved package part");
    }
    Ok(target)
}

fn part_name(raw: &str, parts: &BTreeMap<String, Vec<u8>>) -> Result<String> {
    fn hex(b: u8) -> Option<u8> {
        (b as char).to_digit(16).map(|digit| digit as u8)
    }
    let mut decoded = Vec::new();
    let mut bytes = raw.bytes();
    while let Some(byte) = bytes.next() {
        if byte != b'%' {
            decoded.push(byte);
            continue;
        }
        let high = bytes.next().and_then(hex).ok_or("invalid URI escape")?;
        let low = bytes.next().and_then(hex).ok_or("invalid URI escape")?;
        let byte = high * 16 + low;
        if matches!(byte, b'/' | b'\\' | b'.' | b'%') {
            return fail("unsafe encoded URI path");
        }
        decoded.push(byte);
    }
    let decoded = String::from_utf8(decoded)?;
    if !valid_path(raw) || !valid_path(&decoded) {
        return fail("unsafe OPC part path");
    }
    match (
        parts.contains_key(raw),
        raw != decoded && parts.contains_key(&decoded),
    ) {
        (true, false) => Ok(raw.to_owned()),
        (false, true) => Ok(decoded),
        (true, true) => fail("ambiguous encoded OPC part path"),
        (false, false) => fail(format!("missing OPC part: {raw}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn valid_parts() -> BTreeMap<String, Vec<u8>> {
        let source = can_format::Document::parse("中文").unwrap();
        let output = crate::generate(&source, |_| unreachable!()).unwrap();
        Package::read(&output).unwrap().parts
    }

    #[test]
    fn validates_relationships_and_rejects_external_main() {
        let mut parts = valid_parts();
        let name = "word/_rels/document.xml.rels";
        let value = String::from_utf8(parts[name].clone())
            .unwrap()
            .replace("styles.xml", "missing.xml");
        parts.insert(name.into(), value.into_bytes());
        assert!(Package::read(&zip_parts(&parts).unwrap())
            .unwrap_err()
            .to_string()
            .contains("missing OPC part"));
        let mut parts = valid_parts();
        let value = String::from_utf8(parts["_rels/.rels"].clone())
            .unwrap()
            .replace(
                r#"Target="word/document.xml""#,
                r#"Target="https://example.invalid/docx" TargetMode="External""#,
            );
        parts.insert("_rels/.rels".into(), value.into_bytes());
        assert!(Package::read(&zip_parts(&parts).unwrap()).is_err());
    }

    #[test]
    fn rejects_traversal_duplicates_and_dtd() {
        let data = valid_parts();
        for name in [
            "../escape.xml",
            "WORD/document.xml",
            "_xmlsignatures/example.xml",
        ] {
            let mut parts = data.clone();
            parts.insert(name.into(), b"<test/>".to_vec());
            assert!(
                Package::read(&zip_parts(&parts).unwrap()).is_err(),
                "{name}"
            );
        }
        let mut parts = data;
        parts.insert("word/document.xml".into(), format!(r#"<!DOCTYPE w:document SYSTEM "https://example.invalid/test.dtd"><w:document xmlns:w="{W}"><w:body/></w:document>"#).into_bytes());
        assert!(Package::read(&zip_parts(&parts).unwrap())
            .unwrap_err()
            .to_string()
            .contains("DTD"));
    }

    #[test]
    fn rejects_oversized_and_unknown_xml_references() {
        let mut parts = valid_parts();
        let binary = vec![0; MAX_XML + 1];
        parts.insert("word/document.xml".into(), binary);
        assert!(Package::read(&zip_parts(&parts).unwrap())
            .unwrap_err()
            .to_string()
            .contains("XML part size limit"));
        parts.insert("word/document.xml".into(), format!(r#"<w:document xmlns:w="{W}" xmlns:r="{R}"><w:body><w:p><w:hyperlink r:id="missing"/></w:p></w:body></w:document>"#).into_bytes());
        assert!(Package::read(&zip_parts(&parts).unwrap())
            .unwrap_err()
            .to_string()
            .contains("undeclared XML relationship"));
    }
}
