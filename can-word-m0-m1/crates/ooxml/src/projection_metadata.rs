use crate::{
    opc::{xml, Package},
    original::{child, elements, mm, Element},
    Result, R, W,
};
use std::fmt::Write as _;

pub(crate) fn front_matter(package: &Package, body: Element<'_>) -> Result<String> {
    let page = page(body);
    let styles = package
        .related_part("styles")
        .map(xml)
        .transpose()?
        .and_then(|doc| styles(doc.root_element()));
    if page.is_none() && styles.is_none() {
        return Ok(String::new());
    }
    let mut markdown = String::from("---\ncan-format: \"0.1\"\n");
    if let Some(page) = page {
        markdown.push_str(&page);
    }
    if let Some(styles) = styles {
        markdown.push_str("styles:\n");
        markdown.push_str(&styles);
    }
    markdown.push_str("---\n\n");
    // Leave complex/unrecognized metadata in the original package.
    Ok(if can_format::Document::parse(&markdown).is_ok() {
        markdown
    } else {
        String::new()
    })
}

fn page(body: Element<'_>) -> Option<String> {
    let section = body
        .last_element_child()
        .filter(|n| n.has_tag_name((W, "sectPr")))?;
    if elements(section).any(|n| {
        n.tag_name().namespace() != Some(W)
            || !matches!(n.tag_name().name(), "pgSz" | "pgMar" | "cols" | "docGrid")
    }) {
        return None;
    }
    if body
        .descendants()
        .filter(|n| n.has_tag_name((W, "sectPr")))
        .count()
        != 1
    {
        return None;
    }
    if let Some(columns) = child(section, W, "cols") {
        if !matches!(columns.attribute((W, "num")), None | Some("1")) || columns.has_children() {
            return None;
        }
    }
    let size = child(section, W, "pgSz")?;
    let mut width = twip_value(size, "w")?;
    let mut height = twip_value(size, "h")?;
    let orientation = match size.attribute((W, "orient")) {
        None | Some("portrait") => "portrait",
        Some("landscape") => {
            std::mem::swap(&mut width, &mut height);
            "landscape"
        }
        _ => return None,
    };
    let margin = child(section, W, "pgMar")?;
    if !matches!(margin.attribute((W, "gutter")), None | Some("0")) {
        return None;
    }
    let top = mm(twip_value(margin, "top")?);
    let right = mm(twip_value(margin, "right")?);
    let bottom = mm(twip_value(margin, "bottom")?);
    let left = mm(twip_value(margin, "left")?);
    let width = mm(width);
    let height = mm(height);
    Some(format!(
        "page:\n  size: custom\n  width: \"{width}\"\n  height: \"{height}\"\n  orientation: {orientation}\n  margin: [\"{top}\", \"{right}\", \"{bottom}\", \"{left}\"]\n"
    ))
}

fn twip_value(node: Element<'_>, name: &str) -> Option<i64> {
    let value = node.attribute((W, name))?.parse::<i64>().ok()?;
    (0..=31_680).contains(&value).then(|| value * 635)
}

fn styles(root: Element<'_>) -> Option<String> {
    if !root.has_tag_name((W, "styles")) || elements(root).any(|n| !n.has_tag_name((W, "style"))) {
        return None;
    }
    let mut output = String::new();
    for style in elements(root) {
        let id = style.attribute((W, "styleId"))?;
        if style.attribute((W, "type")) != Some("paragraph") || !builtin(id) {
            return None;
        }
        let mut props = String::new();
        for node in elements(style) {
            if node.tag_name().namespace() != Some(W) {
                return None;
            }
            match node.tag_name().name() {
                "name" | "qFormat" => {}
                "next" if node.attribute((W, "val")) == Some("Normal") => {}
                "basedOn" => {
                    let parent = node.attribute((W, "val")).filter(|v| builtin(v))?;
                    writeln!(props, "    based-on: {parent}").ok()?;
                }
                "pPr" => paragraph_properties(node, id, &mut props)?,
                "rPr" => run_properties(node, &mut props)?,
                _ => return None,
            }
        }
        if props.is_empty() {
            writeln!(output, "  {id}: {{}}").ok()?;
        } else {
            writeln!(output, "  {id}:").ok()?;
            output.push_str(&props);
        }
    }
    (!output.is_empty()).then_some(output)
}

fn paragraph_properties(node: Element<'_>, id: &str, output: &mut String) -> Option<()> {
    for prop in elements(node) {
        if prop.tag_name().namespace() != Some(W) {
            return None;
        }
        match prop.tag_name().name() {
            "keepNext" => writeln!(output, "    keep-with-next: {}", enabled(prop)?).ok()?,
            "outlineLvl" if id.starts_with("Heading") => {
                let expected = id["Heading".len()..].parse::<u8>().ok()?.checked_sub(1)?;
                if prop.attribute((W, "val"))?.parse::<u8>().ok()? != expected {
                    return None;
                }
            }
            "spacing" => {
                if prop.attributes().any(|attr| {
                    attr.namespace() != Some(W)
                        || !matches!(attr.name(), "after" | "line" | "lineRule")
                }) {
                    return None;
                }
                if let Some(after) = twip_value(prop, "after") {
                    writeln!(output, "    space-after: \"{}\"", mm(after)).ok()?;
                }
                if let Some(line) = prop.attribute((W, "line")) {
                    if prop.attribute((W, "lineRule")) != Some("auto") {
                        return None;
                    }
                    let units = line.parse::<i64>().ok()?;
                    writeln!(output, "    line-height: {:.8}", units as f64 / 240.0).ok()?;
                }
            }
            _ => return None,
        }
    }
    Some(())
}

fn run_properties(node: Element<'_>, output: &mut String) -> Option<()> {
    for prop in elements(node) {
        if prop.tag_name().namespace() != Some(W) {
            return None;
        }
        match prop.tag_name().name() {
            "b" => writeln!(output, "    bold: {}", enabled(prop)?).ok()?,
            "i" => writeln!(output, "    italic: {}", enabled(prop)?).ok()?,
            "sz" => {
                let size = prop.attribute((W, "val"))?.parse::<u16>().ok()?;
                writeln!(output, "    font-size: \"{}pt\"", f64::from(size) / 2.0).ok()?;
            }
            "szCs" if prop.attribute((W, "val")) == child(node, W, "sz")?.attribute((W, "val")) => {
            }
            "rFonts" => {
                if prop.attributes().any(|attr| {
                    attr.namespace() != Some(W)
                        || !matches!(attr.name(), "ascii" | "hAnsi" | "eastAsia")
                }) {
                    return None;
                }
                let font = prop.attribute((W, "ascii"))?;
                if prop.attribute((W, "hAnsi")) != Some(font) {
                    return None;
                }
                let east = prop.attribute((W, "eastAsia")).unwrap_or(font);
                let font = quote(font)?;
                let east = quote(east)?;
                writeln!(output, "    font-family: [\"{font}\", \"{east}\"]").ok()?;
            }
            _ => return None,
        }
    }
    Some(())
}

fn enabled(node: Element<'_>) -> Option<bool> {
    match node.attribute((W, "val")) {
        None | Some("true" | "on" | "1") => Some(true),
        Some("false" | "off" | "0") => Some(false),
        _ => None,
    }
}

fn builtin(id: &str) -> bool {
    matches!(
        id,
        "Normal" | "Heading1" | "Heading2" | "Heading3" | "Heading4" | "Heading5" | "Heading6"
    )
}

fn quote(text: &str) -> Option<String> {
    if text.chars().any(char::is_control) {
        return None;
    }
    Some(text.replace('\\', "\\\\").replace('"', "\\\""))
}

impl Package {
    pub(crate) fn related_part(&self, relationship: &str) -> Option<&[u8]> {
        let kind = format!("{R}/{relationship}");
        let mut rels = self
            .relationships
            .get(&self.main)?
            .values()
            .filter(|rel| !rel.external && rel.kind == kind);
        let first = rels.next()?;
        if rels.next().is_some() {
            return None;
        }
        Some(&self.parts[&first.target])
    }
}
