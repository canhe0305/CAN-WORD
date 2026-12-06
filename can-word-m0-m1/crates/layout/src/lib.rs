//! Deterministic A4 pagination and float-exclusion layout engine for Can.word.
use can_format::{Document, Inline, Kind, Page};
use serde::Serialize;

const EMU_PER_PT: f32 = 12_700.0;

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LayoutPlan {
    pub page_width_pt: f32,
    pub page_height_pt: f32,
    pub margin_pt: [f32; 4],
    pub landscape: bool,
    pub page_count: usize,
    pub pages: Vec<PageLayout>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PageLayout {
    pub index: usize,
    pub blocks: Vec<BlockFrame>,
    pub floats: Vec<FloatBox>,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BlockFrame {
    pub block_index: usize,
    pub kind: &'static str,
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub lines: usize,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FloatBox {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

pub fn page_metrics_pt(page: &Page) -> (f32, f32, [f32; 4]) {
    let mut w = page.width as f32 / EMU_PER_PT;
    let mut h = page.height as f32 / EMU_PER_PT;
    if page.landscape && w < h {
        std::mem::swap(&mut w, &mut h);
    }
    let m = [
        page.margin[0] as f32 / EMU_PER_PT,
        page.margin[1] as f32 / EMU_PER_PT,
        page.margin[2] as f32 / EMU_PER_PT,
        page.margin[3] as f32 / EMU_PER_PT,
    ];
    (w, h, m)
}

pub fn layout_document(document: &Document<'_>) -> LayoutPlan {
    let (page_w, page_h, margin) = page_metrics_pt(&document.metadata.page);
    let content_x = margin[3];
    let content_y = margin[0];
    let content_w = (page_w - margin[1] - margin[3]).max(120.0);
    let content_h = (page_h - margin[0] - margin[2]).max(120.0);

    let mut pages = vec![PageLayout {
        index: 0,
        blocks: Vec::new(),
        floats: Vec::new(),
    }];
    let mut cursor_y: f32 = 0.0;
    let mut active_float: Option<FloatBox> = None;

    for (block_index, block) in document.blocks.iter().enumerate() {
        if matches!(block.kind, Kind::PageBreak) {
            pages.push(PageLayout {
                index: pages.len(),
                blocks: Vec::new(),
                floats: Vec::new(),
            });
            cursor_y = 0.0;
            active_float = None;
            continue;
        }

        if let Kind::Float(img) = &block.kind {
            let fw = img
                .width
                .map(|v| (v as f32 / EMU_PER_PT).min(content_w * 0.6))
                .unwrap_or(content_w * 0.42);
            let fh = img
                .height
                .map(|v| (v as f32 / EMU_PER_PT).min(content_h * 0.5))
                .unwrap_or(fw * 0.68);
            if cursor_y + fh > content_h && cursor_y > 0.0 {
                pages.push(PageLayout {
                    index: pages.len(),
                    blocks: Vec::new(),
                    floats: Vec::new(),
                });
                cursor_y = 0.0;
            }
            let fbox = FloatBox {
                x: content_x + content_w - fw,
                y: content_y + cursor_y,
                width: fw,
                height: fh,
            };
            pages.last_mut().unwrap().floats.push(fbox.clone());
            active_float = Some(fbox);
            continue;
        }

        // Narrow available width if an active float exclusion zone overlaps current y
        let avail_w = match &active_float {
            Some(f) if content_y + cursor_y < f.y + f.height => {
                (content_w - f.width - 12.0).max(100.0)
            }
            _ => {
                active_float = None;
                content_w
            }
        };

        let (kind_tag, height, lines, spacing_after) = measure_block(&block.kind, avail_w);
        if cursor_y + height > content_h && cursor_y > 0.0 {
            pages.push(PageLayout {
                index: pages.len(),
                blocks: Vec::new(),
                floats: Vec::new(),
            });
            cursor_y = 0.0;
            active_float = None;
        }

        pages.last_mut().unwrap().blocks.push(BlockFrame {
            block_index,
            kind: kind_tag,
            x: content_x,
            y: content_y + cursor_y,
            width: avail_w,
            height,
            lines,
        });
        cursor_y += height + spacing_after;
    }

    let page_count = pages.len();
    LayoutPlan {
        page_width_pt: page_w,
        page_height_pt: page_h,
        margin_pt: margin,
        landscape: document.metadata.page.landscape,
        page_count,
        pages,
    }
}

fn measure_block(kind: &Kind, avail_w: f32) -> (&'static str, f32, usize, f32) {
    match kind {
        Kind::Heading(level, inlines) => {
            let pt: f32 = match level {
                1 => 24.0,
                2 => 19.0,
                3 => 16.0,
                _ => 14.0,
            };
            let lines = estimate_lines(inlines, pt, avail_w);
            ("heading", lines as f32 * pt * 1.32, lines, 8.0)
        }
        Kind::Paragraph(inlines) => {
            let has_inline_img = inlines.iter().any(|i| matches!(i, Inline::Image(_)));
            let base_pt = max_font_pt(inlines, 12.0);
            let lines = estimate_lines(inlines, base_pt, avail_w);
            let h = lines as f32 * base_pt * 1.42 + if has_inline_img { 180.0 } else { 0.0 };
            ("paragraph", h, lines, 6.0)
        }
        Kind::List { items, .. } => {
            let mut total_lines = 0;
            for item in items {
                total_lines += estimate_lines(item, 12.0, (avail_w - 20.0).max(80.0));
            }
            let lines = total_lines.max(1);
            ("list", lines as f32 * 12.0 * 1.42, lines, 6.0)
        }
        Kind::Table(table) => {
            let rows = table.rows.len().max(1);
            ("table", rows as f32 * 24.0 + 8.0, rows, 8.0)
        }
        Kind::PageBreak => ("pageBreak", 0.0, 0, 0.0),
        Kind::Float(_) => ("float", 0.0, 0, 0.0),
        Kind::Opaque(_) => ("opaque", 24.0, 1, 6.0),
        Kind::Unsupported(_) => ("unsupported", 24.0, 1, 6.0),
    }
}

fn max_font_pt(inlines: &[Inline], default_pt: f32) -> f32 {
    let mut best = default_pt;
    for item in inlines {
        if let Inline::Text(_, marks) = item {
            if let Some(half) = marks.size_half_pt {
                best = best.max(half as f32 / 2.0);
            }
        }
    }
    best
}

fn estimate_lines(inlines: &[Inline], font_pt: f32, avail_w: f32) -> usize {
    let mut width: f32 = 0.0;
    let mut hard_breaks = 0usize;
    for item in inlines {
        match item {
            Inline::Text(text, _) => {
                for ch in text.chars() {
                    width += if ch.is_ascii() {
                        font_pt * 0.54
                    } else {
                        font_pt * 1.02
                    };
                }
            }
            Inline::Link { content, .. } => {
                return estimate_lines(content, font_pt, avail_w);
            }
            Inline::Break => hard_breaks += 1,
            Inline::Image(_) => width += avail_w,
        }
    }
    let wrapped = (width / avail_w.max(40.0)).ceil() as usize;
    wrapped.max(1) + hard_breaks
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn defaults_to_a4_and_paginates_explicit_breaks_and_overflow() {
        let mut src = String::from("# 第一页标题\n\n");
        for i in 0..80 {
            src.push_str(&format!(
                "这是第 {i} 段测试正文，用于验证 Rust A4 分页引擎的自动换页计算。\n\n"
            ));
        }
        src.push_str("::pagebreak\n\n最后一页。\n");
        let doc = Document::parse(&src).unwrap();
        let plan = layout_document(&doc);
        assert!((plan.page_width_pt - 595.2756).abs() < 0.2);
        assert!((plan.page_height_pt - 841.8898).abs() < 0.2);
        assert!(
            plan.page_count >= 3,
            "expected >=3 A4 pages, got {}",
            plan.page_count
        );
        assert_eq!(plan, layout_document(&doc));
    }
}
