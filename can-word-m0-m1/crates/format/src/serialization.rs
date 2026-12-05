use crate::{markdown_parser, Document, Error, Kind};
use pulldown_cmark::Event;
use std::{borrow::Cow, ops::Range};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SyntaxKind {
    FrontMatter,
    BlockId,
    Block(usize),
    Whitespace,
    Unclassified,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyntaxSpan {
    pub kind: SyntaxKind,
    pub range: Range<usize>,
}

#[derive(Debug)]
pub struct FormattedMarkdown {
    pub markdown: String,
    pub skipped_rewrites: bool,
}

impl Document<'_> {
    /// A lossless, ordered index of the original bytes. Unclassified gaps include
    /// reference definitions that CommonMark consumes without emitting block events.
    pub fn concrete_syntax(&self) -> Vec<SyntaxSpan> {
        let mut spans = Vec::new();
        if self.body_start != 0 {
            spans.push(SyntaxSpan {
                kind: SyntaxKind::FrontMatter,
                range: 0..self.body_start,
            });
        }
        let mut cursor = self.body_start;
        for (index, block) in self.blocks.iter().enumerate() {
            if let Some(range) = &block.id_range {
                self.push_gap(&mut spans, cursor..range.start);
                spans.push(SyntaxSpan {
                    kind: SyntaxKind::BlockId,
                    range: range.clone(),
                });
                cursor = range.end;
            }
            self.push_gap(&mut spans, cursor..block.range.start);
            spans.push(SyntaxSpan {
                kind: SyntaxKind::Block(index),
                range: block.range.clone(),
            });
            cursor = block.range.end;
        }
        self.push_gap(&mut spans, cursor..self.source.len());
        spans
    }

    /// Explicit formatting of the parsed source. `source()` remains the byte-preserving path.
    pub fn canonical_markdown(&self) -> Result<FormattedMarkdown, Error> {
        let lf = if self.source.contains("\r\n") {
            Cow::Owned(self.source.replace("\r\n", "\n"))
        } else {
            Cow::Borrowed(self.source)
        };
        let parsed_lf;
        let baseline = if lf.as_ref() == self.source {
            self
        } else {
            parsed_lf = Document::parse(&lf)?;
            if !self.same_model(&parsed_lf) {
                return Err(Error::new(
                    "line-ending normalization changes Can Markdown semantics",
                ));
            }
            &parsed_lf
        };

        let mut candidate = String::with_capacity(lf.len());
        for span in baseline.concrete_syntax() {
            let raw = &lf[span.range.clone()];
            match span.kind {
                SyntaxKind::Block(index) => {
                    let block = &baseline.blocks[index];
                    match block.kind {
                        Kind::Heading(level, _) => write_heading(&mut candidate, raw, level),
                        Kind::PageBreak => {
                            candidate.push_str("::pagebreak");
                            candidate.push_str(&raw[raw.trim_end_matches('\n').len()..]);
                        }
                        _ => candidate.push_str(raw),
                    }
                }
                SyntaxKind::Whitespace if raw.bytes().all(|b| b == b'\n') => {
                    let previous_ends_line = lf[..span.range.start].ends_with('\n');
                    let keep = match (span.range.start, span.range.end == lf.len()) {
                        (0, _) => 0,
                        (_, true) => usize::from(!previous_ends_line),
                        _ => 2 - usize::from(previous_ends_line),
                    };
                    candidate.push_str(&raw[..raw.len().min(keep)]);
                }
                _ => candidate.push_str(raw),
            }
        }

        if candidate == lf.as_ref()
            || Document::parse(&candidate).is_ok_and(|reparsed| {
                baseline.same_model(&reparsed)
                    && content_events(&baseline.source[baseline.body_start..])
                        .eq(content_events(&reparsed.source[reparsed.body_start..]))
            })
        {
            return Ok(FormattedMarkdown {
                markdown: candidate,
                skipped_rewrites: false,
            });
        }

        Ok(FormattedMarkdown {
            markdown: lf.into_owned(),
            skipped_rewrites: true,
        })
    }

    fn push_gap(&self, spans: &mut Vec<SyntaxSpan>, range: Range<usize>) {
        if !range.is_empty() {
            let kind = if self.source[range.clone()]
                .bytes()
                .all(|byte| byte.is_ascii_whitespace())
            {
                SyntaxKind::Whitespace
            } else {
                SyntaxKind::Unclassified
            };
            spans.push(SyntaxSpan { kind, range });
        }
    }

    fn same_model(&self, other: &Self) -> bool {
        self.metadata == other.metadata
            && self
                .blocks
                .iter()
                .map(|block| (&block.id, &block.kind))
                .eq(other.blocks.iter().map(|block| (&block.id, &block.kind)))
    }
}

fn content_events(source: &str) -> impl Iterator<Item = Event<'_>> {
    markdown_parser(source).filter(|event| !matches!(event, Event::Text(text) if text.is_empty()))
}

fn write_heading(out: &mut String, raw: &str, level: u8) {
    let body = raw.trim_end_matches('\n');
    let leading = body.trim_start_matches(' ');
    let marker = &"######"[..usize::from(level)];
    let text = if let Some((text, underline)) = leading.split_once('\n') {
        let expected = if level == 1 { '=' } else { '-' };
        let underline = underline.trim_matches([' ', '\t']);
        if level > 2 || underline.is_empty() || !underline.chars().all(|ch| ch == expected) {
            out.push_str(raw);
            return;
        }
        text.trim_matches([' ', '\t'])
    } else if let Some(text) = leading.strip_prefix(marker) {
        let text = text.trim_matches([' ', '\t']);
        let without_hashes = text.trim_end_matches('#');
        if without_hashes.is_empty() || without_hashes.ends_with([' ', '\t']) {
            without_hashes.trim_end_matches([' ', '\t'])
        } else {
            text
        }
    } else {
        out.push_str(raw);
        return;
    };

    out.push_str(marker);
    if !text.is_empty() {
        out.push(' ');
        out.push_str(text);
    }
    out.push_str(&raw[body.len()..]);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn concrete_spans_cover_original_utf8_and_reference_definitions() {
        let source = "---\r\ncan-format: \"0.1\"\r\n---\r\n\r\n<!-- can:id=p-1 -->\r\n[中文][ref]\r\n\r\n[ref]: /source \"标题\"\r\n\r\n::future[内容]{a=\"值\"}\r\n";
        let document = Document::parse(source).unwrap();
        let spans = document.concrete_syntax();
        let mut cursor = 0;
        for span in &spans {
            assert_eq!(span.range.start, cursor);
            assert!(source.get(span.range.clone()).is_some());
            cursor = span.range.end;
        }
        assert_eq!(cursor, source.len());
        assert_eq!(spans[0].kind, SyntaxKind::FrontMatter);
        assert!(spans.iter().any(|span| {
            span.kind == SyntaxKind::BlockId
                && source[span.range.clone()].trim_end_matches(['\r', '\n'])
                    == "<!-- can:id=p-1 -->"
        }));
        assert!(spans.iter().any(|span| {
            span.kind == SyntaxKind::Unclassified
                && source[span.range.clone()].contains("[ref]: /source \"标题\"")
        }));
        assert_eq!(document.source().as_bytes(), source.as_bytes());
    }

    #[test]
    fn stable_serialization_preserves_model_links_and_opaque_syntax() {
        let source = "##   标题 **粗体** ###\r\n\r\n\r\n<!-- can:id=p-1 -->\r\n[中文][r]  \r\n换行\r\n\r\n::pagebreak  \r\n\r\n::future[内容]{a=\"值\"}\r\n\r\n[r]: /doc \"标题\"\r\n";
        let original = Document::parse(source).unwrap();
        let formatted = original.canonical_markdown().unwrap();

        assert!(!formatted.skipped_rewrites);
        assert!(formatted.markdown.starts_with("## 标题 **粗体**\n\n<!--"));
        assert!(!formatted.markdown.contains('\r'));
        assert!(formatted.markdown.contains("[中文][r]  \n换行"));
        assert!(formatted.markdown.contains("::pagebreak\n"));
        assert!(formatted.markdown.contains("::future[内容]{a=\"值\"}\n"));
        assert!(formatted.markdown.contains("[r]: /doc \"标题\"\n"));
        let reparsed = Document::parse(&formatted.markdown).unwrap();
        assert!(original.same_model(&reparsed));
        assert_eq!(
            formatted.markdown,
            reparsed.canonical_markdown().unwrap().markdown
        );
    }

    #[test]
    fn setext_heading_is_canonicalized_without_changing_heading_level() {
        let original = Document::parse("研究标题\n---------\n\n正文").unwrap();
        let formatted = original.canonical_markdown().unwrap();
        assert_eq!(formatted.markdown, "## 研究标题\n\n正文");
        assert!(original.same_model(&Document::parse(&formatted.markdown).unwrap()));
    }

    #[test]
    fn avoids_creating_front_matter_when_removing_leading_blank_lines() {
        let source = "\r\n---\r\npage:\r\n  size: A4\r\n---\r\n\r\n末尾\r\n";
        let original = Document::parse(source).unwrap();
        let formatted = original.canonical_markdown().unwrap();

        assert!(formatted.skipped_rewrites);
        assert_eq!(formatted.markdown, source.replace("\r\n", "\n"));
        let again = Document::parse(&formatted.markdown)
            .unwrap()
            .canonical_markdown()
            .unwrap();
        assert_eq!(again.markdown, formatted.markdown);
    }

    #[test]
    fn commonmark_rules_and_setext_headings_are_not_yaml_mappings() {
        let rules = Document::parse("---\n---\n").unwrap();
        assert_eq!(rules.blocks.len(), 2);
        assert_eq!(rules.canonical_markdown().unwrap().markdown, "---\n---\n");

        let heading = Document::parse("---\n标题\n---\n正文\n---\n").unwrap();
        assert_eq!(heading.blocks.len(), 3);
        assert!(matches!(heading.blocks[1].kind, Kind::Heading(2, _)));
        assert!(matches!(heading.blocks[2].kind, Kind::Heading(2, _)));
        let normalized = heading.canonical_markdown().unwrap();
        assert!(heading.same_model(&Document::parse(&normalized.markdown).unwrap()));
        assert!(Document::parse("---\npage: [bad\n---\n").is_err());
    }

    #[test]
    fn keeps_whitespace_inside_fences_lists_and_markup_comments() {
        let source =
            "##   MD\n\n```text\nfirst  \n\n\nlast\n```\n\n- item\n\n  two\n\n<!-- original  -->\n";
        let formatted = Document::parse(source)
            .unwrap()
            .canonical_markdown()
            .unwrap();
        assert_eq!(formatted.markdown, source.replacen("##   MD", "## MD", 1));
    }
}
