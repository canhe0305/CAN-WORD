use crate::{
    fail,
    generate::png_size,
    opc::{body, xml, zip_parts, Package},
    push_xml, Result, A, PIC, R, W, WP,
};
use can_format::{escape_text, Document, Inline, Kind, Marks};
use roxmltree::Node;
use std::{
    collections::{BTreeMap, BTreeSet},
    fmt::Write as _,
    ops::Range,
};

pub(crate) type Element<'a> = Node<'a, 'a>;

#[derive(Debug)]
pub struct Origin {
    pub id: String,
    pub source: String,
    pub element_range: Range<usize>,
    pub text_range: Option<Range<usize>>,
    pub opaque: bool,
}

#[derive(Debug, Default)]
pub struct Projection {
    pub front_matter: String,
    pub original_elements: Vec<(String, Range<usize>)>,
    pub nodes: Vec<Origin>,
    pub assets: BTreeMap<String, Vec<u8>>,
}

impl Projection {
    pub fn markdown(&self) -> String {
        let mut markdown = self.front_matter.clone();
        for node in &self.nodes {
            writeln!(markdown, "<!-- can:id={} -->\n{}\n", node.id, node.source)
                .expect("writing to a String");
        }
        markdown
    }
}

impl Package {
    pub fn project(&self) -> Result<Projection> {
        let xml = xml(&self.parts[&self.main])?;
        let body = body(&xml)?;
        let mut reader = Reader {
            package: self,
            used_assets: BTreeMap::new(),
        };
        let mut projection = Projection {
            front_matter: crate::projection_metadata::front_matter(self, body)?,
            ..Projection::default()
        };
        let elements: Vec<_> = body
            .children()
            .filter(Node::is_element)
            .enumerate()
            .filter(|(_, el)| !el.has_tag_name((W, "sectPr")))
            .collect();
        projection.original_elements = elements
            .iter()
            .map(|(i, element)| (format!("p-{:06}", i + 1), element.range()))
            .collect();
        let numbering = crate::projection_lists::definitions(self)?;
        let mut list_counts = BTreeMap::new();
        let mut cursor = 0;
        while cursor < elements.len() {
            let (index, element) = elements[cursor];
            let id = format!("p-{:06}", index + 1);
            let element_range = element.range();
            if let Some(key) = crate::projection_lists::instance_id(element) {
                if let Some(&start) = numbering.get(&key) {
                    let group_end = elements[cursor..]
                        .iter()
                        .take_while(|(_, node)| {
                            crate::projection_lists::instance_id(*node) == Some(key)
                        })
                        .count()
                        + cursor;
                    let count = list_counts.entry(key).or_insert(0u64);
                    let mapped = reader.list(
                        &elements[cursor..group_end],
                        start.map(|start| start + *count),
                    );
                    *count += (group_end - cursor) as u64;
                    if let Some(source) = mapped {
                        projection.nodes.push(Origin {
                            id,
                            source,
                            element_range: element_range.start
                                ..elements[group_end - 1].1.range().end,
                            text_range: None,
                            opaque: false,
                        });
                        cursor = group_end;
                        continue;
                    }
                    // A run containing unrepresented list items stays opaque as a unit.
                    for (i, item) in &elements[cursor..group_end] {
                        let id = format!("p-{:06}", i + 1);
                        projection.nodes.push(Origin {
                            source: format!("::opaque[{id}]"),
                            id,
                            element_range: item.range(),
                            text_range: None,
                            opaque: true,
                        });
                    }
                    cursor = group_end;
                    continue;
                }
            }
            cursor += 1;
            let mapped = if element.has_tag_name((W, "p")) {
                reader.paragraph(element, &id)
            } else if element.has_tag_name((W, "tbl")) {
                reader
                    .table(element, &id)
                    .map(|source| vec![(source, None)])
            } else {
                None
            };
            let values = mapped.filter(|values| {
                values.iter().all(|(source, _)| {
                    let candidate = if source.starts_with(":::::table{") {
                        format!("{}{source}", projection.front_matter)
                    } else {
                        source.to_owned()
                    };
                    Document::parse(&candidate).is_ok_and(|doc| {
                        doc.blocks.len() == 1 && !matches!(doc.blocks[0].kind, Kind::Unsupported(_))
                    })
                })
            });
            match values {
                Some(values) => {
                    for (offset, (source, text_range)) in values.into_iter().enumerate() {
                        let id = if offset == 0 {
                            id.clone()
                        } else {
                            format!("{id}-image-{offset}")
                        };
                        projection.nodes.push(Origin {
                            id,
                            source,
                            element_range: element_range.clone(),
                            text_range,
                            opaque: false,
                        });
                    }
                }
                None => projection.nodes.push(Origin {
                    source: format!("::opaque[{id}]"),
                    id,
                    element_range,
                    text_range: None,
                    opaque: true,
                }),
            }
        }
        // The original package preserves all assets. Extract only files represented in Markdown.
        let output = projection.markdown();
        let parsed = Document::parse(&output)?;
        let mut used = BTreeSet::new();
        fn images<'a>(items: &'a [Inline], used: &mut BTreeSet<&'a str>) {
            for item in items {
                if let Inline::Image(image) = item {
                    used.insert(&image.path);
                }
            }
        }
        for block in &parsed.blocks {
            match &block.kind {
                Kind::Float(image) => {
                    used.insert(image.path.as_str());
                }
                Kind::Paragraph(items) | Kind::Heading(_, items) => images(items, &mut used),
                Kind::Table(table) => {
                    for cell in table.rows.iter().flatten() {
                        images(&cell.content, &mut used);
                    }
                }
                _ => {}
            }
        }
        for (target, path) in reader.used_assets {
            if used.contains(path.as_str()) {
                projection.assets.insert(path, self.parts[&target].clone());
            }
        }
        Ok(projection)
    }

    pub fn patch_text(&self, changes: &[(Range<usize>, String)]) -> Result<Vec<u8>> {
        if self.protected_for_edits()? {
            return fail("strict export refuses editing under protection or enabled track changes");
        }
        let source = std::str::from_utf8(&self.parts[&self.main])?;
        let mut main = String::new();
        let mut cursor = 0;
        for (range, text) in changes {
            if range.start < cursor
                || range.end < range.start
                || source.get(range.clone()).is_none()
            {
                return fail("invalid or overlapping original XML range");
            }
            if text.trim() != text || text.chars().any(|ch| matches!(ch, '\t' | '\r' | '\n')) {
                return fail("strict text edit requires one plain paragraph line");
            }
            main.push_str(&source[cursor..range.start]);
            push_xml(&mut main, text)?;
            cursor = range.end;
        }
        main.push_str(&source[cursor..]);
        let mut parts = self.parts.clone();
        parts.insert(self.main.clone(), main.into_bytes());
        let raw = zip_parts(&parts)?;
        Package::read(&raw)?;
        Ok(raw)
    }
}

struct Reader<'a> {
    package: &'a Package,
    used_assets: BTreeMap<String, String>,
}

type BlockSources = Vec<(String, Option<Range<usize>>)>;

impl Reader<'_> {
    fn paragraph(&mut self, paragraph: Element<'_>, id: &str) -> Option<BlockSources> {
        let heading = heading(paragraph)?;
        let children: Vec<_> = elements(paragraph)
            .filter(|n| !n.has_tag_name((W, "pPr")))
            .collect();
        if let [run] = children.as_slice() {
            if run.has_tag_name((W, "r")) {
                let rs = elements(*run).collect::<Vec<_>>();
                if let [br] = rs.as_slice() {
                    if br.has_tag_name((W, "br"))
                        && br.attribute((W, "type")) == Some("page")
                        && heading == 0
                    {
                        return Some(vec![("::pagebreak".to_owned(), None)]);
                    }
                }
            }
        }
        let mut text_nodes = Vec::new();
        let mut drawings = Vec::new();
        for child in &children {
            if let Some(drawing) = only(*child, W, "r", W, "drawing") {
                drawings.push(drawing);
            } else {
                if !drawings.is_empty() {
                    return None;
                }
                text_nodes.push(*child);
            }
        }
        let mut mapped = Vec::new();
        if !text_nodes.is_empty() {
            let inline = self.inline_nodes(&text_nodes)?;
            let source = inline_to_markdown(&inline, heading)?;
            let text_range = match text_nodes.as_slice() {
                [run] => only(*run, W, "r", W, "t").and_then(|t| {
                    let child = t.first_child()?;
                    if !child.is_text() || child.next_sibling().is_some() {
                        return None;
                    }
                    let range = child.range();
                    let xml = t.document().input_text();
                    (xml[..range.start].ends_with('>')
                        && xml[range.end..].starts_with("</")
                        && !xml[range.clone()].contains('<'))
                    .then_some(range)
                }),
                _ => None,
            };
            mapped.push((source, text_range));
        }
        for (index, drawing) in drawings.iter().enumerate() {
            let image_id = format!("{id}-fig-{}", index + 1);
            let source = self.image(*drawing, &image_id, (!text_nodes.is_empty()).then_some(id))?;
            mapped.push((source, None));
        }
        (!mapped.is_empty()).then_some(mapped)
    }

    fn inline_nodes(&mut self, nodes: &[Element<'_>]) -> Option<Vec<Inline>> {
        let mut output = Vec::new();
        for node in nodes {
            if node.has_tag_name((W, "hyperlink")) {
                let id = node.attribute((R, "id"))?;
                let rel = self.package.relationship(&self.package.main, id)?;
                if !rel.external
                    || rel.kind != format!("{R}/hyperlink")
                    || !supported_link(&rel.target)
                    || node.attributes().any(|a| {
                        !matches!(
                            (a.namespace(), a.name()),
                            (Some(R), "id") | (Some(W), "tooltip" | "history")
                        )
                    })
                {
                    return None;
                }
                let content = elements(*node).map(read_run).collect::<Option<Vec<_>>>()?;
                let title = node
                    .attribute((W, "tooltip"))
                    .unwrap_or_default()
                    .to_owned();
                output.push(Inline::Link {
                    url: rel.target.clone(),
                    title,
                    content: merge_text(content),
                });
            } else {
                output.push(read_run(*node)?);
            }
        }
        Some(merge_text(output))
    }

    fn list(&mut self, nodes: &[(usize, Element<'_>)], start: Option<u64>) -> Option<String> {
        let mut output = String::new();
        for (index, (_, paragraph)) in nodes.iter().enumerate() {
            let nodes: Vec<_> = elements(*paragraph)
                .filter(|n| !n.has_tag_name((W, "pPr")))
                .collect();
            let items = self.inline_nodes(&nodes)?;
            let text = inline_to_markdown(&items, 0)?;
            if text.contains('\n') {
                return None;
            }
            if let Some(start) = start {
                let number = start + index as u64;
                if number > 999_999_999 {
                    return None;
                }
                writeln!(output, "{number}. {text}").ok()?;
            } else {
                writeln!(output, "- {text}").ok()?;
            }
        }
        let source = output.trim_end();
        let document = Document::parse(source).ok()?;
        let [block] = document.blocks.as_slice() else {
            return None;
        };
        matches!(&block.kind, Kind::List { start: found, items } if *found == start && items.len() == nodes.len())
            .then(|| source.to_owned())
    }

    fn table(&mut self, table: Element<'_>, id: &str) -> Option<String> {
        if elements(table).any(|node| {
            !matches!(node.tag_name().name(), "tblPr" | "tblGrid" | "tr")
                || node.tag_name().namespace() != Some(W)
        }) {
            return None;
        }
        let grid = child(table, W, "tblGrid")?;
        let widths = elements(grid)
            .map(|col| {
                col.has_tag_name((W, "gridCol"))
                    .then(|| col.attribute((W, "w"))?.parse::<i64>().ok())
                    .flatten()
                    .filter(|width| *width > 0 && *width < 32000)
            })
            .collect::<Option<Vec<_>>>()?;
        if widths.is_empty() || widths.len() > 63 {
            return None;
        }
        let rows: Vec<_> = elements(table)
            .filter(|n| n.has_tag_name((W, "tr")))
            .collect();
        if rows.is_empty() {
            return None;
        }
        let header = child(rows[0], W, "trPr")
            .and_then(|p| child(p, W, "tblHeader"))
            .is_some();
        let mut values = Vec::new();
        for (index, row) in rows.into_iter().enumerate() {
            if elements(row).any(|n| !n.has_tag_name((W, "trPr")) && !n.has_tag_name((W, "tc"))) {
                return None;
            }
            if index != 0
                && child(row, W, "trPr")
                    .and_then(|p| child(p, W, "tblHeader"))
                    .is_some()
            {
                return None;
            }
            let mut end = 0;
            let mut result = Vec::new();
            for cell in elements(row).filter(|n| n.has_tag_name((W, "tc"))) {
                let attrs = child(cell, W, "tcPr");
                let span = if let Some(attrs) = attrs {
                    if elements(attrs)
                        .any(|n| !n.has_tag_name((W, "tcW")) && !n.has_tag_name((W, "gridSpan")))
                    {
                        return None;
                    }
                    match child(attrs, W, "gridSpan") {
                        Some(span) => span.attribute((W, "val"))?.parse::<usize>().ok()?,
                        None => 1,
                    }
                } else {
                    1
                };
                if span == 0 || header && span != 1 || span > widths.len() - end {
                    return None;
                }
                end += span;
                let paragraphs: Vec<_> = elements(cell)
                    .filter(|n| !n.has_tag_name((W, "tcPr")))
                    .collect();
                let [para] = paragraphs.as_slice() else {
                    return None;
                };
                if !para.has_tag_name((W, "p")) {
                    return None;
                }
                let mut align = "";
                if let Some(props) = child(*para, W, "pPr") {
                    let [jc] = elements(props).collect::<Vec<_>>().try_into().ok()?;
                    if !header || !jc.has_tag_name((W, "jc")) {
                        return None;
                    }
                    align = match jc.attribute((W, "val"))? {
                        "left" => ":---",
                        "center" => ":---:",
                        "right" => "---:",
                        _ => return None,
                    };
                }
                let nodes: Vec<_> = elements(*para)
                    .filter(|p| !p.has_tag_name((W, "pPr")))
                    .collect();
                let items = self.inline_nodes(&nodes)?;
                let source = if items.is_empty() {
                    String::new()
                } else {
                    inline_to_markdown(&items, 0)?
                };
                if source.contains('\n') {
                    return None;
                }
                result.push((span, align, source));
            }
            if end != widths.len() {
                return None;
            }
            values.push(result);
        }
        if header {
            let mut output = String::new();
            for (index, row) in values.iter().enumerate() {
                if row
                    .iter()
                    .zip(&values[0])
                    .any(|(cell, head)| cell.1 != head.1)
                {
                    return None;
                }
                output.push('|');
                for (_, _, source) in row {
                    if !pipe_is_safe(source) {
                        return None;
                    }
                    write!(output, " {source} |").ok()?;
                }
                if index == 0 {
                    output.push_str("\n|");
                    for (_, align, _) in row {
                        write!(
                            output,
                            " {} |",
                            if align.is_empty() { "---" } else { align }
                        )
                        .ok()?;
                    }
                }
                output.push('\n');
            }
            return Some(output.trim_end().to_owned());
        }
        let widths = widths
            .iter()
            .map(|width| format!("{:.2}pt", *width as f64 / 20.0))
            .collect::<Vec<_>>()
            .join(",");
        let mut output =
            format!(r#":::::table{{id="{id}-table" columns="{widths}" layout="fixed"}}"#);
        for row in values {
            output.push_str("\n::::row");
            for (span, _, source) in row {
                write!(output, "\n:::cell{{colspan=\"{span}\"}}\n{source}\n:::").ok()?;
            }
            output.push_str("\n::::");
        }
        output.push_str("\n:::::");
        Some(output)
    }

    fn image(
        &mut self,
        drawing: Element<'_>,
        id: &str,
        text_anchor: Option<&str>,
    ) -> Option<String> {
        let [frame] = elements(drawing).collect::<Vec<_>>().try_into().ok()?;
        let anchor = frame.has_tag_name((WP, "anchor"));
        if !anchor && (!frame.has_tag_name((WP, "inline")) || text_anchor.is_some()) {
            return None;
        }
        let graphic = child(frame, A, "graphic")?;
        let data = child(graphic, A, "graphicData")?;
        if data.attribute("uri") != Some(PIC) || elements(data).count() != 1 {
            return None;
        }
        let picture = child(data, PIC, "pic")?;
        let fill = child(picture, PIC, "blipFill")?;
        if elements(fill).any(|n| !n.has_tag_name((A, "blip")) && !n.has_tag_name((A, "stretch"))) {
            return None;
        }
        let blip = child(fill, A, "blip")?;
        if elements(blip).any(|n| !n.has_tag_name((A, "extLst"))) {
            return None;
        }
        let rel = self
            .package
            .relationship(&self.package.main, blip.attribute((R, "embed"))?)?;
        if rel.external
            || rel.kind != format!("{R}/image")
            || self.package.types[&rel.target] != "image/png"
        {
            return None;
        }
        png_size(&self.package.parts[&rel.target]).ok()?;
        let extent = child(frame, WP, "extent")?;
        let width = positive_extent(extent, "cx")?;
        let height = positive_extent(extent, "cy")?;
        let props = child(picture, PIC, "spPr")?;
        let transform = child(props, A, "xfrm")?;
        let size = child(transform, A, "ext")?;
        let origin = child(transform, A, "off")?;
        if transform.attributes().len() != 0
            || size.attribute("cx") != extent.attribute("cx")
            || size.attribute("cy") != extent.attribute("cy")
            || origin.attribute("x") != Some("0")
            || origin.attribute("y") != Some("0")
            || child(props, A, "prstGeom")?.attribute("prst") != Some("rect")
        {
            return None;
        }
        let alt = child(frame, WP, "docPr")?
            .attribute("descr")
            .unwrap_or_default();
        if alt.contains([']', '\n', '\r']) {
            return None;
        }
        let asset_number = self.used_assets.len() + 1;
        let path = self
            .used_assets
            .entry(rel.target.clone())
            .or_insert_with(|| format!("assets/image-{asset_number:06}.png"));
        let mut source = format!(
            "::image[{alt}]{{id=\"{id}\" src=\"{path}\" width=\"{}\" height=\"{}\"",
            mm(width),
            mm(height),
        );
        if anchor {
            if frame.attribute("simplePos") != Some("0")
                || frame.attribute("behindDoc") != Some("0")
                || frame.attribute("locked") != Some("0")
                || frame.attribute("layoutInCell") != Some("1")
            {
                return None;
            }
            let overlap = match frame.attribute("allowOverlap")? {
                "0" => "false",
                "1" => "true",
                _ => return None,
            };
            let horizontal = child(frame, WP, "positionH")?;
            let vertical = child(frame, WP, "positionV")?;
            if horizontal.attribute("relativeFrom") != Some("column")
                || vertical.attribute("relativeFrom") != Some("paragraph")
                || child(vertical, WP, "posOffset")?.text() != Some("0")
            {
                return None;
            }
            let align = child(horizontal, WP, "align")?.text()?;
            if !matches!(align, "left" | "center" | "right") {
                return None;
            }
            let wrap_side = match child(frame, WP, "wrapSquare")?.attribute("wrapText")? {
                "bothSides" => "both",
                value @ ("left" | "right" | "largest") => value,
                _ => return None,
            };
            let gap = frame
                .attribute("distL")?
                .parse::<i64>()
                .ok()
                .filter(|n| (0..=100_000_000).contains(n))?;
            for attr in ["distR", "distT", "distB"] {
                if frame.attribute(attr)?.parse::<i64>().ok()? != gap {
                    return None;
                }
            }
            write!(source, " wrap=\"square\" align=\"{align}\" gap=\"{}\" wrap-side=\"{wrap_side}\" allow-overlap=\"{overlap}\"", mm(gap)).ok()?;
            if let Some(text_anchor) = text_anchor {
                write!(source, " anchor=\"{text_anchor}\"").ok()?;
            }
        } else {
            source.push_str(" wrap=\"inline\"");
        }
        source.push('}');
        Some(source)
    }
}

fn positive_extent(node: Element<'_>, attr: &str) -> Option<i64> {
    node.attribute(attr)?
        .parse::<i64>()
        .ok()
        .filter(|n| (1..=100_000_000).contains(n))
}

pub(crate) fn mm(emu: i64) -> String {
    format!("{:.6}mm", emu as f64 / 36000.0)
}

pub(crate) fn elements(node: Element<'_>) -> impl Iterator<Item = Element<'_>> {
    node.children().filter(Node::is_element)
}

pub(crate) fn child<'a>(node: Element<'a>, ns: &str, local: &str) -> Option<Element<'a>> {
    elements(node).find(|n| n.has_tag_name((ns, local)))
}

fn only<'a>(
    node: Element<'a>,
    ns: &str,
    local: &str,
    child_ns: &str,
    child_local: &str,
) -> Option<Element<'a>> {
    if !node.has_tag_name((ns, local)) {
        return None;
    }
    let mut children = elements(node);
    let first = children.next()?;
    (first.has_tag_name((child_ns, child_local)) && children.next().is_none()).then_some(first)
}

fn heading(paragraph: Element<'_>) -> Option<u8> {
    let Some(props) = child(paragraph, W, "pPr") else {
        return Some(0);
    };
    let layout_only = [
        "keepNext",
        "keepLines",
        "widowControl",
        "spacing",
        "jc",
        "ind",
        "contextualSpacing",
    ];
    if elements(props).any(|node| {
        node.tag_name().namespace() != Some(W)
            || !layout_only.contains(&node.tag_name().name()) && !node.has_tag_name((W, "pStyle"))
    }) {
        return None;
    }
    match child(props, W, "pStyle").and_then(|style| style.attribute((W, "val"))) {
        None | Some("Normal") => Some(0),
        Some(level) => level
            .strip_prefix("Heading")?
            .parse::<u8>()
            .ok()
            .filter(|l| (1..=6).contains(l)),
    }
}

fn read_run(run: Element<'_>) -> Option<Inline> {
    if !run.has_tag_name((W, "r")) {
        return None;
    }
    let mut parts = elements(run).peekable();
    let mut marks = Marks::default();
    if parts.peek()?.has_tag_name((W, "rPr")) {
        for node in elements(parts.next()?) {
            if node.tag_name().namespace() != Some(W) {
                return None;
            }
            let enabled = match node.attribute((W, "val")) {
                None | Some("1" | "true" | "on") => true,
                _ => return None,
            };
            match node.tag_name().name() {
                "b" => marks.bold = enabled,
                "i" => marks.italic = enabled,
                "strike" => marks.strike = enabled,
                _ => return None,
            }
        }
    }
    let item = parts.next()?;
    if parts.next().is_some() {
        return None;
    }
    if item.has_tag_name((W, "br")) && item.attributes().len() == 0 && marks == Marks::default() {
        return Some(Inline::Break);
    }
    if !item.has_tag_name((W, "t")) || item.children().any(|child| !child.is_text()) {
        return None;
    }
    let text = item.text()?;
    if text.contains(['\n', '\r', '\t']) {
        return None;
    }
    Some(Inline::Text(text.to_owned(), marks))
}

fn merge_text(items: Vec<Inline>) -> Vec<Inline> {
    let mut merged = Vec::new();
    for item in items {
        match (&item, merged.last_mut()) {
            (Inline::Text(text, marks), Some(Inline::Text(previous, flags))) if marks == flags => {
                previous.push_str(text)
            }
            _ => merged.push(item),
        }
    }
    merged
}

fn render_inline(items: &[Inline]) -> Option<String> {
    let mut output = String::new();
    for item in items {
        match item {
            Inline::Text(text, marks) => {
                let strike = if marks.strike { "~~" } else { "" };
                let emphasis = match (marks.bold, marks.italic) {
                    (true, true) => "***",
                    (true, false) => "**",
                    (false, true) => "*",
                    (false, false) => "",
                };
                write!(
                    output,
                    "{strike}{emphasis}{}{emphasis}{strike}",
                    escape_text(text)
                )
                .ok()?;
            }
            Inline::Break => output.push_str("  \n"),
            Inline::Link {
                url,
                title,
                content,
            } => {
                if url.contains(['<', '>', '\\']) || title.contains(['"', '\\', '\n', '\r']) {
                    return None;
                }
                let label = render_inline(content)?;
                write!(output, "[{label}](<{url}>").ok()?;
                if !title.is_empty() {
                    write!(output, " \"{title}\"").ok()?;
                }
                output.push(')');
            }
            _ => return None,
        }
    }
    Some(output)
}

fn inline_to_markdown(items: &[Inline], heading: u8) -> Option<String> {
    let content = render_inline(items)?;
    let source = if heading == 0 {
        content
    } else {
        format!("{} {content}", "#".repeat(usize::from(heading)))
    };
    let roundtrip = Document::parse(&source).ok()?;
    let [block] = roundtrip.blocks.as_slice() else {
        return None;
    };
    let parsed = match &block.kind {
        Kind::Paragraph(parsed) if heading == 0 => parsed,
        Kind::Heading(level, parsed) if *level == heading => parsed,
        _ => return None,
    };
    (merge_text(parsed.clone()) == items).then_some(source)
}

fn supported_link(url: &str) -> bool {
    ["http://", "https://", "mailto:"]
        .iter()
        .any(|scheme| url.starts_with(scheme))
        && !url.chars().any(char::is_whitespace)
}

fn pipe_is_safe(source: &str) -> bool {
    let mut escaped = false;
    for ch in source.chars() {
        if ch == '|' && !escaped {
            return false;
        }
        escaped = ch == '\\' && !escaped;
    }
    true
}
