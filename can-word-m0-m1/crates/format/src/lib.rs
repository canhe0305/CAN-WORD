//! Source-preserving Can Markdown parsing and a strict DOCX projection.
mod extensions;
mod metadata;
mod serialization;

use can_document_core::valid_id;
use pulldown_cmark::{Alignment, Event, Options, Parser, Tag, TagEnd};
use std::{collections::BTreeSet, fmt, ops::Range};

pub use extensions::Image;
pub use metadata::{length, Metadata, Page, Style};
pub use serialization::{FormattedMarkdown, SyntaxKind, SyntaxSpan};

pub const MAX_MARKDOWN: usize = 16 * 1024 * 1024;

#[derive(Debug)]
pub struct Error {
    pub message: String,
    pub range: Option<Range<usize>>,
}

impl Error {
    pub fn new(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            range: None,
        }
    }
    fn at(mut self, range: Range<usize>) -> Self {
        self.range = Some(range);
        self
    }
}

impl fmt::Display for Error {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(formatter, "{}", self.message)?;
        if let Some(range) = &self.range {
            write!(
                formatter,
                " (Markdown bytes {}..{})",
                range.start, range.end
            )?;
        }
        Ok(())
    }
}
impl std::error::Error for Error {}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Marks {
    pub bold: bool,
    pub italic: bool,
    pub strike: bool,
    pub underline: bool,
    pub superscript: bool,
    pub subscript: bool,
    pub color_rgb: Option<u32>,
    pub background_rgb: Option<u32>,
    pub size_half_pt: Option<u16>,
    pub font_family: Option<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Inline {
    Text(String, Marks),
    Break,
    Link {
        url: String,
        title: String,
        content: Vec<Inline>,
    },
    Image(Image),
}

#[derive(Clone, Debug, PartialEq)]
pub enum Kind {
    Paragraph(Vec<Inline>),
    Heading(u8, Vec<Inline>),
    PageBreak,
    Float(Image),
    Table(Table),
    List {
        start: Option<u64>,
        items: Vec<Vec<Inline>>,
    },
    Opaque(String),
    Unsupported(String),
}

#[derive(Clone, Debug, PartialEq)]
pub struct Table {
    pub id: Option<String>,
    pub alignment: Vec<Alignment>,
    pub rows: Vec<Vec<Cell>>,
    pub header: bool,
    pub widths: Option<Vec<i64>>,
    pub border_rgb: Option<u32>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Cell {
    pub content: Vec<Inline>,
    pub span: usize,
    pub row_span: usize,
    pub bg_rgb: Option<u32>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct BorderEdge {
    pub width_eighth_pt: u16,
    pub color_rgb: u32,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ParagraphBorders {
    pub top: Option<BorderEdge>,
    pub bottom: Option<BorderEdge>,
    pub left: Option<BorderEdge>,
    pub right: Option<BorderEdge>,
}

impl ParagraphBorders {
    pub fn is_empty(&self) -> bool {
        self.top.is_none() && self.bottom.is_none() && self.left.is_none() && self.right.is_none()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TextAlign {
    Left,
    Center,
    Right,
    Both,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct BlockStyle {
    pub align: Option<TextAlign>,
    pub line_240: Option<u32>,
    pub line_exact_twips: Option<u32>,
    pub space_before_twips: Option<u32>,
    pub space_after_twips: Option<u32>,
    pub first_line_twips: Option<u32>,
    pub hanging_twips: Option<u32>,
    pub left_indent_twips: Option<u32>,
    pub right_indent_twips: Option<u32>,
    pub pbg_rgb: Option<u32>,
    pub borders: ParagraphBorders,
}

impl BlockStyle {
    pub fn is_empty(&self) -> bool {
        self.align.is_none()
            && self.line_240.is_none()
            && self.line_exact_twips.is_none()
            && self.space_before_twips.is_none()
            && self.space_after_twips.is_none()
            && self.first_line_twips.is_none()
            && self.hanging_twips.is_none()
            && self.left_indent_twips.is_none()
            && self.right_indent_twips.is_none()
            && self.pbg_rgb.is_none()
            && self.borders.is_empty()
    }
}

#[derive(Debug)]
pub struct Block<'a> {
    pub id: Option<String>,
    id_range: Option<Range<usize>>,
    pub range: Range<usize>,
    pub source: &'a str,
    pub kind: Kind,
    pub style: BlockStyle,
}

#[derive(Debug)]
pub struct Document<'a> {
    source: &'a str,
    body_start: usize,
    pub metadata: Metadata,
    pub blocks: Vec<Block<'a>>,
}

impl<'a> Document<'a> {
    pub fn parse(source: &'a str) -> Result<Self, Error> {
        if source.len() > MAX_MARKDOWN {
            return Err(Error::new("Markdown size limit exceeded"));
        }
        if source.contains('\0') {
            return Err(Error::new("NUL is forbidden in Markdown"));
        }
        let (metadata, offset) = metadata::parse(source)?;
        let mut document = Self {
            source,
            body_start: offset,
            metadata,
            blocks: Vec::new(),
        };
        let mut pending = None;
        let mut pending_style: Option<BlockStyle> = None;
        let mut pending_table_meta: Option<TableMeta> = None;
        let mut ids = BTreeSet::new();
        let mut groups = Groups::new(&source[offset..], offset);
        while let Some((range, events)) = groups.next() {
            let raw = source[range.clone()].trim_end_matches(['\r', '\n']);
            if let Some(spec) = raw
                .strip_prefix("<!-- can:p ")
                .and_then(|s| s.strip_suffix(" -->"))
            {
                pending_style = parse_block_style(spec);
                continue;
            }
            if let Some(spec) = raw
                .strip_prefix("<!-- can:tbl ")
                .and_then(|s| s.strip_suffix(" -->"))
            {
                pending_table_meta = parse_table_meta(spec);
                continue;
            }
            if let Some(id) = raw
                .strip_prefix("<!-- can:id=")
                .and_then(|s| s.strip_suffix(" -->"))
            {
                if !valid_id(id) || pending.is_some() || !ids.insert(id.to_owned()) {
                    return Err(Error::new("invalid, consecutive or duplicate block ID").at(range));
                }
                pending = Some((id.to_owned(), range));
                continue;
            }
            let (id, id_range) = match pending.take() {
                Some((id, id_range)) => {
                    let between = &source[id_range.end..range.start];
                    if !between.trim().is_empty()
                        || between.bytes().filter(|&b| b == b'\n').count() > 1
                    {
                        return Err(Error::new("block ID must precede the next block").at(range));
                    }
                    (Some(id), Some(id_range))
                }
                None => (None, None),
            };
            let (mut kind, mut end) =
                if matches!(events.first(), Some(Event::Start(Tag::Paragraph))) {
                    match extensions::parse(
                        source,
                        range.start,
                        document.metadata.page.text_width(),
                    ) {
                        Some(result) => result.map_err(|error| error.at(range.clone()))?,
                        None => (project(&events, raw), range.end),
                    }
                } else {
                    (project(&events, raw), range.end)
                };
            let commonmark_end = if end > range.end {
                groups.skip_before(end).max(range.end)
            } else {
                range.end
            };
            if end < commonmark_end && !source[end..commonmark_end].trim().is_empty() {
                kind = Kind::Unsupported("add a blank line after the Can directive".into());
                end = commonmark_end;
            }
            let object_id = match &kind {
                Kind::Float(image) => image.id.as_ref(),
                Kind::Paragraph(items) => match items.as_slice() {
                    [Inline::Image(image)] => image.id.as_ref(),
                    _ => None,
                },
                Kind::Table(table) => table.id.as_ref(),
                _ => None,
            };
            if let Some(object_id) = object_id {
                if !ids.insert(object_id.clone()) {
                    return Err(Error::new("duplicate object ID").at(range));
                }
            }
            let range = range.start..end;
            let raw = source[range.clone()].trim_end_matches(['\r', '\n']);
            let mut kind = match kind {
                Kind::Opaque(ref reference) if id.as_deref() != Some(reference) => {
                    return Err(Error::new("opaque reference must match its block ID").at(range));
                }
                kind => kind,
            };
            if let (Kind::Table(ref mut tbl), Some(meta)) = (&mut kind, pending_table_meta.take()) {
                apply_table_meta(tbl, &meta, document.metadata.page.text_width());
            }
            document.blocks.push(Block {
                id,
                id_range,
                range,
                source: raw,
                kind,
                style: pending_style.take().unwrap_or_default(),
            });
        }
        if pending.is_some() {
            return Err(Error::new("dangling block ID"));
        }
        Ok(document)
    }

    /// Treat typed text as literal paragraphs instead of interpreting Markdown punctuation.
    /// The caller normalizes platform line endings to LF before creating the document.
    pub fn from_plain_text(source: &'a str) -> Result<Self, Error> {
        if source.len() > MAX_MARKDOWN {
            return Err(Error::new("document size limit exceeded"));
        }
        if source
            .chars()
            .any(|ch| ch.is_control() && !matches!(ch, '\n' | '\t'))
        {
            return Err(Error::new(
                "plain text contains an unsupported control character",
            ));
        }
        let mut offset = 0;
        let mut document = Self {
            source,
            body_start: 0,
            metadata: Metadata::default(),
            blocks: Vec::new(),
        };
        for line in source.split('\n') {
            let range = offset..offset + line.len();
            let items = if line.is_empty() {
                Vec::new()
            } else {
                vec![Inline::Text(line.to_owned(), Marks::default())]
            };
            document.blocks.push(Block {
                id: None,
                id_range: None,
                range,
                source: line,
                kind: Kind::Paragraph(items),
                style: BlockStyle::default(),
            });
            offset += line.len() + 1;
        }
        Ok(document)
    }

    pub fn source(&self) -> &'a str {
        self.source
    }
}

fn parse_block_style(spec: &str) -> Option<BlockStyle> {
    let mut style = BlockStyle::default();
    for pair in spec.split(';') {
        let Some((k, v)) = pair.split_once('=') else {
            continue;
        };
        let key = k.trim();
        let val = v.trim();
        match key {
            "align" => {
                style.align = match val {
                    "left" => Some(TextAlign::Left),
                    "center" => Some(TextAlign::Center),
                    "right" => Some(TextAlign::Right),
                    "both" | "justify" => Some(TextAlign::Both),
                    _ => None,
                };
            }
            "line" => {
                if let Ok(n) = val.parse::<u32>() {
                    if (120..=2400).contains(&n) {
                        style.line_240 = Some(n);
                    }
                }
            }
            "linept" => {
                if let Ok(pt) = val.parse::<f32>() {
                    let twips = (pt * 20.0).round() as u32;
                    if (120..=4800).contains(&twips) {
                        style.line_exact_twips = Some(twips);
                    }
                }
            }
            "before" => {
                if let Ok(n) = val.parse::<u32>() {
                    if n <= 14400 {
                        style.space_before_twips = Some(n);
                    }
                }
            }
            "after" => {
                if let Ok(n) = val.parse::<u32>() {
                    if n <= 14400 {
                        style.space_after_twips = Some(n);
                    }
                }
            }
            "first" => {
                if let Ok(n) = val.parse::<u32>() {
                    if n <= 7200 {
                        style.first_line_twips = Some(n);
                    }
                }
            }
            "hang" => {
                if let Ok(n) = val.parse::<u32>() {
                    if n <= 7200 {
                        style.hanging_twips = Some(n);
                    }
                }
            }
            "left" => {
                if let Ok(n) = val.parse::<u32>() {
                    if n <= 7200 {
                        style.left_indent_twips = Some(n);
                    }
                }
            }
            "right" => {
                if let Ok(n) = val.parse::<u32>() {
                    if n <= 7200 {
                        style.right_indent_twips = Some(n);
                    }
                }
            }
            "pbg" => {
                if let Some(rgb) = parse_rgb_hex(val) {
                    style.pbg_rgb = Some(rgb);
                }
            }
            "bdr" => {
                for side_spec in val.split(',') {
                    let mut parts = side_spec.split(':');
                    let (Some(side), Some(w_str), Some(c_str)) =
                        (parts.next(), parts.next(), parts.next())
                    else {
                        continue;
                    };
                    let Ok(pt) = w_str.trim().parse::<f32>() else {
                        continue;
                    };
                    let Some(rgb) = parse_rgb_hex(c_str.trim()) else {
                        continue;
                    };
                    let edge = BorderEdge {
                        width_eighth_pt: (pt * 8.0).round().clamp(2.0, 96.0) as u16,
                        color_rgb: rgb,
                    };
                    match side.trim() {
                        "t" => style.borders.top = Some(edge),
                        "b" => style.borders.bottom = Some(edge),
                        "l" => style.borders.left = Some(edge),
                        "r" => style.borders.right = Some(edge),
                        _ => {}
                    }
                }
            }
            _ => {}
        }
    }
    if style.is_empty() {
        None
    } else {
        Some(style)
    }
}

fn parse_rgb_hex(raw: &str) -> Option<u32> {
    let hex = raw.trim().strip_prefix('#').unwrap_or(raw.trim());
    if hex.len() == 6 && hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        u32::from_str_radix(hex, 16).ok()
    } else {
        None
    }
}

struct CellMetaSpec {
    row: usize,
    col: usize,
    col_span: usize,
    row_span: usize,
    bg_rgb: Option<u32>,
}

struct TableMeta {
    cols_pct: Option<Vec<f64>>,
    border_rgb: Option<u32>,
    cells: Vec<CellMetaSpec>,
}

fn parse_table_meta(spec: &str) -> Option<TableMeta> {
    let mut cols_pct: Option<Vec<f64>> = None;
    let mut border_rgb: Option<u32> = None;
    let mut cells = Vec::new();
    for pair in spec.split(';') {
        let Some((k, v)) = pair.split_once('=') else {
            continue;
        };
        match k.trim() {
            "cols" => {
                let nums: Vec<f64> = v
                    .split(',')
                    .filter_map(|s| s.trim().parse::<f64>().ok())
                    .filter(|&n| n > 0.0)
                    .collect();
                if !nums.is_empty() {
                    cols_pct = Some(nums);
                }
            }
            "bdr" => {
                border_rgb = parse_rgb_hex(v);
            }
            "cells" => {
                for entry in v.split('|') {
                    let parts: Vec<&str> = entry.split(':').collect();
                    if parts.len() < 3 {
                        continue;
                    }
                    let Some((r_s, c_s)) = parts[0].split_once(',') else {
                        continue;
                    };
                    let (Ok(row), Ok(col), Ok(col_span), Ok(row_span)) = (
                        r_s.trim().parse::<usize>(),
                        c_s.trim().parse::<usize>(),
                        parts[1].trim().parse::<usize>(),
                        parts[2].trim().parse::<usize>(),
                    ) else {
                        continue;
                    };
                    let bg_rgb = parts.get(3).and_then(|s| parse_rgb_hex(s));
                    cells.push(CellMetaSpec {
                        row,
                        col,
                        col_span: col_span.max(1),
                        row_span,
                        bg_rgb,
                    });
                }
            }
            _ => {}
        }
    }
    if cols_pct.is_none() && border_rgb.is_none() && cells.is_empty() {
        None
    } else {
        Some(TableMeta {
            cols_pct,
            border_rgb,
            cells,
        })
    }
}

fn apply_table_meta(table: &mut Table, meta: &TableMeta, text_width_emu: i64) {
    let col_count = table.alignment.len();
    if let Some(ref pcts) = meta.cols_pct {
        if pcts.len() == col_count {
            let sum: f64 = pcts.iter().sum();
            if sum > 0.0 {
                let mut widths = Vec::with_capacity(col_count);
                let mut acc = 0i64;
                for (i, p) in pcts.iter().enumerate() {
                    let w = if i + 1 == col_count {
                        (text_width_emu - acc).max(63500)
                    } else {
                        (((*p / sum) * text_width_emu as f64).round() as i64).max(63500)
                    };
                    acc += w;
                    widths.push(w);
                }
                table.widths = Some(widths);
            }
        }
    }
    if meta.border_rgb.is_some() {
        table.border_rgb = meta.border_rgb;
    }
    if meta.cells.is_empty() {
        return;
    }
    for spec in &meta.cells {
        if let Some(row) = table.rows.get_mut(spec.row) {
            if let Some(cell) = row.get_mut(spec.col) {
                cell.span = spec.col_span;
                cell.row_span = spec.row_span;
                if spec.bg_rgb.is_some() {
                    cell.bg_rgb = spec.bg_rgb;
                }
            }
        }
    }
    // Collapse trailing placeholder GFM cells swallowed by horizontal colspans so each row sums to col_count
    for row in &mut table.rows {
        let mut collapsed = Vec::with_capacity(row.len());
        let mut c = 0usize;
        while c < row.len() {
            let mut cell = row[c].clone();
            let remaining = col_count.saturating_sub(c);
            cell.span = cell.span.clamp(1, remaining.max(1));
            let skip = cell.span;
            collapsed.push(cell);
            c += skip;
        }
        *row = collapsed;
    }
}

fn markdown_parser(source: &str) -> Parser<'_> {
    let options = Options::ENABLE_TABLES
        | Options::ENABLE_TASKLISTS
        | Options::ENABLE_STRIKETHROUGH
        | Options::ENABLE_FOOTNOTES
        | Options::ENABLE_MATH;
    Parser::new_ext(source, options)
}

struct Groups<'a> {
    parser: std::iter::Peekable<pulldown_cmark::OffsetIter<'a>>,
    offset: usize,
}

impl<'a> Groups<'a> {
    fn new(source: &'a str, offset: usize) -> Self {
        Self {
            parser: markdown_parser(source).into_offset_iter().peekable(),
            offset,
        }
    }

    fn skip_before(&mut self, end: usize) -> usize {
        // A CommonMark group that straddles a directive boundary may contain additional content.
        let mut max_end = end;
        while self
            .parser
            .peek()
            .is_some_and(|(_, range)| range.start + self.offset < end)
        {
            let (range, _) = self.next().expect("peeked group");
            max_end = max_end.max(range.end);
        }
        max_end
    }
}

impl<'a> Iterator for Groups<'a> {
    type Item = (Range<usize>, Vec<Event<'a>>);

    fn next(&mut self) -> Option<Self::Item> {
        let (first, range) = self.parser.next()?;
        let mut depth = usize::from(matches!(first, Event::Start(_)));
        let mut events = vec![first];
        while depth != 0 {
            let (event, _) = self.parser.next().expect("balanced Markdown events");
            match event {
                Event::Start(_) => depth += 1,
                Event::End(_) => depth -= 1,
                _ => {}
            }
            events.push(event);
        }
        Some((range.start + self.offset..range.end + self.offset, events))
    }
}

fn project(events: &[Event<'_>], raw: &str) -> Kind {
    let unsupported = || Kind::Unsupported("Markdown construct has no strict DOCX mapping".into());
    let Some(Event::Start(tag)) = events.first() else {
        return unsupported();
    };
    let inner = &events[1..events.len() - 1];
    if extensions::has_inline_directive(raw) {
        return Kind::Unsupported("inline Can directive has no strict DOCX mapping".into());
    }
    match tag {
        Tag::Paragraph => inlines(inner)
            .map(Kind::Paragraph)
            .unwrap_or_else(unsupported),
        Tag::Heading { level, .. } => inlines(inner)
            .map(|content| Kind::Heading(*level as u8, content))
            .unwrap_or_else(unsupported),
        Tag::Table(align) => table(align, inner)
            .map(Kind::Table)
            .unwrap_or_else(unsupported),
        Tag::List(start) => list(inner)
            .map(|items| Kind::List {
                start: *start,
                items,
            })
            .unwrap_or_else(unsupported),
        _ => unsupported(),
    }
}

fn table(align: &[Alignment], events: &[Event<'_>]) -> Option<Table> {
    let mut rows = Vec::new();
    let mut events = events.iter();
    while let Some(event) = events.next() {
        let row_end = match event {
            Event::Start(Tag::TableHead) => TagEnd::TableHead,
            Event::Start(Tag::TableRow) => TagEnd::TableRow,
            _ => return None,
        };
        let mut row = Vec::new();
        loop {
            match events.next()? {
                Event::End(end) if *end == row_end => break,
                Event::Start(Tag::TableCell) => {
                    let content = events
                        .by_ref()
                        .take_while(|e| **e != Event::End(TagEnd::TableCell))
                        .cloned()
                        .collect::<Vec<_>>();
                    row.push(Cell {
                        content: inlines(&content)?,
                        span: 1,
                        row_span: 1,
                        bg_rgb: None,
                    });
                }
                _ => return None,
            }
        }
        if row.len() != align.len() {
            return None;
        }
        rows.push(row);
    }
    Some(Table {
        id: None,
        alignment: align.to_vec(),
        rows,
        header: true,
        widths: None,
        border_rgb: None,
    })
}

fn list(events: &[Event<'_>]) -> Option<Vec<Vec<Inline>>> {
    let mut items = Vec::new();
    let mut events = events.iter();
    while let Some(Event::Start(Tag::Item)) = events.next() {
        let item: Vec<_> = events
            .by_ref()
            .take_while(|e| **e != Event::End(TagEnd::Item))
            .cloned()
            .collect();
        let inner = if matches!(item.first(), Some(Event::Start(Tag::Paragraph)))
            && matches!(item.last(), Some(Event::End(TagEnd::Paragraph)))
        {
            &item[1..item.len() - 1]
        } else {
            &item
        };
        items.push(inlines(inner)?);
    }
    Some(items)
}

fn inlines(events: &[Event<'_>]) -> Option<Vec<Inline>> {
    let mut style_stack = Vec::new();
    inline_spans(&mut events.iter(), None, [0; 3], &mut style_stack)
}

#[derive(Clone, Default)]
struct InlineStyle {
    underline: bool,
    superscript: bool,
    subscript: bool,
    color_rgb: Option<u32>,
    background_rgb: Option<u32>,
    size_half_pt: Option<u16>,
    font_family: Option<String>,
}

fn parse_hex_rgb(val: &str) -> Option<u32> {
    let hex = val.strip_prefix('#')?;
    if hex.len() == 6 {
        u32::from_str_radix(hex, 16).ok()
    } else {
        None
    }
}

fn parse_span_style(html: &str) -> Option<InlineStyle> {
    let trimmed = html.trim();
    if trimmed.eq_ignore_ascii_case("<u>") {
        return Some(InlineStyle {
            underline: true,
            ..Default::default()
        });
    }
    if trimmed.eq_ignore_ascii_case("<sup>") {
        return Some(InlineStyle {
            superscript: true,
            ..Default::default()
        });
    }
    if trimmed.eq_ignore_ascii_case("<sub>") {
        return Some(InlineStyle {
            subscript: true,
            ..Default::default()
        });
    }
    let inner = trimmed.strip_prefix("<span")?.strip_suffix('>')?.trim();
    let style_pos = inner.find("style=")?;
    let after = inner[style_pos + 6..].trim_start();
    let quote = after.chars().next().filter(|c| *c == '"' || *c == '\'')?;
    let rest = &after[1..];
    let end = rest.find(quote)?;
    let css = &rest[..end];
    let mut out = InlineStyle::default();
    for decl in css.split(';') {
        let Some((k, v)) = decl.split_once(':') else {
            continue;
        };
        let key = k.trim().to_ascii_lowercase();
        let val = v.trim();
        match key.as_str() {
            "color" => {
                if let Some(rgb) = parse_hex_rgb(val) {
                    out.color_rgb = Some(rgb);
                }
            }
            "background-color" | "background" => {
                if let Some(rgb) = parse_hex_rgb(val) {
                    out.background_rgb = Some(rgb);
                }
            }
            "font-size" => {
                if let Some(pt_str) = val.strip_suffix("pt") {
                    if let Ok(pt) = pt_str.trim().parse::<f32>() {
                        if (6.0..=144.0).contains(&pt) {
                            out.size_half_pt = Some((pt * 2.0).round() as u16);
                        }
                    }
                }
            }
            "font-family" => {
                let cleaned = val.trim_matches(['"', '\'', ' ']);
                if !cleaned.is_empty() && cleaned.len() <= 64 {
                    out.font_family = Some(cleaned.to_owned());
                }
            }
            "text-decoration" if val.to_ascii_lowercase().contains("underline") => {
                out.underline = true;
            }
            _ => {}
        }
    }
    Some(out)
}

fn inline_spans<'a>(
    events: &mut std::slice::Iter<'_, Event<'a>>,
    until: Option<TagEnd>,
    mut state: [usize; 3],
    style_stack: &mut Vec<InlineStyle>,
) -> Option<Vec<Inline>> {
    let mut items = Vec::new();
    while let Some(event) = events.next() {
        let mut active_style = InlineStyle::default();
        for s in style_stack.iter() {
            if s.underline {
                active_style.underline = true;
            }
            if s.superscript {
                active_style.superscript = true;
            }
            if s.subscript {
                active_style.subscript = true;
            }
            if s.color_rgb.is_some() {
                active_style.color_rgb = s.color_rgb;
            }
            if s.background_rgb.is_some() {
                active_style.background_rgb = s.background_rgb;
            }
            if s.size_half_pt.is_some() {
                active_style.size_half_pt = s.size_half_pt;
            }
            if s.font_family.is_some() {
                active_style.font_family = s.font_family.clone();
            }
        }
        let marks = Marks {
            bold: state[0] != 0,
            italic: state[1] != 0,
            strike: state[2] != 0,
            underline: active_style.underline,
            superscript: active_style.superscript,
            subscript: active_style.subscript,
            color_rgb: active_style.color_rgb,
            background_rgb: active_style.background_rgb,
            size_half_pt: active_style.size_half_pt,
            font_family: active_style.font_family,
        };
        match event {
            Event::Text(text) => {
                if !text.is_empty() {
                    items.push(Inline::Text(text.to_string(), marks));
                }
            }
            Event::InlineHtml(html) => {
                let t = html.trim();
                if t.eq_ignore_ascii_case("</span>")
                    || t.eq_ignore_ascii_case("</u>")
                    || t.eq_ignore_ascii_case("</sup>")
                    || t.eq_ignore_ascii_case("</sub>")
                {
                    style_stack.pop()?;
                } else if let Some(parsed) = parse_span_style(t) {
                    style_stack.push(parsed);
                } else {
                    return None;
                }
            }
            Event::SoftBreak => items.push(Inline::Text(" ".into(), marks)),
            Event::HardBreak => items.push(Inline::Break),
            Event::Start(Tag::Strong) => state[0] += 1,
            Event::End(TagEnd::Strong) => state[0] -= 1,
            Event::Start(Tag::Emphasis) => state[1] += 1,
            Event::End(TagEnd::Emphasis) => state[1] -= 1,
            Event::Start(Tag::Strikethrough) => state[2] += 1,
            Event::End(TagEnd::Strikethrough) => state[2] -= 1,
            Event::Start(Tag::Link {
                dest_url, title, ..
            }) if until.is_none() => {
                let content = inline_spans(events, Some(TagEnd::Link), state, style_stack)?;
                items.push(Inline::Link {
                    url: dest_url.to_string(),
                    title: title.to_string(),
                    content,
                });
            }
            Event::Start(Tag::Image {
                dest_url, title, ..
            }) if title.is_empty()
                && until.is_none()
                && state == [0; 3]
                && style_stack.is_empty() =>
            {
                let alt = inline_spans(events, Some(TagEnd::Image), state, style_stack)?;
                let mut label = String::new();
                for item in alt {
                    let Inline::Text(text, item_marks) = item else {
                        return None;
                    };
                    if item_marks != Marks::default() {
                        return None;
                    }
                    label.push_str(&text);
                }
                items.push(Inline::Image(Image::inline(dest_url.to_string(), label)));
            }
            Event::End(end) if Some(*end) == until => return Some(items),
            _ => return None,
        }
    }
    until.is_none().then_some(items)
}

pub fn plain(source: &[Inline]) -> Option<String> {
    let mut text = String::new();
    for item in source {
        let Inline::Text(value, item_marks) = item else {
            return None;
        };
        if *item_marks != Marks::default() {
            return None;
        }
        text.push_str(value);
    }
    Some(text)
}

/// Escape punctuation in text reconstructed from XML so Markdown reparses as literal text.
pub fn escape_text(text: &str) -> String {
    let mut escaped = String::new();
    for ch in text.chars() {
        if ch.is_ascii_punctuation() && !matches!(ch, ',' | '?' | ';' | '"' | '\'') {
            escaped.push('\\');
        }
        escaped.push(ch);
    }
    escaped
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preserves_source_and_commonmark_spans() {
        let source = "# 标题\r\n\r\n<!-- can:id=p-1 -->\r\n中文 **A _B_** &amp; C  \r\n下一行\r\n\r\n| H | I |\r\n| :--- | ---: |\r\n| a | ~~b~~ |\r\n";
        let document = Document::parse(source).unwrap();
        assert_eq!(document.source().as_bytes(), source.as_bytes());
        assert_eq!(document.blocks.len(), 3);
        assert_eq!(document.blocks[1].id.as_deref(), Some("p-1"));
        for block in &document.blocks {
            assert_eq!(
                source[block.range.clone()].trim_end_matches(['\r', '\n']),
                block.source
            );
        }
        let Kind::Paragraph(items) = &document.blocks[1].kind else {
            panic!("paragraph")
        };
        assert!(items.contains(&Inline::Text(
            "B".into(),
            Marks {
                bold: true,
                italic: true,
                ..Marks::default()
            }
        )));
        assert!(items.contains(&Inline::Break));
        let Kind::Table(table) = &document.blocks[2].kind else {
            panic!("table")
        };
        assert_eq!(table.alignment, [Alignment::Left, Alignment::Right]);
        assert!(table.header);
        assert!(matches!(
            &table.rows[1][1].content[0],
            Inline::Text(_, Marks { strike: true, .. })
        ));
    }

    #[test]
    fn rejects_invalid_ids_metadata_and_grid() {
        for source in [
            "<!-- can:id=p -->\nA\n\n<!-- can:id=p -->\nB",
            "---\npage: &p {size: A4}\nstyles: *p\n---",
            "---\nstyles:\n  Normal: {based-on: Heading1}\n---",
            "---\npage:\n  size: A4\n  size: Letter\n---",
            "::image[x]{id=\"x\" src=\"assets/x.png\" width=\"-3mm\"}",
            "::image[x]{id=\"x\" id=\"y\" src=\"assets/x.png\"}",
            ":::::table{id=\"t\" columns=\"40%,60%\"}\n::::row\n:::cell{colspan=\"3\"}\nA\n:::\n::::\n:::::",
        ] {
            assert!(Document::parse(source).is_err(), "parsed invalid input: {source}");
        }
    }

    #[test]
    fn retains_unsupported_source_for_strict_diagnostics() {
        for source in [
            "::unknown[中文]{id=\"x\"}",
            "::pagebreak\nUnmarked content",
            "Plain :span[word]{color=\"#000000\"}",
            "- [x] task",
        ] {
            let document = Document::parse(source).unwrap();
            assert!(
                matches!(document.blocks[0].kind, Kind::Unsupported(_)),
                "{source}"
            );
            assert_eq!(document.source(), source);
        }
    }
}
