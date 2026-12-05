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

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Marks {
    pub bold: bool,
    pub italic: bool,
    pub strike: bool,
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
}

#[derive(Clone, Debug, PartialEq)]
pub struct Cell {
    pub content: Vec<Inline>,
    pub span: usize,
}

#[derive(Debug)]
pub struct Block<'a> {
    pub id: Option<String>,
    id_range: Option<Range<usize>>,
    pub range: Range<usize>,
    pub source: &'a str,
    pub kind: Kind,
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
        let mut ids = BTreeSet::new();
        let mut groups = Groups::new(&source[offset..], offset);
        while let Some((range, events)) = groups.next() {
            let raw = source[range.clone()].trim_end_matches(['\r', '\n']);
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
            let kind = match kind {
                Kind::Opaque(ref reference) if id.as_deref() != Some(reference) => {
                    return Err(Error::new("opaque reference must match its block ID").at(range));
                }
                kind => kind,
            };
            document.blocks.push(Block {
                id,
                id_range,
                range,
                source: raw,
                kind,
            });
        }
        if pending.is_some() {
            return Err(Error::new("dangling block ID"));
        }
        Ok(document)
    }

    pub fn source(&self) -> &'a str {
        self.source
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
    inline_spans(&mut events.iter(), None, [0; 3])
}

fn inline_spans<'a>(
    events: &mut std::slice::Iter<'_, Event<'a>>,
    until: Option<TagEnd>,
    mut state: [usize; 3],
) -> Option<Vec<Inline>> {
    let mut items = Vec::new();
    while let Some(event) = events.next() {
        let marks = Marks {
            bold: state[0] != 0,
            italic: state[1] != 0,
            strike: state[2] != 0,
        };
        match event {
            Event::Text(text) => {
                if !text.is_empty() {
                    items.push(Inline::Text(text.to_string(), marks));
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
                let content = inline_spans(events, Some(TagEnd::Link), state)?;
                items.push(Inline::Link {
                    url: dest_url.to_string(),
                    title: title.to_string(),
                    content,
                });
            }
            Event::Start(Tag::Image {
                dest_url, title, ..
            }) if title.is_empty() && until.is_none() && state == [0; 3] => {
                let alt = inline_spans(events, Some(TagEnd::Image), state)?;
                let mut label = String::new();
                for item in alt {
                    let Inline::Text(
                        text,
                        Marks {
                            bold: false,
                            italic: false,
                            strike: false,
                        },
                    ) = item
                    else {
                        return None;
                    };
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
        let Inline::Text(
            value,
            Marks {
                bold: false,
                italic: false,
                strike: false,
            },
        ) = item
        else {
            return None;
        };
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
                strike: false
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
