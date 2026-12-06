use crate::{length, Cell, Document, Error, Inline, Kind, Table};
use can_document_core::valid_id;
use pulldown_cmark::Alignment;
use std::collections::BTreeMap;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Image {
    pub id: Option<String>,
    pub path: String,
    pub alt: String,
    pub width: Option<i64>,
    pub height: Option<i64>,
    pub percentage: bool,
    pub anchor: Option<String>,
    pub align: String,
    pub gap: i64,
    pub wrap_side: String,
    pub allow_overlap: bool,
}

impl Image {
    pub(crate) fn inline(path: String, alt: String) -> Self {
        Self {
            id: None,
            path,
            alt,
            width: None,
            height: None,
            percentage: false,
            anchor: None,
            align: "left".into(),
            gap: 0,
            wrap_side: "bothSides".into(),
            allow_overlap: false,
        }
    }
}

type Attrs<'a> = BTreeMap<&'a str, &'a str>;

pub(crate) fn has_inline_directive(source: &str) -> bool {
    let mut escaped = false;
    for (offset, ch) in source.char_indices() {
        if ch == ':' && !escaped {
            let tail = &source[offset + 1..];
            let name = tail
                .trim_start_matches(|c: char| c.is_ascii_alphanumeric() || c == '-' || c == '_');
            if tail.len() != name.len() && name.starts_with(['[', '{']) {
                return true;
            }
        }
        escaped = ch == '\\' && !escaped;
    }
    false
}

pub(crate) fn parse(
    source: &str,
    start: usize,
    width: i64,
) -> Option<Result<(Kind, usize), Error>> {
    let mut lines = Lines {
        remaining: &source[start..],
        end: start,
    };
    let first = lines.next()?;
    if !first.starts_with("::") {
        return None;
    }
    let fence = first.bytes().take_while(|&b| b == b':').count();
    let directive = &first[fence..];
    Some((|| {
        let kind = match (fence, directive) {
            (2, "pagebreak") => Kind::PageBreak,
            (2, value) if value.starts_with("opaque[") && value.ends_with(']') => {
                Kind::Opaque(value[7..value.len() - 1].to_owned())
            }
            (2, value) if value.starts_with("image[") => image(value, width)?,
            (5, value) if value.starts_with("table{") => fixed_table(value, &mut lines, width)?,
            _ => Kind::Unsupported("Can directive has no strict DOCX mapping".into()),
        };
        Ok((kind, lines.end))
    })())
}

struct Lines<'a> {
    remaining: &'a str,
    end: usize,
}
impl<'a> Iterator for Lines<'a> {
    type Item = &'a str;

    fn next(&mut self) -> Option<Self::Item> {
        if self.remaining.is_empty() {
            return None;
        }
        let newline = self
            .remaining
            .find('\n')
            .map_or(self.remaining.len(), |i| i + 1);
        let (line, rest) = self.remaining.split_at(newline);
        self.remaining = rest;
        self.end += newline;
        Some(line.trim_end_matches(['\r', '\n', ' ', '\t']))
    }
}

fn attrs(mut raw: &str) -> Result<Attrs<'_>, Error> {
    if raw.is_empty() {
        return Ok(BTreeMap::new());
    }
    raw = raw
        .strip_prefix('{')
        .and_then(|s| s.strip_suffix('}'))
        .ok_or_else(|| Error::new("directive attributes require braces"))?;
    let mut attributes = BTreeMap::new();
    while !raw.trim().is_empty() {
        let (name, rest) = raw
            .trim_start()
            .split_once("=\"")
            .ok_or_else(|| Error::new("directive attributes require double-quoted values"))?;
        if !valid_id(name) || name.contains('_') {
            return Err(Error::new("invalid directive attribute name"));
        }
        let (value, rest) = rest
            .split_once('"')
            .ok_or_else(|| Error::new("unclosed attribute"))?;
        if !rest.is_empty() && !rest.starts_with(char::is_whitespace) {
            return Err(Error::new(
                "directive attributes require whitespace separators",
            ));
        }
        if attributes.insert(name, value).is_some() {
            return Err(Error::new("duplicate directive attribute"));
        }
        raw = rest;
    }
    Ok(attributes)
}

fn image(value: &str, width: i64) -> Result<Kind, Error> {
    let label = &value["image[".len()..];
    let (label, tail) = label
        .split_once(']')
        .ok_or_else(|| Error::new("unclosed image label"))?;
    let mut fields = attrs(tail)?;
    let path = fields
        .remove("src")
        .filter(|s| !s.is_empty())
        .ok_or_else(|| Error::new("image src required"))?;
    let mut image = Image::inline(path.to_owned(), label.to_owned());
    for (key, field) in [("id", &mut image.id), ("anchor", &mut image.anchor)] {
        if let Some(id) = fields.remove(key) {
            if !valid_id(id) {
                return Err(Error::new(format!("invalid image {key}")));
            }
            *field = Some(id.to_owned());
        }
    }
    if let Some(value) = fields.remove("width") {
        image.percentage = value.ends_with('%');
        image.width = Some(if image.percentage {
            percent(value, width)?
        } else {
            length(value)?
        });
    }
    image.height = fields.remove("height").map(length).transpose()?;
    if image.width == Some(0) || image.height == Some(0) {
        return Err(Error::new("image dimensions must be positive"));
    }
    let wrap = fields.remove("wrap").unwrap_or("square");
    let kind = match wrap {
        "inline" if image.anchor.is_none() => {
            if !fields.is_empty() {
                return Err(Error::new("inline image has unsupported attributes"));
            }
            Kind::Paragraph(vec![Inline::Image(image)])
        }
        "square" => {
            image.align = match fields.remove("align").unwrap_or("left") {
                align @ ("left" | "center" | "right") => align.to_owned(),
                _ => return Err(Error::new("invalid image alignment")),
            };
            image.gap = fields
                .remove("gap")
                .map(length)
                .transpose()?
                .unwrap_or_default();
            image.wrap_side = match fields.remove("wrap-side").unwrap_or("both") {
                "both" => "bothSides",
                "left" => "left",
                "right" => "right",
                "largest" => "largest",
                _ => return Err(Error::new("invalid image wrap-side")),
            }
            .to_owned();
            image.allow_overlap = match fields.remove("allow-overlap").unwrap_or("false") {
                "true" => true,
                "false" => false,
                _ => return Err(Error::new("allow-overlap must be true or false")),
            };
            if !fields.is_empty() {
                return Err(Error::new("unsupported floating image attribute"));
            }
            Kind::Float(image)
        }
        _ => return Err(Error::new("unsupported image wrap or anchor")),
    };
    Ok(kind)
}

fn percent(value: &str, width: i64) -> Result<i64, Error> {
    if let Some(raw) = value.strip_suffix('%') {
        let amount = raw
            .parse::<f64>()
            .map_err(|_| Error::new("invalid percentage"))?;
        if amount.is_finite() && amount > 0.0 && amount <= 100.0 {
            let emu = (width as f64 * amount / 100.0).round() as i64;
            if emu > 0 {
                return Ok(emu);
            }
        }
    }
    Err(Error::new(
        "percentage must resolve to a positive length within the container",
    ))
}

fn fixed_table(value: &str, lines: &mut Lines<'_>, width: i64) -> Result<Kind, Error> {
    let mut fields = attrs(&value["table".len()..])?;
    if fields.remove("layout").unwrap_or("fixed") != "fixed" {
        return Err(Error::new("only fixed extended tables are supported"));
    }
    let id = fields.remove("id").filter(|id| valid_id(id));
    if id.is_none() {
        return Err(Error::new("extended table requires a valid ID"));
    }
    let cols = fields
        .remove("columns")
        .ok_or_else(|| Error::new("fixed table needs columns"))?;
    let widths = cols
        .split(',')
        .map(|value| {
            let value = value.trim();
            if value.ends_with('%') {
                percent(value, width)
            } else {
                length(value)
            }
        })
        .collect::<Result<Vec<_>, _>>()?;
    if widths.len() > 63
        || widths.iter().any(|&w| w < 635)
        || widths.iter().sum::<i64>() > width + 317 * widths.len() as i64
    {
        return Err(Error::new(
            "table columns exceed available width or have invalid dimensions",
        ));
    }
    if !fields.is_empty() {
        return Err(Error::new("unsupported table attributes"));
    }
    let mut rows = Vec::new();
    loop {
        match lines.next() {
            Some(":::::") if !rows.is_empty() => break,
            Some("::::row") => rows.push(read_row(lines, widths.len())?),
            Some("") => {}
            _ => return Err(Error::new("expected table row or closing table fence")),
        }
    }
    Ok(Kind::Table(Table {
        alignment: vec![Alignment::None; widths.len()],
        rows,
        header: false,
        widths: Some(widths),
        id: id.map(str::to_owned),
        border_rgb: None,
    }))
}

fn read_row(lines: &mut Lines<'_>, columns: usize) -> Result<Vec<Cell>, Error> {
    let mut row = Vec::new();
    let mut covered = 0;
    loop {
        let line = lines
            .next()
            .ok_or_else(|| Error::new("unclosed table row"))?;
        if line == "::::" {
            break;
        }
        if line.is_empty() {
            continue;
        }
        let raw = line
            .strip_prefix(":::cell")
            .ok_or_else(|| Error::new("expected cell fence"))?;
        let mut fields = attrs(raw)?;
        let span = fields
            .remove("colspan")
            .unwrap_or("1")
            .parse::<usize>()
            .map_err(|_| Error::new("invalid column span"))?;
        if span == 0 || span > columns - covered || !fields.is_empty() {
            return Err(Error::new(
                "invalid table span or unsupported cell attribute",
            ));
        }
        covered += span;
        let mut source = String::new();
        loop {
            match lines.next() {
                Some(":::") => break,
                Some(line) if !line.trim_start().starts_with("::") => {
                    source.push_str(line);
                    source.push('\n');
                }
                _ => return Err(Error::new("unclosed cell or unsupported nested table")),
            }
        }
        if source.starts_with("---") {
            return Err(Error::new("cell cannot contain front matter"));
        }
        let doc = Document::parse(&source)?;
        let content = match doc.blocks.as_slice() {
            [] => Vec::new(),
            [block] if block.id.is_none() => match &block.kind {
                Kind::Paragraph(items) => items.clone(),
                _ => return Err(Error::new("cell requires one paragraph")),
            },
            _ => return Err(Error::new("cell requires one paragraph")),
        };
        row.push(Cell {
            content,
            span,
            row_span: 1,
            bg_rgb: None,
        });
    }
    if covered != columns {
        return Err(Error::new("table row does not cover its grid"));
    }
    Ok(row)
}
