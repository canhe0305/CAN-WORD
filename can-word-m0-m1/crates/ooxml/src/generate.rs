use crate::{
    fail,
    opc::{zip_parts, Package, MAIN_TYPE},
    push_xml, Result, A, PIC, R, W, WP,
};
use can_format::{Block, Document, Image, Inline, Kind, Metadata, Table};
use std::{collections::BTreeMap, fmt::Write as _, path::Path};

const DECL: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>";
const RELS: &str = "http://schemas.openxmlformats.org/package/2006/relationships";
const TYPES: &str = "http://schemas.openxmlformats.org/package/2006/content-types";
const BASE: &str = "application/vnd.openxmlformats-officedocument.wordprocessingml.";

type AssetReader<'a> = dyn Fn(&Path) -> Result<Vec<u8>> + 'a;

pub(crate) fn generate(
    document: &Document<'_>,
    read_asset: impl Fn(&Path) -> Result<Vec<u8>>,
) -> Result<Vec<u8>> {
    let mut writer = Writer::new(&read_asset, document.metadata.page.text_width());
    let attached = anchors(&document.blocks)?;
    let mut main = format!("{DECL}<w:document xmlns:w=\"{W}\" xmlns:r=\"{R}\" xmlns:wp=\"{WP}\" xmlns:a=\"{A}\" xmlns:pic=\"{PIC}\"><w:body>");
    for (index, block) in document.blocks.iter().enumerate() {
        let floats = attached.get(&index).map_or(&[][..], Vec::as_slice);
        writer.block(&mut main, block, floats).map_err(|e| {
            let id = block.id.as_deref().unwrap_or("unassigned");
            format!(
                "{e} [node {id}, Markdown bytes {}..{}]",
                block.range.start, block.range.end
            )
        })?;
    }
    let page = &document.metadata.page;
    write!(
        main,
        r#"<w:sectPr><w:pgSz w:w="{}" w:h="{}"{} /><w:pgMar w:top="{}" w:right="{}" w:bottom="{}" w:left="{}" w:header="0" w:footer="0" w:gutter="0"/></w:sectPr></w:body></w:document>"#,
        twips(page.width),
        twips(page.height),
        if page.landscape {
            r#" w:orient="landscape""#
        } else {
            ""
        },
        twips(page.margin[0]),
        twips(page.margin[1]),
        twips(page.margin[2]),
        twips(page.margin[3])
    )?;
    writer.finish(main, &document.metadata)
}

fn twips(emu: i64) -> i64 {
    (emu + 317) / 635
}

fn anchors<'a>(blocks: &'a [Block<'_>]) -> Result<BTreeMap<usize, Vec<&'a Image>>> {
    let paragraph_ids: BTreeMap<_, _> = blocks
        .iter()
        .enumerate()
        .filter(|(_, block)| matches!(block.kind, Kind::Paragraph(_) | Kind::Heading(_, _)))
        .filter_map(|(i, block)| block.id.as_deref().map(|id| (id, i)))
        .collect();
    let mut seen_paragraph = None;
    let mut attached = BTreeMap::<usize, Vec<&Image>>::new();
    for (index, block) in blocks.iter().enumerate() {
        match &block.kind {
            Kind::Paragraph(_) | Kind::Heading(_, _) => seen_paragraph = Some(index),
            Kind::Float(image) => {
                let target = match image.anchor.as_deref() {
                    Some(id) => *paragraph_ids
                        .get(id)
                        .ok_or_else(|| format!("missing image anchor: {id}"))?,
                    None => seen_paragraph.unwrap_or(index),
                };
                attached.entry(target).or_default().push(image);
            }
            _ => {}
        }
    }
    Ok(attached)
}

struct Writer<'a> {
    reader: &'a AssetReader<'a>,
    width: i64,
    parts: BTreeMap<String, Vec<u8>>,
    relations: String,
    relation_count: usize,
    pictures: usize,
    numbering: Vec<Option<u64>>,
    media: BTreeMap<String, (usize, i64, i64)>,
}

impl<'a> Writer<'a> {
    fn new(reader: &'a AssetReader<'a>, width: i64) -> Self {
        let mut writer = Self {
            reader,
            width,
            parts: BTreeMap::new(),
            relations: format!("{DECL}<Relationships xmlns=\"{RELS}\">"),
            relation_count: 0,
            pictures: 0,
            numbering: Vec::new(),
            media: BTreeMap::new(),
        };
        writer
            .relationship("styles", "styles.xml", false)
            .expect("static relationship");
        writer
    }

    fn relationship(&mut self, kind: &str, target: &str, external: bool) -> Result<usize> {
        self.relation_count += 1;
        let id = self.relation_count;
        write!(
            self.relations,
            r#"<Relationship Id="rId{id}" Type="{R}/{kind}" Target=""#
        )?;
        push_xml(&mut self.relations, target)?;
        self.relations.push('"');
        if external {
            self.relations.push_str(r#" TargetMode="External""#);
        }
        self.relations.push_str("/>");
        Ok(id)
    }

    fn finish(mut self, main: String, metadata: &Metadata) -> Result<Vec<u8>> {
        self.parts
            .insert("word/document.xml".into(), main.into_bytes());
        self.parts
            .insert("word/styles.xml".into(), styles(metadata)?.into_bytes());
        let mut overrides = String::new();
        if !self.numbering.is_empty() {
            self.relationship("numbering", "numbering.xml", false)?;
            self.parts.insert(
                "word/numbering.xml".into(),
                numbering(&self.numbering)?.into_bytes(),
            );
            write!(
                overrides,
                r#"<Override PartName="/word/numbering.xml" ContentType="{BASE}numbering+xml"/>"#
            )?;
        }
        let png = if self.media.is_empty() {
            ""
        } else {
            r#"<Default Extension="png" ContentType="image/png"/>"#
        };
        self.relations.push_str("</Relationships>");
        self.parts.insert(
            "word/_rels/document.xml.rels".into(),
            self.relations.into_bytes(),
        );
        self.parts.insert("_rels/.rels".into(), format!(
            r#"{DECL}<Relationships xmlns="{RELS}"><Relationship Id="rId1" Type="{R}/officeDocument" Target="word/document.xml"/></Relationships>"#
        ).into_bytes());
        self.parts.insert("[Content_Types].xml".into(), format!(
            r#"{DECL}<Types xmlns="{TYPES}"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>{png}<Override PartName="/word/document.xml" ContentType="{MAIN_TYPE}"/><Override PartName="/word/styles.xml" ContentType="{BASE}styles+xml"/>{overrides}</Types>"#
        ).into_bytes());
        let raw = zip_parts(&self.parts)?;
        Package::read(&raw)?;
        Ok(raw)
    }

    fn block(&mut self, output: &mut String, block: &Block<'_>, floats: &[&Image]) -> Result<()> {
        match &block.kind {
            Kind::Paragraph(items) | Kind::Heading(_, items) => {
                output.push_str("<w:p>");
                if let Kind::Heading(level, _) = block.kind {
                    write!(
                        output,
                        r#"<w:pPr><w:pStyle w:val="Heading{level}"/></w:pPr>"#
                    )?;
                }
                self.inlines(output, items)?;
                for image in floats {
                    self.image(output, image, true)?;
                }
                output.push_str("</w:p>");
            }
            Kind::PageBreak => output.push_str(r#"<w:p><w:r><w:br w:type="page"/></w:r></w:p>"#),
            Kind::Table(table) => self.table(output, table)?,
            Kind::List { start, items } => {
                if start.is_some_and(|start| start > i32::MAX as u64) {
                    return fail("numbered list start is outside Word limits");
                }
                self.numbering.push(*start);
                let id = self.numbering.len();
                for item in items {
                    write!(
                        output,
                        r#"<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="{id}"/></w:numPr></w:pPr>"#
                    )?;
                    self.inlines(output, item)?;
                    output.push_str("</w:p>");
                }
            }
            Kind::Float(_) => {
                if !floats.is_empty() {
                    output.push_str("<w:p>");
                    for image in floats {
                        self.image(output, image, true)?;
                    }
                    output.push_str("</w:p>");
                }
            }
            Kind::Opaque(_) => return fail("opaque object requires the original DOCX package"),
            Kind::Unsupported(message) => return fail(message),
        }
        Ok(())
    }

    fn inlines(&mut self, output: &mut String, items: &[Inline]) -> Result<()> {
        for item in items {
            match item {
                Inline::Text(text, marks) => {
                    output.push_str("<w:r>");
                    if marks.bold || marks.italic || marks.strike {
                        output.push_str("<w:rPr>");
                        if marks.bold {
                            output.push_str("<w:b/>");
                        }
                        if marks.italic {
                            output.push_str("<w:i/>");
                        }
                        if marks.strike {
                            output.push_str("<w:strike/>");
                        }
                        output.push_str("</w:rPr>");
                    }
                    output.push_str(r#"<w:t xml:space="preserve">"#);
                    push_xml(output, text)?;
                    output.push_str("</w:t></w:r>");
                }
                Inline::Break => output.push_str("<w:r><w:br/></w:r>"),
                Inline::Link {
                    url,
                    title,
                    content,
                } => {
                    let Some((scheme, rest)) = url.split_once(':') else {
                        return fail("strict hyperlinks require an absolute HTTP(S) or mailto URL");
                    };
                    if !(matches!(scheme, "http" | "https")
                        && rest.starts_with("//")
                        && rest.len() > 2
                        || scheme == "mailto" && !rest.is_empty())
                        || url.chars().any(char::is_whitespace)
                    {
                        return fail("unsafe or unsupported hyperlink URL");
                    }
                    let id = self.relationship("hyperlink", url, true)?;
                    write!(output, r#"<w:hyperlink r:id="rId{id}""#)?;
                    if !title.is_empty() {
                        output.push_str(r#" w:tooltip=""#);
                        push_xml(output, title)?;
                        output.push('"');
                    }
                    output.push('>');
                    self.inlines(output, content)?;
                    output.push_str("</w:hyperlink>");
                }
                Inline::Image(image) => self.image(output, image, false)?,
            }
        }
        Ok(())
    }

    fn table(&mut self, output: &mut String, table: &Table) -> Result<()> {
        let columns = table.alignment.len();
        if !(1..=63).contains(&columns) {
            return fail("table must contain 1–63 columns");
        }
        let widths: Vec<i64> = match &table.widths {
            Some(widths) => widths.iter().copied().map(twips).collect(),
            None => {
                let total = twips(self.width);
                let count = columns as i64;
                (0..count)
                    .map(|index| total * (index + 1) / count - total * index / count)
                    .collect()
            }
        };
        if widths.contains(&0) {
            return fail("table cells are too narrow");
        }
        let total: i64 = widths.iter().sum();
        write!(
            output,
            r#"<w:tbl><w:tblPr><w:tblW w:w="{total}" w:type="dxa"/><w:tblLayout w:type="fixed"/></w:tblPr><w:tblGrid>"#
        )?;
        for width in &widths {
            write!(output, r#"<w:gridCol w:w="{width}"/>"#)?;
        }
        output.push_str("</w:tblGrid>");
        for (index, row) in table.rows.iter().enumerate() {
            output.push_str("<w:tr>");
            if index == 0 && table.header {
                output.push_str("<w:trPr><w:tblHeader/></w:trPr>");
            }
            let mut column = 0;
            for cell in row {
                let span = cell.span;
                let width: i64 = widths[column..column + span].iter().sum();
                write!(
                    output,
                    r#"<w:tc><w:tcPr><w:tcW w:w="{width}" w:type="dxa"/>"#
                )?;
                if span > 1 {
                    write!(output, r#"<w:gridSpan w:val="{span}"/>"#)?;
                }
                output.push_str("</w:tcPr><w:p>");
                let align = format!("{:?}", table.alignment[column]).to_ascii_lowercase();
                if align != "none" {
                    write!(output, r#"<w:pPr><w:jc w:val="{align}"/></w:pPr>"#)?;
                }
                let previous = std::mem::replace(&mut self.width, width * 635);
                let result = self.inlines(output, &cell.content);
                self.width = previous;
                result?;
                output.push_str("</w:p></w:tc>");
                column += span;
            }
            output.push_str("</w:tr>");
        }
        output.push_str("</w:tbl>");
        Ok(())
    }

    fn image(&mut self, output: &mut String, image: &Image, floating: bool) -> Result<()> {
        let path = Path::new(&image.path);
        if !image.path.starts_with("assets/")
            || image.path.contains(['\\', ':', '\0'])
            || image
                .path
                .split('/')
                .any(|part| matches!(part, "" | "." | ".."))
            || path
                .extension()
                .and_then(|ext| ext.to_str())
                .is_none_or(|ext| !ext.eq_ignore_ascii_case("png"))
        {
            return fail("supported images must be local PNG files under assets/");
        }
        let (rel, natural_width, natural_height) = if let Some(&item) = self.media.get(&image.path)
        {
            item
        } else {
            let bytes = (self.reader)(path)?;
            let (width, height) = png_size(&bytes)?;
            let name = format!("media/image{}.png", self.media.len() + 1);
            let id = self.relationship("image", &name, false)?;
            self.parts.insert(format!("word/{name}"), bytes);
            self.media.insert(image.path.clone(), (id, width, height));
            (id, width, height)
        };
        let (width, height) = match (image.width, image.height) {
            (Some(width), Some(height)) => (width, height),
            (Some(width), None) => (width, scale(natural_height, width, natural_width)?),
            (None, Some(height)) => (scale(natural_width, height, natural_height)?, height),
            (None, None) => {
                let width = natural_width.min(self.width);
                (width, scale(natural_height, width, natural_width)?)
            }
        };
        if !(1..=100_000_000).contains(&width) || !(1..=100_000_000).contains(&height) {
            return fail("image dimensions exceed OOXML adapter bounds");
        }
        self.pictures += 1;
        let pic = self.pictures;
        let tag = if floating { "anchor" } else { "inline" };
        write!(
            output,
            r#"<w:r><w:drawing><wp:{tag} distT="{}" distB="{}" distL="{}" distR="{}""#,
            image.gap, image.gap, image.gap, image.gap
        )?;
        if floating {
            let overlap = u8::from(image.allow_overlap);
            write!(
                output,
                r#" simplePos="0" relativeHeight="{pic}" behindDoc="0" locked="0" layoutInCell="1" allowOverlap="{overlap}"><wp:simplePos x="0" y="0"/><wp:positionH relativeFrom="column"><wp:align>{}</wp:align></wp:positionH><wp:positionV relativeFrom="paragraph"><wp:posOffset>0</wp:posOffset></wp:positionV>"#,
                image.align
            )?;
        } else {
            output.push('>');
        }
        write!(
            output,
            r#"<wp:extent cx="{width}" cy="{height}"/><wp:effectExtent l="0" t="0" r="0" b="0"/>"#
        )?;
        if floating {
            write!(output, r#"<wp:wrapSquare wrapText="{}"/>"#, image.wrap_side)?;
        }
        write!(
            output,
            r#"<wp:docPr id="{pic}" name="Picture {pic}" descr=""#
        )?;
        push_xml(output, &image.alt)?;
        write!(
            output,
            r#""/><wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr><a:graphic><a:graphicData uri="{PIC}"><pic:pic><pic:nvPicPr><pic:cNvPr id="{pic}" name="Picture {pic}"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rId{rel}"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="{width}" cy="{height}"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:{tag}></w:drawing></w:r>"#
        )?;
        Ok(())
    }
}

fn scale(value: i64, numerator: i64, denominator: i64) -> Result<i64> {
    Ok(i64::try_from(
        (i128::from(value) * i128::from(numerator) + i128::from(denominator / 2))
            / i128::from(denominator),
    )?)
}

pub(crate) fn png_size(bytes: &[u8]) -> Result<(i64, i64)> {
    if bytes.len() < 45 || !bytes.starts_with(b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR") {
        return fail("invalid PNG header");
    }
    let u32_at = |slice: &[u8]| u32::from_be_bytes(slice.try_into().expect("four-byte PNG field"));
    let width = i64::from(u32_at(&bytes[16..20]));
    let height = i64::from(u32_at(&bytes[20..24]));
    if width <= 0 || height <= 0 || width > 100_000_000 / height {
        return fail("PNG dimensions exceed limits");
    }
    let mut remaining = &bytes[8..];
    let mut pitch = (9525, 9525);
    let mut has_data = false;
    while remaining.len() >= 12 {
        let (header, data) = remaining.split_at(8);
        let size = u32_at(&header[..4]) as usize;
        if size > data.len() - 4 {
            return fail("truncated PNG chunk");
        }
        let body = &data[..size];
        remaining = &data[size + 4..];
        match &header[4..] {
            b"pHYs" if body.len() == 9 && body[8] == 1 => {
                let px = i64::from(u32_at(&body[..4]));
                let py = i64::from(u32_at(&body[4..8]));
                if px > 0 && py > 0 {
                    pitch = ((36_000_000 + px / 2) / px, (36_000_000 + py / 2) / py);
                }
            }
            b"IDAT" => has_data = true,
            b"IEND"
                if size == 0 && remaining.is_empty() && has_data && pitch.0 > 0 && pitch.1 > 0 =>
            {
                return Ok((width * pitch.0, height * pitch.1));
            }
            _ => {}
        }
    }
    fail("PNG is missing complete image chunks")
}

fn styles(metadata: &Metadata) -> Result<String> {
    let mut xml = format!("{DECL}<w:styles xmlns:w=\"{W}\">");
    for level in 0..=6 {
        let (id, name, default) = if level == 0 {
            (
                "Normal".to_owned(),
                "Normal".to_owned(),
                r#" w:default="1""#,
            )
        } else {
            (format!("Heading{level}"), format!("heading {level}"), "")
        };
        let style = metadata.styles.get(&id).cloned().unwrap_or_default();
        write!(
            xml,
            r#"<w:style w:type="paragraph"{default} w:styleId="{id}"><w:name w:val="{name}"/>"#
        )?;
        if let Some(parent) = style
            .based_on
            .as_deref()
            .or((level != 0).then_some("Normal"))
        {
            write!(xml, r#"<w:basedOn w:val="{parent}"/>"#)?;
        }
        if level != 0 {
            xml.push_str(r#"<w:next w:val="Normal"/><w:qFormat/>"#);
        }
        xml.push_str("<w:pPr>");
        if let Some(keep) = style.keep_with_next.or((level != 0).then_some(true)) {
            write!(xml, r#"<w:keepNext w:val="{}"/>"#, u8::from(keep))?;
        }
        if style.space_after.is_some() || style.line_height.is_some() {
            xml.push_str("<w:spacing");
            if let Some(space) = style.space_after {
                write!(xml, r#" w:after="{}""#, twips(space))?;
            }
            if let Some(height) = style.line_height {
                write!(xml, r#" w:line="{height}" w:lineRule="auto""#)?;
            }
            xml.push_str("/>");
        }
        if level != 0 {
            write!(xml, r#"<w:outlineLvl w:val="{}"/>"#, level - 1)?;
        }
        xml.push_str("</w:pPr><w:rPr>");
        if let Some(font) = &style.font {
            let mut latin = String::new();
            let mut east = String::new();
            push_xml(&mut latin, font)?;
            push_xml(&mut east, style.east_asia_font.as_deref().unwrap_or(font))?;
            write!(
                xml,
                r#"<w:rFonts w:ascii="{latin}" w:hAnsi="{latin}" w:eastAsia="{east}"/>"#
            )?;
        }
        if let Some(bold) = style.bold.or((level != 0).then_some(true)) {
            write!(xml, r#"<w:b w:val="{}"/>"#, u8::from(bold))?;
        }
        if let Some(italic) = style.italic {
            write!(xml, r#"<w:i w:val="{}"/>"#, u8::from(italic))?;
        }
        if let Some(size) = style.font_size {
            let size = (size + 3175) / 6350;
            write!(xml, r#"<w:sz w:val="{size}"/><w:szCs w:val="{size}"/>"#)?;
        } else if level != 0 {
            let size = 36 - level * 2;
            write!(xml, r#"<w:sz w:val="{size}"/><w:szCs w:val="{size}"/>"#)?;
        }
        xml.push_str("</w:rPr></w:style>");
    }
    xml.push_str("</w:styles>");
    Ok(xml)
}

fn numbering(lists: &[Option<u64>]) -> Result<String> {
    let mut xml = format!("{DECL}<w:numbering xmlns:w=\"{W}\">");
    for (index, start) in lists.iter().enumerate() {
        let id = index + 1;
        let (format, label) = if start.is_some() {
            ("decimal", "%1.")
        } else {
            ("bullet", "•")
        };
        write!(
            xml,
            r#"<w:abstractNum w:abstractNumId="{id}"><w:multiLevelType w:val="singleLevel"/><w:lvl w:ilvl="0"><w:start w:val="{}"/><w:numFmt w:val="{format}"/><w:lvlText w:val="{label}"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum>"#,
            start.unwrap_or(1)
        )?;
    }
    for id in 1..=lists.len() {
        write!(
            xml,
            r#"<w:num w:numId="{id}"><w:abstractNumId w:val="{id}"/></w:num>"#
        )?;
    }
    xml.push_str("</w:numbering>");
    Ok(xml)
}
