//! Full-fidelity Word (.docx) to Can.word rich Markdown converter for real-world Office/WPS/Docs files.
//! Resolves the full Word style cascade (`docDefaults` -> `Normal` -> `basedOn` chain -> `pPr` -> `rPr`),
//! preserving exact CJK/Western fonts, font sizes, line heights (auto/exact/atLeast), first-line & left/right
//! indents (both twips and `firstLineChars`), paragraph spacing, alignment, empty spacing lines, headers,
//! footnotes, tables, images, and page geometry.

use crate::{
    opc::{body, xml, Package},
    Result, A, R, W, WP,
};
use roxmltree::Node;
use std::{
    collections::{BTreeMap, HashMap},
    fmt::Write as _,
};

const V: &str = "urn:schemas-microsoft-com:vml";
const W14: &str = "http://schemas.microsoft.com/office/word/2010/wordml";
const M: &str = "http://schemas.openxmlformats.org/officeDocument/2006/math";
const MC: &str = "http://schemas.openxmlformats.org/markup-compatibility/2006";

#[derive(Debug, Default)]
pub struct RichImport {
    pub markdown: String,
    pub assets: BTreeMap<String, Vec<u8>>,
    pub page_width_pt: Option<f32>,
    pub page_height_pt: Option<f32>,
    pub margin_left_pt: Option<f32>,
    pub margin_right_pt: Option<f32>,
    pub margin_top_pt: Option<f32>,
    pub margin_bottom_pt: Option<f32>,
    pub landscape: bool,
    pub default_font_family: Option<String>,
    pub default_font_size_pt: Option<f32>,
    pub header_text: Option<String>,
    pub footer_text: Option<String>,
    pub different_first_page: bool,
    pub doc_grid_line_pitch_pt: Option<f32>,
}

#[derive(Clone, Debug, Default, PartialEq)]
struct ResolvedRunProps {
    bold: Option<bool>,
    italic: Option<bool>,
    strike: Option<bool>,
    underline: Option<bool>,
    vert_align: Option<String>,
    color_hex: Option<String>,
    color_explicit: bool,
    bg_hex: Option<String>,
    font_family: Option<String>,
    size_pt: Option<f32>,
}

#[derive(Clone, Debug)]
struct ThemeColors {
    slots: HashMap<String, (u8, u8, u8)>,
    /// Word `settings.xml` `<w:clrSchemeMapping>` remap (e.g. `bg1` -> `lt1`, `tx1` -> `dk1`).
    mapping: HashMap<String, String>,
}

impl Default for ThemeColors {
    fn default() -> Self {
        let mut slots = HashMap::new();
        // Standard Office 2013+ theme fallback palette
        slots.insert("dk1".into(), (0x00, 0x00, 0x00));
        slots.insert("lt1".into(), (0xFF, 0xFF, 0xFF));
        slots.insert("dk2".into(), (0x44, 0x54, 0x6A));
        slots.insert("lt2".into(), (0xE7, 0xE6, 0xE6));
        slots.insert("accent1".into(), (0x44, 0x72, 0xC4));
        slots.insert("accent2".into(), (0xED, 0x7D, 0x31));
        slots.insert("accent3".into(), (0xA5, 0xA5, 0xA5));
        slots.insert("accent4".into(), (0xFF, 0xC0, 0x00));
        slots.insert("accent5".into(), (0x5B, 0x9B, 0xD5));
        slots.insert("accent6".into(), (0x70, 0xAD, 0x47));
        slots.insert("hlink".into(), (0x05, 0x63, 0xC1));
        slots.insert("folHlink".into(), (0x95, 0x4F, 0x72));
        Self {
            slots,
            mapping: HashMap::new(),
        }
    }
}

impl ThemeColors {
    fn parse(package: &Package) -> Self {
        let mut out = Self::default();
        // Locate theme XML (typically `word/theme/theme1.xml`)
        let theme_bytes = package.parts.get("word/theme/theme1.xml").or_else(|| {
            package
                .parts
                .iter()
                .find(|(k, _)| k.starts_with("word/theme/theme") && k.ends_with(".xml"))
                .map(|(_, v)| v)
        });
        if let Some(bytes) = theme_bytes {
            if let Ok(doc) = xml(bytes) {
                if let Some(scheme) = doc
                    .descendants()
                    .find(|n| n.is_element() && n.has_tag_name((A, "clrScheme")))
                {
                    for slot in scheme.children().filter(Node::is_element) {
                        let name = slot.tag_name().name();
                        let hex = slot.children().filter(Node::is_element).find_map(|c| {
                            if c.has_tag_name((A, "srgbClr")) {
                                c.attribute("val")
                            } else if c.has_tag_name((A, "sysClr")) {
                                c.attribute("lastClr").or_else(|| match c.attribute("val") {
                                    Some("windowText") => Some("000000"),
                                    Some("window") => Some("FFFFFF"),
                                    _ => None,
                                })
                            } else {
                                None
                            }
                        });
                        if let Some(rgb) = hex.and_then(parse_hex_rgb) {
                            out.slots.insert(name.to_owned(), rgb);
                        }
                    }
                }
            }
        }
        // Parse optional `<w:clrSchemeMapping>` from `word/settings.xml`
        if let Some(bytes) = package.parts.get("word/settings.xml") {
            if let Ok(doc) = xml(bytes) {
                if let Some(map_node) = doc
                    .descendants()
                    .find(|n| n.is_element() && n.has_tag_name((W, "clrSchemeMapping")))
                {
                    for attr in map_node.attributes() {
                        let target = match attr.value() {
                            "light1" => "lt1",
                            "dark1" => "dk1",
                            "light2" => "lt2",
                            "dark2" => "dk2",
                            "hyperlink" => "hlink",
                            "followedHyperlink" => "folHlink",
                            other => other,
                        };
                        out.mapping
                            .insert(attr.name().to_owned(), target.to_owned());
                    }
                }
            }
        }
        out
    }

    fn slot_rgb(&self, word_theme_name: &str) -> Option<(u8, u8, u8)> {
        let mapped_key = match word_theme_name {
            "background1" | "bg1" => self.mapping.get("bg1").map(String::as_str).unwrap_or("lt1"),
            "text1" | "tx1" => self.mapping.get("tx1").map(String::as_str).unwrap_or("dk1"),
            "background2" | "bg2" => self.mapping.get("bg2").map(String::as_str).unwrap_or("lt2"),
            "text2" | "tx2" => self.mapping.get("tx2").map(String::as_str).unwrap_or("dk2"),
            "dark1" | "dk1" => "dk1",
            "light1" | "lt1" => "lt1",
            "dark2" | "dk2" => "dk2",
            "light2" | "lt2" => "lt2",
            "hyperlink" | "hlink" => self
                .mapping
                .get("hyperlink")
                .map(String::as_str)
                .unwrap_or("hlink"),
            "followedHyperlink" | "folHlink" => self
                .mapping
                .get("followedHyperlink")
                .map(String::as_str)
                .unwrap_or("folHlink"),
            other => self.mapping.get(other).map(String::as_str).unwrap_or(other),
        };
        self.slots.get(mapped_key).copied()
    }

    fn resolve_word_theme(
        &self,
        theme_name: &str,
        tint_hex: Option<&str>,
        shade_hex: Option<&str>,
    ) -> Option<String> {
        let base = self.slot_rgb(theme_name)?;
        let tint = tint_hex.and_then(|s| u8::from_str_radix(s, 16).ok());
        let shade = shade_hex.and_then(|s| u8::from_str_radix(s, 16).ok());
        let rgb = apply_theme_tint_shade(base, tint, shade);
        Some(format_rgb_hex(rgb))
    }
}

#[derive(Clone, Debug, Default)]
struct ThemeFonts {
    major_east_asia: Option<String>,
    minor_east_asia: Option<String>,
    major_latin: Option<String>,
    minor_latin: Option<String>,
}

impl ThemeFonts {
    fn parse(package: &Package) -> Self {
        let mut out = Self::default();
        let Some(bytes) = package.parts.get("word/theme/theme1.xml") else {
            return out;
        };
        let Ok(doc) = xml(bytes) else { return out };
        for node in doc.descendants().filter(Node::is_element) {
            if node.has_tag_name((A, "majorFont")) {
                for c in node.children().filter(Node::is_element) {
                    if c.has_tag_name((A, "latin")) {
                        out.major_latin = c
                            .attribute("typeface")
                            .filter(|s| !s.is_empty())
                            .map(ToOwned::to_owned);
                    } else if c.has_tag_name((A, "font")) && c.attribute("script") == Some("Hans") {
                        out.major_east_asia = c
                            .attribute("typeface")
                            .filter(|s| !s.is_empty())
                            .map(ToOwned::to_owned);
                    }
                }
            } else if node.has_tag_name((A, "minorFont")) {
                for c in node.children().filter(Node::is_element) {
                    if c.has_tag_name((A, "latin")) {
                        out.minor_latin = c
                            .attribute("typeface")
                            .filter(|s| !s.is_empty())
                            .map(ToOwned::to_owned);
                    } else if c.has_tag_name((A, "font")) && c.attribute("script") == Some("Hans") {
                        out.minor_east_asia = c
                            .attribute("typeface")
                            .filter(|s| !s.is_empty())
                            .map(ToOwned::to_owned);
                    }
                }
            }
        }
        out
    }

    fn resolve(&self, theme_attr: &str) -> Option<&str> {
        match theme_attr {
            "majorEastAsia" => self.major_east_asia.as_deref(),
            "minorEastAsia" => self.minor_east_asia.as_deref(),
            "majorHAnsi" | "majorAscii" => self.major_latin.as_deref(),
            "minorHAnsi" | "minorAscii" => self.minor_latin.as_deref(),
            _ => None,
        }
    }
}

/// Coalesces adjacent Word `<w:r>` runs with identical resolved formatting into one clean Markdown span.
#[derive(Default)]
struct RunBuffer {
    segments: Vec<RunSegment>,
}

enum RunSegment {
    Styled(ResolvedRunProps, String),
    Raw(String),
}

impl RunBuffer {
    fn push_styled(&mut self, props: ResolvedRunProps, text: &str) {
        if text.is_empty() {
            return;
        }
        if let Some(RunSegment::Styled(prev_props, prev_text)) = self.segments.last_mut() {
            if *prev_props == props {
                prev_text.push_str(text);
                return;
            }
        }
        self.segments
            .push(RunSegment::Styled(props, text.to_owned()));
    }

    fn push_raw(&mut self, raw: String) {
        if !raw.is_empty() {
            self.segments.push(RunSegment::Raw(raw));
        }
    }

    fn max_font_pt(&self) -> f32 {
        self.segments
            .iter()
            .filter_map(|seg| match seg {
                RunSegment::Styled(props, _) => props.size_pt,
                RunSegment::Raw(_) => None,
            })
            .fold(0.0_f32, f32::max)
    }

    fn has_any_bg(&self) -> bool {
        self.segments.iter().any(|seg| match seg {
            RunSegment::Styled(props, _) => props
                .bg_hex
                .as_deref()
                .is_some_and(|bg| !bg.eq_ignore_ascii_case("NONE")),
            RunSegment::Raw(_) => false,
        })
    }

    fn render_with_para_bg(self, para_bg: Option<&str>) -> String {
        let mut out = String::new();
        for seg in self.segments {
            match seg {
                RunSegment::Raw(raw) => out.push_str(&raw),
                RunSegment::Styled(eff, run_text) => {
                    format_styled_run(&eff, para_bg, &run_text, &mut out);
                }
            }
        }
        out
    }

    fn render(self) -> String {
        self.render_with_para_bg(None)
    }
}

impl ResolvedRunProps {
    fn merge_from(&mut self, child: &Self) {
        if child.bold.is_some() {
            self.bold = child.bold;
        }
        if child.italic.is_some() {
            self.italic = child.italic;
        }
        if child.strike.is_some() {
            self.strike = child.strike;
        }
        if child.underline.is_some() {
            self.underline = child.underline;
        }
        if child.vert_align.is_some() {
            self.vert_align = child.vert_align.clone();
        }
        if child.color_hex.is_some() {
            self.color_hex = child.color_hex.clone();
            self.color_explicit = child.color_explicit;
        }
        if child.bg_hex.is_some() {
            self.bg_hex = child.bg_hex.clone();
        }
        if child.font_family.is_some() {
            self.font_family = child.font_family.clone();
        }
        if child.size_pt.is_some() {
            self.size_pt = child.size_pt;
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
struct ResolvedBorderEdge {
    width_pt: f32,
    color_hex: String,
}

#[derive(Clone, Debug, Default, PartialEq)]
struct ResolvedParaBorders {
    top: Option<ResolvedBorderEdge>,
    bottom: Option<ResolvedBorderEdge>,
    left: Option<ResolvedBorderEdge>,
    right: Option<ResolvedBorderEdge>,
}

impl ResolvedParaBorders {
    fn is_empty(&self) -> bool {
        self.top.is_none() && self.bottom.is_none() && self.left.is_none() && self.right.is_none()
    }

    fn merge_from(&mut self, child: &Self) {
        if child.top.is_some() {
            self.top = child.top.clone();
        }
        if child.bottom.is_some() {
            self.bottom = child.bottom.clone();
        }
        if child.left.is_some() {
            self.left = child.left.clone();
        }
        if child.right.is_some() {
            self.right = child.right.clone();
        }
    }
}

#[derive(Clone, Debug, Default)]
struct ResolvedParaProps {
    align: Option<String>,
    line_240: Option<u32>,
    line_exact_twips: Option<u32>,
    before_twips: Option<u32>,
    after_twips: Option<u32>,
    first_line_twips: Option<u32>,
    first_line_chars: Option<u32>,
    hanging_twips: Option<u32>,
    hanging_chars: Option<u32>,
    left_twips: Option<u32>,
    right_twips: Option<u32>,
    bg_hex: Option<String>,
    outline_lvl: Option<u8>,
    borders: ResolvedParaBorders,
}

impl ResolvedParaProps {
    fn merge_from(&mut self, child: &Self) {
        if child.align.is_some() {
            self.align = child.align.clone();
        }
        if child.line_240.is_some() || child.line_exact_twips.is_some() {
            self.line_240 = child.line_240;
            self.line_exact_twips = child.line_exact_twips;
        }
        if child.before_twips.is_some() {
            self.before_twips = child.before_twips;
        }
        if child.after_twips.is_some() {
            self.after_twips = child.after_twips;
        }
        if child.first_line_twips.is_some() || child.first_line_chars.is_some() {
            self.first_line_twips = child.first_line_twips;
            self.first_line_chars = child.first_line_chars;
            self.hanging_twips = None;
            self.hanging_chars = None;
        }
        if child.hanging_twips.is_some() || child.hanging_chars.is_some() {
            self.hanging_twips = child.hanging_twips;
            self.hanging_chars = child.hanging_chars;
            self.first_line_twips = None;
            self.first_line_chars = None;
        }
        if child.left_twips.is_some() {
            self.left_twips = child.left_twips;
        }
        if child.right_twips.is_some() {
            self.right_twips = child.right_twips;
        }
        if child.bg_hex.is_some() {
            self.bg_hex = child.bg_hex.clone();
        }
        if child.outline_lvl.is_some() {
            self.outline_lvl = child.outline_lvl;
        }
        self.borders.merge_from(&child.borders);
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ParagraphRole {
    Normal,
    Heading(u8),
    Quote,
}

#[derive(Clone)]
struct RawStyleDef {
    name: String,
    based_on: Option<String>,
    is_default: bool,
    ppr: ResolvedParaProps,
    rpr: ResolvedRunProps,
}

struct StyleSheet {
    theme_fonts: ThemeFonts,
    theme_colors: ThemeColors,
    doc_default_ppr: ResolvedParaProps,
    doc_default_rpr: ResolvedRunProps,
    default_para_style_id: Option<String>,
    styles: HashMap<String, RawStyleDef>,
}

impl StyleSheet {
    fn parse(package: &Package) -> Self {
        let theme_fonts = ThemeFonts::parse(package);
        let theme_colors = ThemeColors::parse(package);
        let mut sheet = Self {
            theme_fonts,
            theme_colors,
            doc_default_ppr: ResolvedParaProps::default(),
            doc_default_rpr: ResolvedRunProps::default(),
            default_para_style_id: None,
            styles: HashMap::new(),
        };
        let Some(bytes) = package.parts.get("word/styles.xml") else {
            return sheet;
        };
        let Ok(doc) = xml(bytes) else {
            return sheet;
        };
        let root = doc.root_element();

        // 1. Parse <w:docDefaults>
        if let Some(defaults) = root
            .children()
            .find(|n| n.is_element() && n.has_tag_name((W, "docDefaults")))
        {
            if let Some(rpr_def) = defaults
                .children()
                .find(|n| n.is_element() && n.has_tag_name((W, "rPrDefault")))
                .and_then(|d| {
                    d.children()
                        .find(|n| n.is_element() && n.has_tag_name((W, "rPr")))
                })
            {
                sheet.doc_default_rpr =
                    parse_rpr(rpr_def, &sheet.theme_fonts, &sheet.theme_colors, false);
            }
            if let Some(ppr_def) = defaults
                .children()
                .find(|n| n.is_element() && n.has_tag_name((W, "pPrDefault")))
                .and_then(|d| {
                    d.children()
                        .find(|n| n.is_element() && n.has_tag_name((W, "pPr")))
                })
            {
                sheet.doc_default_ppr = parse_ppr(ppr_def, &sheet.theme_colors);
            }
        }

        // 2. Parse all <w:style> definitions
        for style in root
            .children()
            .filter(|n| n.is_element() && n.has_tag_name((W, "style")))
        {
            let Some(id) = style.attribute((W, "styleId")) else {
                continue;
            };
            let is_para = style.attribute((W, "type")) == Some("paragraph");
            let is_char = style.attribute((W, "type")) == Some("character");
            let is_default = matches!(style.attribute((W, "default")), Some("1" | "true"));
            let name = style
                .children()
                .find(|n| n.is_element() && n.has_tag_name((W, "name")))
                .and_then(|n| n.attribute((W, "val")))
                .unwrap_or("")
                .to_owned();
            let based_on = style
                .children()
                .find(|n| n.is_element() && n.has_tag_name((W, "basedOn")))
                .and_then(|n| n.attribute((W, "val")))
                .map(ToOwned::to_owned);
            let ppr = style
                .children()
                .find(|n| n.is_element() && n.has_tag_name((W, "pPr")))
                .map(|p| parse_ppr(p, &sheet.theme_colors))
                .unwrap_or_default();
            let rpr = style
                .children()
                .find(|n| n.is_element() && n.has_tag_name((W, "rPr")))
                .map(|r| parse_rpr(r, &sheet.theme_fonts, &sheet.theme_colors, is_char))
                .unwrap_or_default();
            if is_para && is_default && sheet.default_para_style_id.is_none() {
                sheet.default_para_style_id = Some(id.to_owned());
            }
            sheet.styles.insert(
                id.to_owned(),
                RawStyleDef {
                    name,
                    based_on,
                    is_default,
                    ppr,
                    rpr,
                },
            );
        }
        sheet
    }

    fn resolve_chain(
        &self,
        style_id: Option<&str>,
    ) -> (ResolvedParaProps, ResolvedRunProps, ParagraphRole) {
        let mut ppr = self.doc_default_ppr.clone();
        let mut rpr = self.doc_default_rpr.clone();

        // Collect inheritance chain from root ancestor -> target style
        let effective_id = style_id.or(self.default_para_style_id.as_deref());
        let mut chain: Vec<&RawStyleDef> = Vec::new();
        let mut cursor = effective_id;
        let mut depth = 0;
        while let Some(id) = cursor {
            if depth >= 16 {
                break;
            }
            depth += 1;
            let Some(def) = self.styles.get(id) else {
                break;
            };
            chain.push(def);
            cursor = def.based_on.as_deref();
        }
        // If the chain didn't include the default Normal style and style_id was explicitly given,
        // apply default paragraph style underneath unless it's already in chain.
        if let Some(def_id) = self.default_para_style_id.as_deref() {
            if !chain.iter().any(|s| s.is_default) {
                if let Some(def_style) = self.styles.get(def_id) {
                    ppr.merge_from(&def_style.ppr);
                    rpr.merge_from(&def_style.rpr);
                }
            }
        }
        for def in chain.iter().rev() {
            ppr.merge_from(&def.ppr);
            rpr.merge_from(&def.rpr);
        }

        // Determine semantic role (Heading / Quote / Normal)
        let role = if let Some(lvl) = ppr.outline_lvl.filter(|&l| l < 6) {
            ParagraphRole::Heading(lvl + 1)
        } else if let Some(top) = chain.first() {
            if let Some(lvl) = heading_level_from_label(&top.name)
                .or_else(|| style_id.and_then(heading_level_from_label))
            {
                ParagraphRole::Heading(lvl)
            } else if is_quote_label(&top.name) || style_id.is_some_and(is_quote_label) {
                ParagraphRole::Quote
            } else {
                ParagraphRole::Normal
            }
        } else if let Some(lvl) = style_id.and_then(heading_level_from_label) {
            ParagraphRole::Heading(lvl)
        } else {
            ParagraphRole::Normal
        };

        (ppr, rpr, role)
    }

    fn resolve_char_style(&self, style_id: &str) -> ResolvedRunProps {
        let mut rpr = ResolvedRunProps::default();
        let mut chain: Vec<&RawStyleDef> = Vec::new();
        let mut cursor = Some(style_id);
        let mut depth = 0;
        while let Some(id) = cursor {
            if depth >= 16 {
                break;
            }
            depth += 1;
            let Some(def) = self.styles.get(id) else {
                break;
            };
            chain.push(def);
            cursor = def.based_on.as_deref();
        }
        for def in chain.iter().rev() {
            rpr.merge_from(&def.rpr);
        }
        rpr
    }
}

impl Package {
    /// Convert any valid Word `.docx` package into full-fidelity Can.word Markdown + media + layout metrics.
    pub fn import_to_can_markdown(&self) -> Result<RichImport> {
        let doc_xml = xml(&self.parts[&self.main])?;
        let doc_body = body(&doc_xml)?;

        let sheet = StyleSheet::parse(self);
        let num_is_ordered = parse_numbering_kinds(self);
        let footnotes = parse_footnotes(self);

        let mut out = RichImport::default();
        parse_section_page_metrics(doc_body, &mut out);
        out.header_text = extract_header_text(self);
        out.footer_text = extract_footer_text(self);

        let (_, base_rpr, _) = sheet.resolve_chain(None);
        out.default_font_family = base_rpr.font_family.clone();
        out.default_font_size_pt = base_rpr.size_pt;

        let mut list_counters: HashMap<String, u64> = HashMap::new();
        let mut image_counter: usize = 0;
        let mut blocks: Vec<String> = Vec::new();
        let mut used_footnote_ids: Vec<String> = Vec::new();

        for node in doc_body.children().filter(Node::is_element) {
            if node.has_tag_name((W, "p")) {
                extract_paragraph(
                    self,
                    node,
                    &sheet,
                    &num_is_ordered,
                    &mut list_counters,
                    &mut image_counter,
                    &mut out.assets,
                    &mut blocks,
                    &mut used_footnote_ids,
                );
            } else if node.has_tag_name((W, "tbl")) {
                list_counters.clear();
                if let Some(tbl_md) =
                    extract_table(self, node, &sheet, &mut image_counter, &mut out.assets)
                {
                    blocks.push(tbl_md);
                }
            } else if node.has_tag_name((W, "sdt")) {
                // Top-level structured document tag (e.g. cover page / TOC): unwrap its paragraphs
                if let Some(content) = node
                    .children()
                    .find(|n| n.is_element() && n.has_tag_name((W, "sdtContent")))
                {
                    for child in content.children().filter(Node::is_element) {
                        if child.has_tag_name((W, "p")) {
                            extract_paragraph(
                                self,
                                child,
                                &sheet,
                                &num_is_ordered,
                                &mut list_counters,
                                &mut image_counter,
                                &mut out.assets,
                                &mut blocks,
                                &mut used_footnote_ids,
                            );
                        }
                    }
                }
            }
        }

        // Append collected footnotes neatly at the end if any were referenced
        if !used_footnote_ids.is_empty() {
            let mut fn_lines = Vec::new();
            for fid in &used_footnote_ids {
                if let Some(text) = footnotes.get(fid) {
                    if !text.trim().is_empty() {
                        fn_lines.push(format!("[^{fid}]: {}", text.trim()));
                    }
                }
            }
            if !fn_lines.is_empty() {
                blocks.push("---".to_owned());
                blocks.extend(fn_lines);
            }
        }

        // Join blocks with a single newline so the editor never inserts phantom blank lines
        // between paragraphs, around page breaks, or around tables.
        out.markdown = blocks.join("\n");
        if !out.markdown.is_empty() && !out.markdown.ends_with('\n') {
            out.markdown.push('\n');
        }
        Ok(out)
    }
}

fn parse_section_page_metrics(body_node: Node<'_, '_>, out: &mut RichImport) {
    let Some(sect) = body_node
        .children()
        .filter(Node::is_element)
        .find(|n| n.has_tag_name((W, "sectPr")))
    else {
        return;
    };
    if let Some(pg_sz) = sect
        .children()
        .filter(Node::is_element)
        .find(|n| n.has_tag_name((W, "pgSz")))
    {
        if let Some(w) = pg_sz
            .attribute((W, "w"))
            .and_then(|s| s.parse::<f32>().ok())
        {
            out.page_width_pt = Some(w / 20.0);
        }
        if let Some(h) = pg_sz
            .attribute((W, "h"))
            .and_then(|s| s.parse::<f32>().ok())
        {
            out.page_height_pt = Some(h / 20.0);
        }
        out.landscape = pg_sz.attribute((W, "orient")) == Some("landscape");
    }
    if let Some(pg_mar) = sect
        .children()
        .filter(Node::is_element)
        .find(|n| n.has_tag_name((W, "pgMar")))
    {
        if let Some(v) = pg_mar
            .attribute((W, "left"))
            .and_then(|s| s.parse::<f32>().ok())
        {
            out.margin_left_pt = Some(v / 20.0);
        }
        if let Some(v) = pg_mar
            .attribute((W, "right"))
            .and_then(|s| s.parse::<f32>().ok())
        {
            out.margin_right_pt = Some(v / 20.0);
        }
        if let Some(v) = pg_mar
            .attribute((W, "top"))
            .and_then(|s| s.parse::<f32>().ok())
        {
            out.margin_top_pt = Some(v / 20.0);
        }
        if let Some(v) = pg_mar
            .attribute((W, "bottom"))
            .and_then(|s| s.parse::<f32>().ok())
        {
            out.margin_bottom_pt = Some(v / 20.0);
        }
    }
    if sect
        .children()
        .any(|n| n.is_element() && n.has_tag_name((W, "titlePg")) && is_enabled(n))
    {
        out.different_first_page = true;
    }
    if let Some(grid) = sect
        .children()
        .find(|n| n.is_element() && n.has_tag_name((W, "docGrid")))
    {
        if let Some(pitch) = grid
            .attribute((W, "linePitch"))
            .and_then(|s| s.parse::<f32>().ok())
        {
            let pt = pitch / 20.0;
            if (10.0..=36.0).contains(&pt) {
                out.doc_grid_line_pitch_pt = Some(pt);
            }
        }
    }
}

fn extract_footer_text(package: &Package) -> Option<String> {
    extract_hf_text(
        package,
        &["word/footer1.xml", "word/footer2.xml", "word/footer3.xml"],
    )
}

fn extract_header_text(package: &Package) -> Option<String> {
    extract_hf_text(
        package,
        &["word/header1.xml", "word/header2.xml", "word/header3.xml"],
    )
}

fn extract_hf_text(package: &Package, names: &[&str]) -> Option<String> {
    for name in names {
        let Some(bytes) = package.parts.get(*name) else {
            continue;
        };
        let Ok(doc) = xml(bytes) else { continue };
        let mut out = String::new();
        // Skip Word dynamic fields (<w:fldSimple>, complex fldChar begin..end blocks) so cached
        // static page-number digits like "11" never leak into the running footer/header text.
        let mut field_depth: usize = 0;
        for node in doc.descendants().filter(Node::is_element) {
            if node.ancestors().any(|a| a.has_tag_name((W, "fldSimple"))) {
                continue;
            }
            if node.has_tag_name((W, "fldChar")) {
                match node.attribute((W, "fldCharType")) {
                    Some("begin") => field_depth += 1,
                    Some("end") => field_depth = field_depth.saturating_sub(1),
                    _ => {}
                }
                continue;
            }
            if field_depth > 0 {
                continue;
            }
            if node.has_tag_name((W, "t")) {
                if let Some(t) = node.text() {
                    out.push_str(t);
                }
            } else if node.has_tag_name((W, "tab")) && !out.ends_with(' ') && !out.is_empty() {
                out.push(' ');
            }
        }
        let cleaned = out.split_whitespace().collect::<Vec<_>>().join(" ");
        if !cleaned.is_empty() && !is_pure_page_number_stub(&cleaned) {
            return Some(cleaned);
        }
    }
    None
}

fn is_pure_page_number_stub(text: &str) -> bool {
    let stripped: String = text
        .chars()
        .filter(|c| {
            !c.is_whitespace()
                && !matches!(
                    c,
                    '-' | '–' | '—' | '/' | '|' | '·' | '.' | '(' | ')' | '[' | ']'
                )
        })
        .collect();
    if stripped.is_empty() {
        return true;
    }
    if stripped.chars().all(|c| c.is_ascii_digit()) {
        return true;
    }
    let lower = stripped.to_ascii_lowercase();
    if let Some(rest) = lower.strip_prefix("page") {
        if rest.is_empty()
            || rest
                .chars()
                .all(|c| c.is_ascii_digit() || c == 'o' || c == 'f')
        {
            return true;
        }
    }
    let zh = stripped
        .trim_start_matches('第')
        .trim_end_matches('页')
        .trim_end_matches('頁');
    !zh.is_empty() && zh.chars().all(|c| c.is_ascii_digit())
}

fn parse_footnotes(package: &Package) -> HashMap<String, String> {
    let mut map = HashMap::new();
    let Some(bytes) = package.parts.get("word/footnotes.xml") else {
        return map;
    };
    let Ok(doc) = xml(bytes) else { return map };
    for fn_node in doc
        .root_element()
        .children()
        .filter(|n| n.is_element() && n.has_tag_name((W, "footnote")))
    {
        let Some(id) = fn_node.attribute((W, "id")) else {
            continue;
        };
        if matches!(id, "-1" | "0") {
            continue;
        }
        let text: String = fn_node
            .descendants()
            .filter(|n| n.is_element() && n.has_tag_name((W, "t")))
            .filter_map(|n| n.text())
            .collect();
        if !text.trim().is_empty() {
            map.insert(id.to_owned(), text.trim().to_owned());
        }
    }
    map
}

fn parse_ppr(ppr: Node<'_, '_>, theme_colors: &ThemeColors) -> ResolvedParaProps {
    let mut out = ResolvedParaProps::default();
    for node in ppr.children().filter(Node::is_element) {
        if node.tag_name().namespace() != Some(W) {
            continue;
        }
        match node.tag_name().name() {
            "jc" => {
                if let Some(val) = node.attribute((W, "val")) {
                    out.align = Some(
                        match val {
                            "center" => "center",
                            "right" | "end" => "right",
                            "both" | "distribute" => "both",
                            _ => "left",
                        }
                        .to_owned(),
                    );
                }
            }
            "spacing" => {
                if let Some(before) = node
                    .attribute((W, "before"))
                    .and_then(|v| v.parse::<u32>().ok())
                {
                    out.before_twips = Some(before.min(14400));
                }
                if let Some(after) = node
                    .attribute((W, "after"))
                    .and_then(|v| v.parse::<u32>().ok())
                {
                    out.after_twips = Some(after.min(14400));
                }
                if let Some(line) = node
                    .attribute((W, "line"))
                    .and_then(|v| v.parse::<u32>().ok())
                {
                    let rule = node.attribute((W, "lineRule")).unwrap_or("auto");
                    if rule == "auto" {
                        if (120..=2400).contains(&line) {
                            out.line_240 = Some(line);
                            out.line_exact_twips = None;
                        }
                    } else if (120..=4800).contains(&line) {
                        out.line_exact_twips = Some(line);
                        out.line_240 = None;
                    }
                }
            }
            "ind" => {
                if let Some(fl) = node
                    .attribute((W, "firstLine"))
                    .and_then(|v| v.parse::<u32>().ok())
                {
                    out.first_line_twips = Some(fl.min(7200));
                }
                if let Some(flc) = node
                    .attribute((W, "firstLineChars"))
                    .and_then(|v| v.parse::<u32>().ok())
                {
                    out.first_line_chars = Some(flc.min(2000));
                }
                if let Some(hang) = node
                    .attribute((W, "hanging"))
                    .and_then(|v| v.parse::<u32>().ok())
                {
                    out.hanging_twips = Some(hang.min(7200));
                }
                if let Some(hang_c) = node
                    .attribute((W, "hangingChars"))
                    .and_then(|v| v.parse::<u32>().ok())
                {
                    out.hanging_chars = Some(hang_c.min(2000));
                }
                if let Some(left) = node
                    .attribute((W, "left"))
                    .or_else(|| node.attribute((W, "start")))
                    .and_then(|v| v.parse::<u32>().ok())
                {
                    out.left_twips = Some(left.min(7200));
                }
                if let Some(right) = node
                    .attribute((W, "right"))
                    .or_else(|| node.attribute((W, "end")))
                    .and_then(|v| v.parse::<u32>().ok())
                {
                    out.right_twips = Some(right.min(7200));
                }
            }
            "pBdr" => {
                for side_node in node.children().filter(Node::is_element) {
                    if side_node.tag_name().namespace() != Some(W) {
                        continue;
                    }
                    let val = side_node.attribute((W, "val")).unwrap_or("single");
                    if matches!(val, "none" | "nil") {
                        continue;
                    }
                    let sz_eighth = side_node
                        .attribute((W, "sz"))
                        .and_then(|s| s.parse::<f32>().ok())
                        .unwrap_or(6.0)
                        .clamp(2.0, 96.0);
                    let color_hex = resolve_word_color(
                        side_node.attribute((W, "color")),
                        side_node.attribute((W, "themeColor")),
                        side_node.attribute((W, "themeTint")),
                        side_node.attribute((W, "themeShade")),
                        theme_colors,
                    )
                    .unwrap_or_else(|| "000000".to_owned());
                    let edge = ResolvedBorderEdge {
                        width_pt: (sz_eighth / 8.0 * 4.0).round() / 4.0,
                        color_hex,
                    };
                    match side_node.tag_name().name() {
                        "top" => out.borders.top = Some(edge),
                        "bottom" => out.borders.bottom = Some(edge),
                        "left" | "start" => out.borders.left = Some(edge),
                        "right" | "end" => out.borders.right = Some(edge),
                        _ => {}
                    }
                }
            }
            "shd" => {
                if let Some(hex) = parse_shading_hex(node, theme_colors) {
                    out.bg_hex = Some(hex);
                }
            }
            "outlineLvl" => {
                if let Some(lvl) = node
                    .attribute((W, "val"))
                    .and_then(|v| v.parse::<u8>().ok())
                {
                    if lvl < 6 {
                        out.outline_lvl = Some(lvl);
                    }
                }
            }
            _ => {}
        }
    }
    out
}

fn parse_rpr(
    rpr: Node<'_, '_>,
    theme_fonts: &ThemeFonts,
    theme_colors: &ThemeColors,
    explicit_run_level: bool,
) -> ResolvedRunProps {
    let mut out = ResolvedRunProps::default();
    let mut w14_color: Option<String> = None;
    let mut shd_bg: Option<String> = None;
    let mut highlight_bg: Option<String> = None;
    for prop in rpr.children().filter(Node::is_element) {
        if prop.tag_name().namespace() == Some(W14) {
            if prop.tag_name().name() == "textFill" {
                if let Some(hex) = parse_w14_text_fill(prop, theme_colors) {
                    w14_color = Some(hex);
                }
            }
            continue;
        }
        if prop.tag_name().namespace() != Some(W) {
            continue;
        }
        match prop.tag_name().name() {
            "b" => out.bold = Some(is_enabled(prop)),
            "bCs" => {
                if out.bold.is_none() {
                    out.bold = Some(is_enabled(prop));
                }
            }
            "i" => out.italic = Some(is_enabled(prop)),
            "strike" | "dstrike" => out.strike = Some(is_enabled(prop)),
            "u" => {
                let val = prop.attribute((W, "val")).unwrap_or("single");
                out.underline = Some(val != "none" && val != "0");
            }
            "vertAlign" => {
                if let Some(v) = prop.attribute((W, "val")) {
                    out.vert_align = Some(v.to_owned());
                }
            }
            "color" => {
                let val = prop.attribute((W, "val"));
                let theme_name = prop.attribute((W, "themeColor"));
                let tint = prop.attribute((W, "themeTint"));
                let shade = prop.attribute((W, "themeShade"));
                if let Some(hex) = resolve_word_color(val, theme_name, tint, shade, theme_colors) {
                    out.color_hex = Some(hex);
                    out.color_explicit = explicit_run_level;
                } else if val.is_some_and(|v| v.eq_ignore_ascii_case("auto")) {
                    out.color_hex = Some("AUTO".to_owned());
                    out.color_explicit = false;
                }
            }
            "highlight" => {
                if let Some(name) = prop.attribute((W, "val")) {
                    if name.eq_ignore_ascii_case("none") {
                        highlight_bg = Some("NONE".to_owned());
                    } else if let Some(hex) = word_highlight_hex(name) {
                        highlight_bg = Some(hex.to_owned());
                    }
                }
            }
            "shd" => {
                if let Some(hex) = parse_shading_hex(prop, theme_colors) {
                    shd_bg = Some(hex);
                }
            }
            "rFonts" => {
                let family = prop
                    .attribute((W, "eastAsia"))
                    .or_else(|| {
                        prop.attribute((W, "eastAsiaTheme"))
                            .and_then(|t| theme_fonts.resolve(t))
                    })
                    .or_else(|| prop.attribute((W, "ascii")))
                    .or_else(|| prop.attribute((W, "hAnsi")))
                    .or_else(|| {
                        prop.attribute((W, "asciiTheme"))
                            .or_else(|| prop.attribute((W, "hAnsiTheme")))
                            .and_then(|t| theme_fonts.resolve(t))
                    });
                if let Some(f) = family {
                    let cleaned = f.trim();
                    if !cleaned.is_empty() && !cleaned.contains([';', '"', '<', '>']) {
                        out.font_family = Some(cleaned.to_owned());
                    }
                }
            }
            "sz" => {
                if let Some(half) = prop
                    .attribute((W, "val"))
                    .and_then(|v| v.parse::<u16>().ok())
                {
                    let pt = f32::from(half) / 2.0;
                    if (6.0..=144.0).contains(&pt) {
                        out.size_pt = Some(pt);
                    }
                }
            }
            _ => {}
        }
    }
    // Modern Office `<w14:textFill>` takes precedence over legacy `<w:color>`.
    if let Some(hex) = w14_color {
        out.color_hex = Some(hex);
        out.color_explicit = explicit_run_level;
    }
    // Word background precedence inside a run: `<w:highlight>` overrides `<w:shd>`.
    if let Some(bg) = highlight_bg.or(shd_bg) {
        out.bg_hex = Some(bg);
    }
    out
}

fn heading_level_from_label(raw: &str) -> Option<u8> {
    let trimmed = raw.trim();
    let lower = trimmed.to_ascii_lowercase();
    if lower == "title" || trimmed == "标题" {
        return Some(1);
    }
    if lower == "subtitle" || trimmed == "副标题" {
        return Some(2);
    }
    for prefix in ["heading ", "heading", "标题 ", "标题"] {
        if let Some(rest) = lower.strip_prefix(prefix) {
            if let Ok(n) = rest.trim().parse::<u8>() {
                if (1..=6).contains(&n) {
                    return Some(n);
                }
            }
        }
    }
    None
}

fn is_quote_label(raw: &str) -> bool {
    let lower = raw.trim().to_ascii_lowercase();
    lower.contains("quote") || raw.contains("引用")
}

fn parse_numbering_kinds(package: &Package) -> HashMap<String, bool> {
    let mut abstract_ordered: HashMap<String, bool> = HashMap::new();
    let mut num_ordered: HashMap<String, bool> = HashMap::new();
    let Some(bytes) = package.parts.get("word/numbering.xml") else {
        return num_ordered;
    };
    let Ok(doc) = xml(bytes) else {
        return num_ordered;
    };
    let root = doc.root_element();
    for abs in root
        .children()
        .filter(|n| n.is_element() && n.has_tag_name((W, "abstractNum")))
    {
        let Some(aid) = abs.attribute((W, "abstractNumId")) else {
            continue;
        };
        let fmt = abs
            .children()
            .find(|n| n.is_element() && n.has_tag_name((W, "lvl")))
            .and_then(|lvl| {
                lvl.children()
                    .find(|n| n.is_element() && n.has_tag_name((W, "numFmt")))
            })
            .and_then(|f| f.attribute((W, "val")))
            .unwrap_or("bullet");
        let ordered = !matches!(fmt, "bullet" | "none");
        abstract_ordered.insert(aid.to_owned(), ordered);
    }
    for num in root
        .children()
        .filter(|n| n.is_element() && n.has_tag_name((W, "num")))
    {
        let Some(nid) = num.attribute((W, "numId")) else {
            continue;
        };
        if let Some(aid) = num
            .children()
            .find(|n| n.is_element() && n.has_tag_name((W, "abstractNumId")))
            .and_then(|n| n.attribute((W, "val")))
        {
            let ordered = abstract_ordered.get(aid).copied().unwrap_or(false);
            num_ordered.insert(nid.to_owned(), ordered);
        }
    }
    num_ordered
}

#[allow(clippy::too_many_arguments)]
fn extract_paragraph(
    package: &Package,
    para: Node<'_, '_>,
    sheet: &StyleSheet,
    num_is_ordered: &HashMap<String, bool>,
    list_counters: &mut HashMap<String, u64>,
    image_counter: &mut usize,
    assets: &mut BTreeMap<String, Vec<u8>>,
    blocks: &mut Vec<String>,
    used_footnote_ids: &mut Vec<String>,
) {
    let ppr_node = para
        .children()
        .find(|n| n.is_element() && n.has_tag_name((W, "pPr")));

    if let Some(p) = ppr_node {
        if p.children()
            .any(|n| n.is_element() && n.has_tag_name((W, "pageBreakBefore")) && is_enabled(n))
        {
            blocks.push("::pagebreak".to_owned());
        }
    }

    let style_id = ppr_node
        .and_then(|p| {
            p.children()
                .find(|n| n.is_element() && n.has_tag_name((W, "pStyle")))
        })
        .and_then(|n| n.attribute((W, "val")));

    let (mut resolved_ppr, mut base_rpr, mut role) = sheet.resolve_chain(style_id);

    let mut list_num_id: Option<String> = None;
    let mut section_break_after = false;
    if let Some(p) = ppr_node {
        let direct_ppr = parse_ppr(p, &sheet.theme_colors);
        resolved_ppr.merge_from(&direct_ppr);
        if let Some(lvl) = direct_ppr.outline_lvl.filter(|&l| l < 6) {
            role = ParagraphRole::Heading(lvl + 1);
        }
        if p.children()
            .any(|n| n.is_element() && n.has_tag_name((W, "sectPr")))
        {
            section_break_after = true;
        }
        if let Some(p_rpr) = p
            .children()
            .find(|n| n.is_element() && n.has_tag_name((W, "rPr")))
        {
            base_rpr.merge_from(&parse_rpr(
                p_rpr,
                &sheet.theme_fonts,
                &sheet.theme_colors,
                false,
            ));
        }
        if let Some(num_pr) = p
            .children()
            .find(|n| n.is_element() && n.has_tag_name((W, "numPr")))
        {
            if let Some(nid) = num_pr
                .children()
                .find(|n| n.is_element() && n.has_tag_name((W, "numId")))
                .and_then(|n| n.attribute((W, "val")))
            {
                if nid != "0" {
                    list_num_id = Some(nid.to_owned());
                }
            }
        }
    }
    let para_bg_hex = resolved_ppr
        .bg_hex
        .as_deref()
        .filter(|s| !s.eq_ignore_ascii_case("NONE"))
        .map(ToOwned::to_owned);

    let effective_font_pt = base_rpr.size_pt.unwrap_or(12.0);
    let mut style_comment = build_p_style_comment(&resolved_ppr, effective_font_pt);

    let mut run_buf = RunBuffer::default();
    let mut has_page_break = section_break_after;
    let mut inline_images: Vec<String> = Vec::new();
    let mut textbox_blocks: Vec<String> = Vec::new();

    for child in para.children().filter(Node::is_element) {
        if child.has_tag_name((W, "pPr")) {
            continue;
        }
        if child.has_tag_name((W, "hyperlink")) {
            let link_url = child
                .attribute((R, "id"))
                .and_then(|rid| package.relationship(&package.main, rid))
                .filter(|rel| rel.external)
                .map(|rel| rel.target.clone());
            let mut link_buf = RunBuffer::default();
            for run in child
                .children()
                .filter(|n| n.is_element() && n.has_tag_name((W, "r")))
            {
                collect_run(
                    package,
                    run,
                    &base_rpr,
                    sheet,
                    &mut link_buf,
                    &mut has_page_break,
                    &mut inline_images,
                    &mut textbox_blocks,
                    image_counter,
                    assets,
                    used_footnote_ids,
                );
            }
            let label = link_buf.render();
            if let Some(url) = link_url {
                if !label.is_empty() {
                    run_buf.push_raw(format!("[{label}]({url})"));
                }
            } else {
                run_buf.push_raw(label);
            }
        } else if child.has_tag_name((W, "r")) {
            collect_run(
                package,
                child,
                &base_rpr,
                sheet,
                &mut run_buf,
                &mut has_page_break,
                &mut inline_images,
                &mut textbox_blocks,
                image_counter,
                assets,
                used_footnote_ids,
            );
        } else if child.has_tag_name((M, "oMath")) || child.has_tag_name((M, "oMathPara")) {
            let math_txt = extract_omml_math(child);
            if !math_txt.is_empty() {
                run_buf.push_styled(base_rpr.clone(), &math_txt);
            }
        } else if child.has_tag_name((MC, "AlternateContent")) {
            let branch = child
                .children()
                .find(|n| n.is_element() && n.has_tag_name((MC, "Choice")))
                .or_else(|| {
                    child
                        .children()
                        .find(|n| n.is_element() && n.has_tag_name((MC, "Fallback")))
                });
            if let Some(b) = branch {
                for run in b
                    .descendants()
                    .filter(|n| n.is_element() && n.has_tag_name((W, "r")))
                {
                    if run.ancestors().any(|a| a.has_tag_name((W, "txbxContent"))) {
                        continue;
                    }
                    collect_run(
                        package,
                        run,
                        &base_rpr,
                        sheet,
                        &mut run_buf,
                        &mut has_page_break,
                        &mut inline_images,
                        &mut textbox_blocks,
                        image_counter,
                        assets,
                        used_footnote_ids,
                    );
                }
                extract_textboxes_from_subtree(
                    package,
                    b,
                    sheet,
                    num_is_ordered,
                    list_counters,
                    image_counter,
                    assets,
                    &mut textbox_blocks,
                    used_footnote_ids,
                );
            }
        } else if child.has_tag_name((W, "sdt")) {
            if let Some(sdt_content) = child
                .children()
                .find(|n| n.is_element() && n.has_tag_name((W, "sdtContent")))
            {
                for run in sdt_content
                    .descendants()
                    .filter(|n| n.is_element() && n.has_tag_name((W, "r")))
                {
                    collect_run(
                        package,
                        run,
                        &base_rpr,
                        sheet,
                        &mut run_buf,
                        &mut has_page_break,
                        &mut inline_images,
                        &mut textbox_blocks,
                        image_counter,
                        assets,
                        used_footnote_ids,
                    );
                }
            }
        }
    }

    let has_shaded_run = run_buf.has_any_bg() || para_bg_hex.is_some();
    let max_run_pt = run_buf.max_font_pt();
    // If an inherited fixed `exact` line height is tighter than the actual run font size (common when
    // a large shaded section header inherits Normal's 20pt exact line height), release it so glyph tops never clip.
    if let Some(exact_twips) = resolved_ppr.line_exact_twips {
        let exact_pt = f32::from(exact_twips as u16) / 20.0;
        if max_run_pt > 0.0 && exact_pt < max_run_pt * 1.25 {
            resolved_ppr.line_exact_twips = None;
            resolved_ppr.line_240 = Some(if has_shaded_run { 292 } else { 300 });
            style_comment = build_p_style_comment(&resolved_ppr, effective_font_pt);
        }
    }
    if has_shaded_run && resolved_ppr.line_240.is_none() && resolved_ppr.line_exact_twips.is_none()
    {
        // Balanced single-line height (1.22x) for shaded title blocks: tight box without clipping CJK ascenders
        resolved_ppr.line_240 = Some(292);
        style_comment = build_p_style_comment(&resolved_ppr, effective_font_pt);
    }

    let content = run_buf.render_with_para_bg(para_bg_hex.as_deref());

    let trimmed = content.trim();
    if !trimmed.is_empty() {
        let mut line = String::new();
        if let Some(comment) = style_comment {
            line.push_str(&comment);
            line.push('\n');
        }
        match role {
            ParagraphRole::Heading(lvl) => {
                list_counters.clear();
                let hashes = "#".repeat(usize::from(lvl));
                let _ = write!(line, "{hashes} {trimmed}");
            }
            ParagraphRole::Quote => {
                list_counters.clear();
                let _ = write!(line, "> {trimmed}");
            }
            ParagraphRole::Normal => {
                if let Some(nid) = list_num_id {
                    let ordered = num_is_ordered.get(&nid).copied().unwrap_or(false);
                    if ordered {
                        let c = list_counters.entry(nid).or_insert(0);
                        *c += 1;
                        let _ = write!(line, "{c}. {trimmed}");
                    } else {
                        let _ = write!(line, "- {trimmed}");
                    }
                } else {
                    list_counters.clear();
                    line.push_str(trimmed);
                }
            }
        }
        blocks.push(line);
    } else if inline_images.is_empty() && textbox_blocks.is_empty() && !has_page_break {
        // Preserve intentional empty paragraph as a subtle blank spacer (cap consecutive empties to 6 for cover vertical spacing)
        list_counters.clear();
        if !resolved_ppr.borders.is_empty() || para_bg_hex.is_some() {
            let mut line = String::new();
            if let Some(comment) = style_comment {
                line.push_str(&comment);
                line.push('\n');
            }
            line.push('\u{00A0}');
            blocks.push(line);
        } else {
            let trailing_empty = blocks
                .iter()
                .rev()
                .take_while(|b| b.as_str() == "\u{00A0}")
                .count();
            if !blocks.is_empty() && trailing_empty < 6 {
                blocks.push("\u{00A0}".to_owned());
            }
        }
    }

    for tb in textbox_blocks {
        blocks.push(tb);
    }
    for img_md in inline_images {
        blocks.push(img_md);
    }
    if has_page_break {
        blocks.push("::pagebreak".to_owned());
    }
}

fn build_p_style_comment(ppr: &ResolvedParaProps, effective_font_pt: f32) -> Option<String> {
    let mut parts = Vec::new();
    if let Some(align) = ppr.align.as_deref() {
        if align != "left" {
            parts.push(format!("align={align}"));
        }
    }
    if let Some(exact) = ppr.line_exact_twips {
        parts.push(format!("linept={:.1}", f32::from(exact as u16) / 20.0));
    } else if let Some(line) = ppr.line_240 {
        if !(320..=345).contains(&line) {
            parts.push(format!("line={line}"));
        }
    }
    if let Some(before) = ppr.before_twips {
        if before > 10 {
            parts.push(format!("before={before}"));
        }
    }
    if let Some(after) = ppr.after_twips {
        parts.push(format!("after={after}"));
    }
    // Centered headings/cover titles should not inherit body first-line indent
    let is_centered = ppr.align.as_deref() == Some("center");
    let first_twips = if is_centered {
        None
    } else if let Some(chars) = ppr.first_line_chars.filter(|&c| c > 0) {
        Some(((f32::from(chars as u16) / 100.0) * effective_font_pt * 20.0).round() as u32)
    } else {
        ppr.first_line_twips.filter(|&t| t > 10)
    };
    let hang_twips = if is_centered {
        None
    } else if let Some(chars) = ppr.hanging_chars.filter(|&c| c > 0) {
        Some(((f32::from(chars as u16) / 100.0) * effective_font_pt * 20.0).round() as u32)
    } else {
        ppr.hanging_twips.filter(|&t| t > 10)
    };
    if let Some(ht) = hang_twips {
        parts.push(format!("hang={ht}"));
    } else if let Some(ft) = first_twips {
        parts.push(format!("first={ft}"));
    }
    if let Some(left) = ppr.left_twips.filter(|&t| t > 10) {
        parts.push(format!("left={left}"));
    }
    if let Some(right) = ppr.right_twips.filter(|&t| t > 10) {
        parts.push(format!("right={right}"));
    }
    if let Some(bg) = ppr
        .bg_hex
        .as_deref()
        .filter(|s| !s.eq_ignore_ascii_case("NONE"))
    {
        parts.push(format!("pbg={bg}"));
    }
    if !ppr.borders.is_empty() {
        let mut sides = Vec::new();
        for (tag, edge) in [
            ("t", &ppr.borders.top),
            ("b", &ppr.borders.bottom),
            ("l", &ppr.borders.left),
            ("r", &ppr.borders.right),
        ] {
            if let Some(e) = edge {
                sides.push(format!("{tag}:{:.2}:{}", e.width_pt, e.color_hex));
            }
        }
        if !sides.is_empty() {
            parts.push(format!("bdr={}", sides.join(",")));
        }
    }
    if parts.is_empty() {
        None
    } else {
        Some(format!("<!-- can:p {} -->", parts.join(";")))
    }
}

#[allow(clippy::too_many_arguments)]
fn collect_run(
    package: &Package,
    run: Node<'_, '_>,
    base_rpr: &ResolvedRunProps,
    sheet: &StyleSheet,
    buf: &mut RunBuffer,
    has_page_break: &mut bool,
    inline_images: &mut Vec<String>,
    textbox_blocks: &mut Vec<String>,
    image_counter: &mut usize,
    assets: &mut BTreeMap<String, Vec<u8>>,
    used_footnote_ids: &mut Vec<String>,
) {
    let mut eff = base_rpr.clone();
    if let Some(rpr) = run
        .children()
        .find(|n| n.is_element() && n.has_tag_name((W, "rPr")))
    {
        if let Some(char_style_id) = rpr
            .children()
            .find(|n| n.is_element() && n.has_tag_name((W, "rStyle")))
            .and_then(|n| n.attribute((W, "val")))
        {
            eff.merge_from(&sheet.resolve_char_style(char_style_id));
        }
        eff.merge_from(&parse_rpr(
            rpr,
            &sheet.theme_fonts,
            &sheet.theme_colors,
            true,
        ));
    }

    let mut run_text = String::new();
    for child in run.children().filter(Node::is_element) {
        if child.has_tag_name((W, "t")) {
            if let Some(t) = child.text() {
                run_text.push_str(t);
            }
        } else if child.has_tag_name((W, "tab")) {
            run_text.push_str("    ");
        } else if child.has_tag_name((W, "br")) {
            if child.attribute((W, "type")) == Some("page") {
                *has_page_break = true;
            } else {
                run_text.push(' ');
            }
        } else if child.has_tag_name((W, "footnoteReference")) {
            if !run_text.is_empty() {
                buf.push_styled(eff.clone(), &run_text);
                run_text.clear();
            }
            if let Some(fid) = child.attribute((W, "id")) {
                if !used_footnote_ids.iter().any(|existing| existing == fid) {
                    used_footnote_ids.push(fid.to_owned());
                }
                buf.push_raw(format!("<sup>[{fid}]</sup>"));
            }
        } else if child.has_tag_name((W, "drawing")) || child.has_tag_name((W, "pict")) {
            if let Some(img_md) = extract_drawing_image(package, child, image_counter, assets) {
                inline_images.push(img_md);
            }
            extract_textboxes_from_subtree(
                package,
                child,
                sheet,
                &HashMap::new(),
                &mut HashMap::new(),
                image_counter,
                assets,
                textbox_blocks,
                used_footnote_ids,
            );
        } else if child.has_tag_name((MC, "AlternateContent")) {
            let branch = child
                .children()
                .find(|n| n.is_element() && n.has_tag_name((MC, "Choice")))
                .or_else(|| {
                    child
                        .children()
                        .find(|n| n.is_element() && n.has_tag_name((MC, "Fallback")))
                });
            if let Some(b) = branch {
                if let Some(img_md) = extract_drawing_image(package, b, image_counter, assets) {
                    inline_images.push(img_md);
                }
                extract_textboxes_from_subtree(
                    package,
                    b,
                    sheet,
                    &HashMap::new(),
                    &mut HashMap::new(),
                    image_counter,
                    assets,
                    textbox_blocks,
                    used_footnote_ids,
                );
            }
        }
    }

    if !run_text.is_empty() {
        buf.push_styled(eff, &run_text);
    }
}

#[allow(clippy::too_many_arguments)]
fn extract_textboxes_from_subtree(
    package: &Package,
    root: Node<'_, '_>,
    sheet: &StyleSheet,
    num_is_ordered: &HashMap<String, bool>,
    list_counters: &mut HashMap<String, u64>,
    image_counter: &mut usize,
    assets: &mut BTreeMap<String, Vec<u8>>,
    out_blocks: &mut Vec<String>,
    used_footnote_ids: &mut Vec<String>,
) {
    for txbx in root
        .descendants()
        .filter(|n| n.is_element() && n.has_tag_name((W, "txbxContent")))
    {
        // Skip fallback duplicates when inside mc:Fallback while sibling mc:Choice exists
        if txbx.ancestors().any(|a| a.has_tag_name((MC, "Fallback"))) {
            continue;
        }
        let mut inner_blocks = Vec::new();
        for p in txbx
            .children()
            .filter(|n| n.is_element() && n.has_tag_name((W, "p")))
        {
            extract_paragraph(
                package,
                p,
                sheet,
                num_is_ordered,
                list_counters,
                image_counter,
                assets,
                &mut inner_blocks,
                used_footnote_ids,
            );
        }
        for block in inner_blocks {
            let trimmed = block.trim();
            if trimmed.is_empty() || trimmed == "\u{00A0}" {
                continue;
            }
            if trimmed.starts_with("<!-- can:p ") {
                out_blocks.push(block);
            } else {
                out_blocks.push(format!(
                    "<!-- can:p bdr=t:0.75:888888,b:0.75:888888,l:0.75:888888,r:0.75:888888;pbg=F8F9FA -->\n{trimmed}"
                ));
            }
        }
    }
}

fn extract_omml_math(node: Node<'_, '_>) -> String {
    let mut out = String::new();
    collect_omml_node(node, &mut out);
    out.trim().to_owned()
}

fn collect_omml_node(node: Node<'_, '_>, out: &mut String) {
    if !node.is_element() {
        return;
    }
    match node.tag_name().name() {
        "t" if node.tag_name().namespace() == Some(M) => {
            if let Some(t) = node.text() {
                out.push_str(t);
            }
        }
        "f" => {
            let mut num = String::new();
            let mut den = String::new();
            for c in node.children().filter(Node::is_element) {
                if c.tag_name().name() == "num" {
                    collect_omml_node(c, &mut num);
                } else if c.tag_name().name() == "den" {
                    collect_omml_node(c, &mut den);
                }
            }
            let _ = write!(out, "({})/({})", num.trim(), den.trim());
        }
        "sSup" => {
            let mut base = String::new();
            let mut sup = String::new();
            for c in node.children().filter(Node::is_element) {
                if c.tag_name().name() == "e" {
                    collect_omml_node(c, &mut base);
                } else if c.tag_name().name() == "sup" {
                    collect_omml_node(c, &mut sup);
                }
            }
            let _ = write!(out, "{}^{}", base.trim(), sup.trim());
        }
        "sSub" => {
            let mut base = String::new();
            let mut sub = String::new();
            for c in node.children().filter(Node::is_element) {
                if c.tag_name().name() == "e" {
                    collect_omml_node(c, &mut base);
                } else if c.tag_name().name() == "sub" {
                    collect_omml_node(c, &mut sub);
                }
            }
            let _ = write!(out, "{}_{}", base.trim(), sub.trim());
        }
        "rad" => {
            let mut inner = String::new();
            for c in node.children().filter(Node::is_element) {
                if c.tag_name().name() == "e" {
                    collect_omml_node(c, &mut inner);
                }
            }
            let _ = write!(out, "√({})", inner.trim());
        }
        _ => {
            for c in node.children().filter(Node::is_element) {
                collect_omml_node(c, out);
            }
        }
    }
}

fn format_styled_run(
    eff: &ResolvedRunProps,
    para_bg: Option<&str>,
    run_text: &str,
    out: &mut String,
) {
    if run_text.is_empty() {
        return;
    }

    let mut css = Vec::new();
    if eff.underline == Some(true) {
        css.push("text-decoration:underline".to_owned());
    }
    let eff_bg = eff
        .bg_hex
        .as_deref()
        .filter(|s| !s.eq_ignore_ascii_case("NONE"));
    let visual_bg = eff_bg.or(para_bg);
    let dark_bg = visual_bg.is_some_and(is_dark_hex);
    match eff.color_hex.as_deref() {
        Some(hex) if hex.eq_ignore_ascii_case("AUTO") => {
            if dark_bg {
                css.push("color:#FFFFFF".to_owned());
            }
        }
        Some(hex) => {
            if let Some(bg) = visual_bg {
                if dark_bg && wcag_contrast_ratio(hex, bg) < 2.5 {
                    // Principled WCAG contrast guard: only flip unreadable dark-on-dark collisions (< 2.5:1)
                    css.push("color:#FFFFFF".to_owned());
                } else if dark_bg || !hex.eq_ignore_ascii_case("000000") {
                    css.push(format!("color:#{hex}"));
                }
            } else if !hex.eq_ignore_ascii_case("000000") {
                css.push(format!("color:#{hex}"));
            }
        }
        None => {
            if dark_bg {
                css.push("color:#FFFFFF".to_owned());
            }
        }
    }
    if let Some(hex) = eff_bg {
        css.push(format!("background-color:#{hex}"));
    }
    if let Some(fam) = eff.font_family.as_deref() {
        css.push(format!("font-family:{fam}"));
    }
    if let Some(pt) = eff.size_pt {
        if (pt - pt.floor()).abs() < 0.05 {
            css.push(format!("font-size:{}pt", pt as u32));
        } else {
            css.push(format!("font-size:{pt:.1}pt"));
        }
    }

    let lead_len = run_text.len() - run_text.trim_start().len();
    let trail_len = run_text.len() - run_text.trim_end().len();
    if lead_len == run_text.len() {
        out.push_str(run_text);
        return;
    }
    let leading = &run_text[..lead_len];
    let trailing = &run_text[run_text.len() - trail_len..];
    let core = &run_text[lead_len..run_text.len() - trail_len];

    let mut formatted = core.to_owned();
    if !css.is_empty() {
        formatted = format!(r#"<span style="{}">{formatted}</span>"#, css.join(";"));
    }
    if eff.vert_align.as_deref() == Some("superscript") {
        formatted = format!("<sup>{formatted}</sup>");
    } else if eff.vert_align.as_deref() == Some("subscript") {
        formatted = format!("<sub>{formatted}</sub>");
    }
    if eff.bold == Some(true) {
        formatted = format!("**{formatted}**");
    }
    if eff.italic == Some(true) {
        formatted = format!("*{formatted}*");
    }
    if eff.strike == Some(true) {
        formatted = format!("~~{formatted}~~");
    }
    out.push_str(leading);
    out.push_str(&formatted);
    out.push_str(trailing);
}

fn extract_drawing_image(
    package: &Package,
    node: Node<'_, '_>,
    image_counter: &mut usize,
    assets: &mut BTreeMap<String, Vec<u8>>,
) -> Option<String> {
    let rel_id = node
        .descendants()
        .find(|n| n.is_element() && n.has_tag_name((A, "blip")))
        .and_then(|n| {
            n.attribute((R, "embed"))
                .or_else(|| n.attribute((R, "link")))
        })
        .or_else(|| {
            node.descendants()
                .find(|n| n.is_element() && n.has_tag_name((V, "imagedata")))
                .and_then(|n| n.attribute((R, "id")))
        })?;

    let rel = package.relationship(&package.main, rel_id)?;
    if rel.external {
        return None;
    }
    let bytes = package.parts.get(&rel.target)?;
    let ext = rel
        .target
        .rsplit('.')
        .next()
        .map(|s| s.to_ascii_lowercase())
        .filter(|e| {
            matches!(
                e.as_str(),
                "png" | "jpg" | "jpeg" | "gif" | "webp" | "bmp" | "tiff"
            )
        })
        .unwrap_or_else(|| "png".to_owned());

    *image_counter += 1;
    let rel_path = format!("assets/image-{}.{ext}", *image_counter);
    assets.insert(rel_path.clone(), bytes.clone());

    let alt = node
        .descendants()
        .find(|n| n.is_element() && n.has_tag_name((WP, "docPr")))
        .and_then(|n| n.attribute("descr").or_else(|| n.attribute("name")))
        .map(|s| s.replace(['\n', '\r', '[', ']'], " "))
        .unwrap_or_else(|| format!("图片 {}", *image_counter));

    let width_pct = node
        .descendants()
        .find(|n| n.is_element() && n.has_tag_name((WP, "extent")))
        .and_then(|n| n.attribute("cx"))
        .and_then(|v| v.parse::<f64>().ok())
        .map(|cx| ((cx / 5_940_000.0) * 100.0).round().clamp(15.0, 100.0) as u32);

    if let Some(pct) = width_pct {
        if pct < 98 {
            return Some(format!("![{alt}]({rel_path}){{width={pct}%}}"));
        }
    }
    Some(format!("![{alt}]({rel_path})"))
}

#[derive(Clone)]
struct ExtractedCell {
    text: String,
    col_span: usize,
    bg_hex: Option<String>,
    vmerge_continue: bool,
}

fn extract_table(
    package: &Package,
    table: Node<'_, '_>,
    sheet: &StyleSheet,
    image_counter: &mut usize,
    assets: &mut BTreeMap<String, Vec<u8>>,
) -> Option<String> {
    let (_, default_rpr, _) = sheet.resolve_chain(None);

    // 1. Parse <w:tblGrid><w:gridCol w:w="..."/> for proportional column widths
    let grid_twips: Vec<f64> = table
        .children()
        .find(|n| n.is_element() && n.has_tag_name((W, "tblGrid")))
        .map(|grid| {
            grid.children()
                .filter(|n| n.is_element() && n.has_tag_name((W, "gridCol")))
                .filter_map(|col| col.attribute((W, "w")).and_then(|s| s.parse::<f64>().ok()))
                .filter(|&w| w > 0.0)
                .collect()
        })
        .unwrap_or_default();

    // 2. Parse optional <w:tblPr><w:tblBorders> color
    let table_border_hex: Option<String> = table
        .children()
        .find(|n| n.is_element() && n.has_tag_name((W, "tblPr")))
        .and_then(|pr| {
            pr.children()
                .find(|n| n.is_element() && n.has_tag_name((W, "tblBorders")))
        })
        .and_then(|bdrs| {
            bdrs.children().filter(Node::is_element).find_map(|edge| {
                let val = edge.attribute((W, "val")).unwrap_or("single");
                if matches!(val, "none" | "nil") {
                    return None;
                }
                resolve_word_color(
                    edge.attribute((W, "color")),
                    edge.attribute((W, "themeColor")),
                    edge.attribute((W, "themeTint")),
                    edge.attribute((W, "themeShade")),
                    &sheet.theme_colors,
                )
            })
        });

    let mut raw_rows: Vec<Vec<ExtractedCell>> = Vec::new();
    let mut dummy_fn = Vec::new();
    let mut dummy_tb = Vec::new();
    for tr in table
        .children()
        .filter(|n| n.is_element() && n.has_tag_name((W, "tr")))
    {
        let mut cells: Vec<ExtractedCell> = Vec::new();
        for tc in tr
            .children()
            .filter(|n| n.is_element() && n.has_tag_name((W, "tc")))
        {
            let tc_pr = tc
                .children()
                .find(|n| n.is_element() && n.has_tag_name((W, "tcPr")));
            let col_span = tc_pr
                .and_then(|pr| {
                    pr.children()
                        .find(|n| n.is_element() && n.has_tag_name((W, "gridSpan")))
                })
                .and_then(|n| n.attribute((W, "val")))
                .and_then(|v| v.parse::<usize>().ok())
                .unwrap_or(1)
                .max(1);
            let vmerge_continue = tc_pr
                .and_then(|pr| {
                    pr.children()
                        .find(|n| n.is_element() && n.has_tag_name((W, "vMerge")))
                })
                .is_some_and(|n| n.attribute((W, "val")) != Some("restart"));
            let cell_bg = tc_pr
                .and_then(|pr| {
                    pr.children()
                        .find(|n| n.is_element() && n.has_tag_name((W, "shd")))
                })
                .and_then(|s| parse_shading_hex(s, &sheet.theme_colors))
                .filter(|s| !s.eq_ignore_ascii_case("NONE"));

            let mut cell_parts = Vec::new();
            for p in tc
                .children()
                .filter(|n| n.is_element() && n.has_tag_name((W, "p")))
            {
                let mut cell_buf = RunBuffer::default();
                let mut dummy_pb = false;
                let mut imgs = Vec::new();
                for run in p
                    .children()
                    .filter(|n| n.is_element() && n.has_tag_name((W, "r")))
                {
                    collect_run(
                        package,
                        run,
                        &default_rpr,
                        sheet,
                        &mut cell_buf,
                        &mut dummy_pb,
                        &mut imgs,
                        &mut dummy_tb,
                        image_counter,
                        assets,
                        &mut dummy_fn,
                    );
                }
                let text = cell_buf.render_with_para_bg(cell_bg.as_deref());
                let t = text.trim();
                if !t.is_empty() {
                    cell_parts.push(t.replace('|', "\\|").replace('\n', " "));
                }
                for im in imgs {
                    cell_parts.push(im);
                }
            }
            cells.push(ExtractedCell {
                text: cell_parts.join(" "),
                col_span,
                bg_hex: cell_bg,
                vmerge_continue,
            });
        }
        if !cells.is_empty() {
            raw_rows.push(cells);
        }
    }
    if raw_rows.is_empty() {
        return None;
    }

    // 3. Expand into normalized rectangular grid to compute exact vertical merge row_spans
    let col_count = raw_rows
        .iter()
        .map(|row| row.iter().map(|c| c.col_span).sum::<usize>())
        .max()
        .unwrap_or(1)
        .max(grid_twips.len())
        .max(1);

    // Map each grid slot (r, c) -> (text, col_span, row_span, bg_hex)
    let mut grid_text = vec![vec![String::new(); col_count]; raw_rows.len()];
    let mut grid_cspan = vec![vec![1usize; col_count]; raw_rows.len()];
    let mut grid_rspan = vec![vec![1usize; col_count]; raw_rows.len()];
    let mut grid_bg: Vec<Vec<Option<String>>> = vec![vec![None; col_count]; raw_rows.len()];
    let mut active_vmerge_start: Vec<Option<usize>> = vec![None; col_count];

    for (r_idx, row) in raw_rows.iter().enumerate() {
        let mut c_cursor = 0usize;
        for cell in row {
            if c_cursor >= col_count {
                break;
            }
            let cspan = cell.col_span.min(col_count - c_cursor).max(1);
            grid_text[r_idx][c_cursor] = cell.text.clone();
            grid_cspan[r_idx][c_cursor] = cspan;
            grid_bg[r_idx][c_cursor] = cell.bg_hex.clone();
            if cell.vmerge_continue {
                grid_rspan[r_idx][c_cursor] = 0;
                if let Some(start_r) = active_vmerge_start[c_cursor] {
                    grid_rspan[start_r][c_cursor] += 1;
                }
            } else {
                grid_rspan[r_idx][c_cursor] = 1;
                for slot in &mut active_vmerge_start[c_cursor..c_cursor + cspan] {
                    *slot = Some(r_idx);
                }
            }
            c_cursor += cspan;
        }
    }

    // 4. Build optional `<!-- can:tbl ... -->` metadata when widths, borders, merges, or cell fills are present
    let mut meta_parts = Vec::new();
    if grid_twips.len() == col_count {
        let total: f64 = grid_twips.iter().sum();
        if total > 0.0 {
            let pcts: Vec<String> = grid_twips
                .iter()
                .map(|w| format!("{:.1}", (w / total) * 100.0))
                .collect();
            let equal = 100.0 / col_count as f64;
            if grid_twips
                .iter()
                .any(|w| ((w / total) * 100.0 - equal).abs() > 1.5)
            {
                meta_parts.push(format!("cols={}", pcts.join(",")));
            }
        }
    }
    if let Some(ref bdr) = table_border_hex {
        meta_parts.push(format!("bdr={bdr}"));
    }
    let mut cell_specs = Vec::new();
    for r in 0..raw_rows.len() {
        for c in 0..col_count {
            let cs = grid_cspan[r][c];
            let rs = grid_rspan[r][c];
            let bg = grid_bg[r][c].as_deref().unwrap_or("");
            if cs > 1 || rs != 1 || !bg.is_empty() {
                cell_specs.push(format!("{r},{c}:{cs}:{rs}:{bg}"));
            }
        }
    }
    if !cell_specs.is_empty() {
        meta_parts.push(format!("cells={}", cell_specs.join("|")));
    }

    let mut md = String::new();
    if !meta_parts.is_empty() {
        let _ = writeln!(md, "<!-- can:tbl {} -->", meta_parts.join(";"));
    }
    for (r_idx, row) in grid_text.iter().enumerate() {
        md.push('|');
        for val in row.iter().take(col_count) {
            let _ = write!(md, " {val} |");
        }
        md.push('\n');
        if r_idx == 0 {
            md.push('|');
            for _ in 0..col_count {
                md.push_str(" --- |");
            }
            md.push('\n');
        }
    }
    Some(md.trim_end().to_owned())
}

fn parse_hex_rgb(hex: &str) -> Option<(u8, u8, u8)> {
    if hex.len() != 6 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let rgb = u32::from_str_radix(hex, 16).ok()?;
    Some((
        ((rgb >> 16) & 0xFF) as u8,
        ((rgb >> 8) & 0xFF) as u8,
        (rgb & 0xFF) as u8,
    ))
}

fn format_rgb_hex((r, g, b): (u8, u8, u8)) -> String {
    format!("{r:02X}{g:02X}{b:02X}")
}

fn rgb_to_hsl((r, g, b): (u8, u8, u8)) -> (f64, f64, f64) {
    let rf = f64::from(r) / 255.0;
    let gf = f64::from(g) / 255.0;
    let bf = f64::from(b) / 255.0;
    let max = rf.max(gf).max(bf);
    let min = rf.min(gf).min(bf);
    let l = (max + min) / 2.0;
    let d = max - min;
    if d.abs() < 1e-9 {
        return (0.0, 0.0, l);
    }
    let s = if l > 0.5 {
        d / (2.0 - max - min)
    } else {
        d / (max + min)
    };
    let mut h = if (max - rf).abs() < 1e-9 {
        (gf - bf) / d + if gf < bf { 6.0 } else { 0.0 }
    } else if (max - gf).abs() < 1e-9 {
        (bf - rf) / d + 2.0
    } else {
        (rf - gf) / d + 4.0
    };
    h /= 6.0;
    (h, s, l)
}

fn hsl_to_rgb((h, s, l): (f64, f64, f64)) -> (u8, u8, u8) {
    if s.abs() < 1e-9 {
        let v = (l.clamp(0.0, 1.0) * 255.0).round() as u8;
        return (v, v, v);
    }
    let q = if l < 0.5 {
        l * (1.0 + s)
    } else {
        l + s - l * s
    };
    let p = 2.0 * l - q;
    let hue2rgb = |mut t: f64| -> f64 {
        if t < 0.0 {
            t += 1.0;
        }
        if t > 1.0 {
            t -= 1.0;
        }
        if t < 1.0 / 6.0 {
            p + (q - p) * 6.0 * t
        } else if t < 0.5 {
            q
        } else if t < 2.0 / 3.0 {
            p + (q - p) * (2.0 / 3.0 - t) * 6.0
        } else {
            p
        }
    };
    let r = (hue2rgb(h + 1.0 / 3.0).clamp(0.0, 1.0) * 255.0).round() as u8;
    let g = (hue2rgb(h).clamp(0.0, 1.0) * 255.0).round() as u8;
    let b = (hue2rgb(h - 1.0 / 3.0).clamp(0.0, 1.0) * 255.0).round() as u8;
    (r, g, b)
}

/// ECMA-376 HSL luminance tint/shade transform used by Word `w:themeTint` and `w:themeShade`.
fn apply_theme_tint_shade(rgb: (u8, u8, u8), tint: Option<u8>, shade: Option<u8>) -> (u8, u8, u8) {
    if tint.is_none() && shade.is_none() {
        return rgb;
    }
    let (h, s, mut l) = rgb_to_hsl(rgb);
    if let Some(t) = tint {
        let tf = f64::from(t) / 255.0;
        l = l * tf + (1.0 - tf);
    }
    if let Some(sh) = shade {
        let sf = f64::from(sh) / 255.0;
        l *= sf;
    }
    hsl_to_rgb((h, s, l.clamp(0.0, 1.0)))
}

fn blend_rgb(fg: (u8, u8, u8), bg: (u8, u8, u8), alpha: f64) -> (u8, u8, u8) {
    let a = alpha.clamp(0.0, 1.0);
    let mix = |f: u8, b: u8| -> u8 {
        (f64::from(f) * a + f64::from(b) * (1.0 - a))
            .round()
            .clamp(0.0, 255.0) as u8
    };
    (mix(fg.0, bg.0), mix(fg.1, bg.1), mix(fg.2, bg.2))
}

fn resolve_word_color(
    val: Option<&str>,
    theme_name: Option<&str>,
    tint_hex: Option<&str>,
    shade_hex: Option<&str>,
    theme_colors: &ThemeColors,
) -> Option<String> {
    if let Some(v) = val {
        if let Some(rgb) = parse_hex_rgb(v) {
            return Some(format_rgb_hex(rgb));
        }
    }
    if let Some(name) = theme_name {
        return theme_colors.resolve_word_theme(name, tint_hex, shade_hex);
    }
    None
}

fn parse_w14_text_fill(node: Node<'_, '_>, theme_colors: &ThemeColors) -> Option<String> {
    let solid = node
        .children()
        .find(|n| n.is_element() && n.tag_name().name() == "solidFill")?;
    for clr in solid.children().filter(Node::is_element) {
        let base_rgb = match clr.tag_name().name() {
            "srgbClr" => clr
                .attribute((W14, "val"))
                .or_else(|| clr.attribute("val"))
                .and_then(parse_hex_rgb),
            "schemeClr" => clr
                .attribute((W14, "val"))
                .or_else(|| clr.attribute("val"))
                .and_then(|name| theme_colors.slot_rgb(name)),
            _ => None,
        };
        if let Some(rgb) = base_rgb {
            let mut lum_mod: Option<f64> = None;
            let mut lum_off: Option<f64> = None;
            let mut tint: Option<f64> = None;
            let mut shade: Option<f64> = None;
            for m in clr.children().filter(Node::is_element) {
                let v = m
                    .attribute((W14, "val"))
                    .or_else(|| m.attribute("val"))
                    .and_then(|s| s.parse::<f64>().ok())
                    .map(|n| n / 100_000.0);
                match (m.tag_name().name(), v) {
                    ("lumMod", Some(x)) => lum_mod = Some(x),
                    ("lumOff", Some(x)) => lum_off = Some(x),
                    ("tint", Some(x)) => tint = Some(x),
                    ("shade", Some(x)) => shade = Some(x),
                    _ => {}
                }
            }
            let final_rgb =
                if lum_mod.is_some() || lum_off.is_some() || tint.is_some() || shade.is_some() {
                    let (h, s, mut l) = rgb_to_hsl(rgb);
                    if let Some(m) = lum_mod {
                        l *= m;
                    }
                    if let Some(o) = lum_off {
                        l += o;
                    }
                    if let Some(t) = tint {
                        l = l * t + (1.0 - t);
                    }
                    if let Some(sh) = shade {
                        l *= sh;
                    }
                    hsl_to_rgb((h, s, l.clamp(0.0, 1.0)))
                } else {
                    rgb
                };
            return Some(format_rgb_hex(final_rgb));
        }
    }
    None
}

fn parse_shading_hex(node: Node<'_, '_>, theme_colors: &ThemeColors) -> Option<String> {
    let val = node.attribute((W, "val")).unwrap_or("clear");
    if val == "nil" {
        return Some("NONE".to_owned());
    }
    let fill_hex = resolve_word_color(
        node.attribute((W, "fill")),
        node.attribute((W, "themeFill")),
        node.attribute((W, "themeFillTint")),
        node.attribute((W, "themeFillShade")),
        theme_colors,
    );
    let pat_hex = resolve_word_color(
        node.attribute((W, "color")),
        node.attribute((W, "themeColor")),
        node.attribute((W, "themeTint")),
        node.attribute((W, "themeShade")),
        theme_colors,
    );

    if val == "solid" {
        return pat_hex.or(fill_hex);
    }
    if let Some(pct_str) = val.strip_prefix("pct") {
        if let Ok(pct) = pct_str.parse::<f64>() {
            let fg = pat_hex
                .as_deref()
                .and_then(parse_hex_rgb)
                .unwrap_or((0, 0, 0));
            let bg = fill_hex
                .as_deref()
                .and_then(parse_hex_rgb)
                .unwrap_or((255, 255, 255));
            let blended = blend_rgb(fg, bg, pct / 100.0);
            if blended == (255, 255, 255) {
                return Some("NONE".to_owned());
            }
            return Some(format_rgb_hex(blended));
        }
    }
    if val != "clear" {
        // Hatch / stripe shading fallback: approximate visual density at 25% pattern foreground over fill
        let fg = pat_hex
            .as_deref()
            .and_then(parse_hex_rgb)
            .unwrap_or((0, 0, 0));
        let bg = fill_hex
            .as_deref()
            .and_then(parse_hex_rgb)
            .unwrap_or((255, 255, 255));
        return Some(format_rgb_hex(blend_rgb(fg, bg, 0.25)));
    }
    if let Some(fill) = fill_hex {
        if fill.eq_ignore_ascii_case("FFFFFF") {
            return Some("NONE".to_owned());
        }
        return Some(fill);
    }
    None
}

fn is_enabled(node: Node<'_, '_>) -> bool {
    !matches!(
        node.attribute((W, "val")),
        Some("0" | "false" | "off" | "none")
    )
}

fn srgb_relative_luminance(hex: &str) -> f64 {
    let Some((r, g, b)) = parse_hex_rgb(hex) else {
        return 0.0;
    };
    let lin = |u: u8| -> f64 {
        let c = f64::from(u) / 255.0;
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    };
    0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
}

fn wcag_contrast_ratio(hex1: &str, hex2: &str) -> f64 {
    let l1 = srgb_relative_luminance(hex1);
    let l2 = srgb_relative_luminance(hex2);
    let (hi, lo) = if l1 >= l2 { (l1, l2) } else { (l2, l1) };
    (hi + 0.05) / (lo + 0.05)
}

fn is_dark_hex(hex: &str) -> bool {
    if hex.len() != 6 {
        return false;
    }
    let Ok(rgb) = u32::from_str_radix(hex, 16) else {
        return false;
    };
    let r = f32::from(((rgb >> 16) & 0xFF) as u8);
    let g = f32::from(((rgb >> 8) & 0xFF) as u8);
    let b = f32::from((rgb & 0xFF) as u8);
    (0.299 * r + 0.587 * g + 0.114 * b) < 110.0
}

fn word_highlight_hex(name: &str) -> Option<&'static str> {
    match name {
        "black" => Some("000000"),
        "white" => Some("FFFFFF"),
        "yellow" => Some("FFFF00"),
        "green" => Some("00FF00"),
        "cyan" => Some("00FFFF"),
        "magenta" => Some("FF00FF"),
        "blue" => Some("0000FF"),
        "red" => Some("FF0000"),
        "darkBlue" => Some("000080"),
        "darkCyan" => Some("008080"),
        "darkGreen" => Some("008000"),
        "darkMagenta" => Some("800080"),
        "darkRed" => Some("800000"),
        "darkYellow" => Some("808000"),
        "darkGray" => Some("808080"),
        "lightGray" => Some("C0C0C0"),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn imports_real_example_docx_with_headings_styles_and_pagebreak() {
        let path =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../examples/example.docx");
        let raw = std::fs::read(&path).expect("read example.docx");
        let pkg = Package::read(&raw).expect("parse example.docx");
        let imported = pkg.import_to_can_markdown().expect("rich import");
        assert!(!imported.markdown.contains("::opaque"));
        assert!(imported.markdown.contains("# "));
        assert!(imported.markdown.contains("研究计划"));
        assert!(imported.markdown.contains("这是一段可以修改的中文正文。"));
        assert!(imported.markdown.contains("bold"));
        assert!(imported.markdown.contains("italic"));
        assert!(imported.markdown.contains("::pagebreak"));
        assert!(imported.markdown.contains("第二页。"));
    }

    #[test]
    fn resolves_cjk_style_cascade_indents_fixed_line_and_footnotes() {
        let mut parts = BTreeMap::new();
        parts.insert(
            "[Content_Types].xml".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
  <Override PartName="/word/footnotes.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml"/>
</Types>"#
                .to_vec(),
        );
        parts.insert(
            "_rels/.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/_rels/document.xml.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/styles.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:docDefaults>
    <w:rPrDefault><w:rPr><w:rFonts w:eastAsia="宋体" w:ascii="Times New Roman"/><w:sz w:val="24"/></w:rPr></w:rPrDefault>
    <w:pPrDefault><w:pPr><w:spacing w:line="440" w:lineRule="exact"/></w:pPr></w:pPrDefault>
  </w:docDefaults>
  <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
    <w:name w:val="Normal"/>
    <w:pPr><w:ind w:firstLineChars="200"/></w:pPr>
  </w:style>
  <w:style w:type="paragraph" w:styleId="ChapterTitle">
    <w:name w:val="Heading 1"/>
    <w:basedOn w:val="Normal"/>
    <w:pPr><w:jc w:val="center"/><w:ind w:firstLineChars="0" w:firstLine="0"/></w:pPr>
    <w:rPr><w:rFonts w:eastAsia="黑体"/><w:b/><w:sz w:val="32"/></w:rPr>
  </w:style>
</w:styles>"#
                .as_bytes()
                .to_vec(),
        );
        parts.insert(
            "word/footnotes.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:footnote w:id="1"><w:p><w:r><w:t>见巴迪欧《爱的多重奏》。</w:t></w:r></w:p></w:footnote>
</w:footnotes>"#
                .as_bytes()
                .to_vec(),
        );
        parts.insert(
            "word/document.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    <w:p><w:pPr><w:pStyle w:val="ChapterTitle"/></w:pPr><w:r><w:t>爱</w:t></w:r><w:r><w:t>的</w:t></w:r><w:r><w:t>阐释</w:t></w:r></w:p>
    <w:p><w:r><w:t>这是一段严格遵循</w:t></w:r><w:r><w:t>首行缩进两字符与宋体小四号的正文</w:t></w:r><w:r><w:footnoteReference w:id="1"/></w:r><w:r><w:t>。</w:t></w:r></w:p>
    <w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1800" w:bottom="1440" w:left="1800"/></w:sectPr>
  </w:body>
</w:document>"#
                .as_bytes()
                .to_vec(),
        );
        let raw = crate::opc::zip_parts(&parts).expect("zip");
        let pkg = Package::read(&raw).expect("read");
        let imported = pkg.import_to_can_markdown().expect("import");
        assert_eq!(imported.default_font_family.as_deref(), Some("宋体"));
        assert_eq!(imported.default_font_size_pt, Some(12.0));
        assert_eq!(imported.margin_left_pt, Some(90.0));
        assert!(!imported.markdown.contains("****"));
        assert!(imported.markdown.contains("爱的阐释"));
        assert!(imported.markdown.contains("align=center"));
        assert!(imported.markdown.contains("font-family:黑体"));
        assert!(imported.markdown.contains("font-size:16pt"));
        assert!(imported.markdown.contains("font-family:宋体"));
        assert!(imported.markdown.contains("font-size:12pt"));
        assert!(imported.markdown.contains("linept=22.0"));
        assert!(imported.markdown.contains("first=480"));
        assert!(imported.markdown.contains("[^1]: 见巴迪欧《爱的多重奏》。"));
    }

    #[test]
    fn preserves_cover_black_and_crimson_blocks_borders_sectpr_and_compact_paragraphs() {
        let mut parts = BTreeMap::new();
        parts.insert(
            "[Content_Types].xml".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
</Types>"#
                .to_vec(),
        );
        parts.insert(
            "_rels/.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/_rels/document.xml.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/styles.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:style w:type="character" w:styleId="StrongHead">
    <w:name w:val="StrongHead"/>
    <w:rPr><w:b/><w:rFonts w:eastAsia="黑体"/></w:rPr>
  </w:style>
</w:styles>"#
                .as_bytes()
                .to_vec(),
        );
        parts.insert(
            "word/document.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    <w:p>
      <w:pPr><w:jc w:val="center"/><w:pBdr><w:bottom w:val="single" w:sz="12"/></w:pBdr></w:pPr>
      <w:r><w:rPr><w:highlight w:val="black"/><w:color w:val="auto"/><w:sz w:val="44"/></w:rPr><w:t>博雅通识教材编辑纲领</w:t></w:r>
    </w:p>
    <w:p>
      <w:pPr><w:jc w:val="center"/></w:pPr>
      <w:r><w:rPr><w:shd w:val="clear" w:fill="7B1113"/><w:color w:val="auto"/></w:rPr><w:t>博雅精专</w:t></w:r>
    </w:p>
    <w:p>
      <w:pPr><w:jc w:val="center"/><w:sectPr/></w:pPr>
      <w:r><w:t>20260815</w:t></w:r>
    </w:p>
    <w:p>
      <w:pPr><w:jc w:val="right"/></w:pPr>
      <w:r><w:rPr><w:shd w:val="solid" w:color="000000" w:fill="auto"/></w:rPr><w:t>博雅通识 | 教育总论</w:t></w:r>
    </w:p>
    <w:p>
      <w:r><w:rPr><w:rStyle w:val="StrongHead"/></w:rPr><w:t>博雅专精</w:t></w:r>
    </w:p>
    <w:p><w:r><w:t>博者，致广大也。</w:t></w:r></w:p>
    <w:p><w:r><w:t>专者，术业之攻也。</w:t></w:r></w:p>
  </w:body>
</w:document>"#
                .as_bytes()
                .to_vec(),
        );
        let raw = crate::opc::zip_parts(&parts).expect("zip");
        let pkg = Package::read(&raw).expect("read");
        let imported = pkg.import_to_can_markdown().expect("import");
        assert!(imported
            .markdown
            .contains("color:#FFFFFF;background-color:#000000"));
        assert!(imported
            .markdown
            .contains("color:#FFFFFF;background-color:#7B1113"));
        assert!(imported.markdown.contains("bdr=b:1.50:000000"));
        assert!(imported.markdown.contains("\n::pagebreak\n"));
        assert!(imported
            .markdown
            .contains("**<span style=\"font-family:黑体\">博雅专精</span>**"));
        // Normal consecutive paragraphs must not have double blank lines inserted between them
        assert!(imported
            .markdown
            .contains("博者，致广大也。\n专者，术业之攻也。"));
        assert!(!imported.markdown.contains("\n\n"));
    }

    #[test]
    fn resolves_theme_colors_hsl_tint_shade_pct_shading_w14_textfill_and_inherited_dark_ink() {
        let mut parts = BTreeMap::new();
        parts.insert(
            "[Content_Types].xml".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
  <Override PartName="/word/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>
</Types>"#
                .to_vec(),
        );
        parts.insert(
            "_rels/.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/_rels/document.xml.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="theme/theme1.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/theme/theme1.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Custom">
  <a:themeElements>
    <a:clrScheme name="Custom">
      <a:dk1><a:sysClr val="windowText" lastClr="000000"/></a:dk1>
      <a:lt1><a:sysClr val="window" lastClr="FFFFFF"/></a:lt1>
      <a:accent1><a:srgbClr val="2F5597"/></a:accent1>
      <a:accent2><a:srgbClr val="C00000"/></a:accent2>
    </a:clrScheme>
  </a:themeElements>
</a:theme>"#
                .as_bytes()
                .to_vec(),
        );
        parts.insert(
            "word/styles.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
    <w:name w:val="Normal"/>
    <w:rPr><w:color w:val="0F1115"/></w:rPr>
  </w:style>
</w:styles>"#
                .as_bytes()
                .to_vec(),
        );
        parts.insert(
            "word/document.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml">
  <w:body>
    <w:p><w:r><w:rPr><w:shd w:val="clear" w:fill="7B1113"/></w:rPr><w:t>深红底自动反白</w:t></w:r></w:p>
    <w:p><w:r><w:rPr><w:color w:val="0F1115"/><w:highlight w:val="black"/></w:rPr><w:t>显式暗墨落黑底反白</w:t></w:r></w:p>
    <w:p><w:r><w:rPr><w:color w:val="auto" w:themeColor="accent2" w:themeShade="80"/></w:rPr><w:t>主题暗红</w:t></w:r></w:p>
    <w:p><w:r><w:rPr><w:shd w:val="pct25" w:color="000000" w:fill="FFFFFF"/></w:rPr><w:t>灰底纹</w:t></w:r></w:p>
    <w:p><w:r><w:rPr><w:color w:val="000000"/><w14:textFill><w14:solidFill><w14:srgbClr w14:val="8B0000"/></w14:solidFill></w14:textFill></w:rPr><w:t>现代字色</w:t></w:r></w:p>
    <w:p><w:pPr><w:shd w:val="clear" w:fill="7B1113"/></w:pPr><w:r><w:rPr><w:highlight w:val="none"/></w:rPr><w:t>清除继承底纹</w:t></w:r></w:p>
  </w:body>
</w:document>"#
                .as_bytes()
                .to_vec(),
        );
        let raw = crate::opc::zip_parts(&parts).expect("zip");
        let pkg = Package::read(&raw).expect("read");
        let imported = pkg.import_to_can_markdown().expect("import");
        // 1. Inherited Normal #0F1115 on dark crimson #7B1113 must auto-contrast to #FFFFFF
        assert!(imported
            .markdown
            .contains("color:#FFFFFF;background-color:#7B1113\">深红底自动反白"));
        // 1b. Explicit run #0F1115 on black highlight must also auto-contrast to #FFFFFF
        assert!(imported
            .markdown
            .contains("color:#FFFFFF;background-color:#000000\">显式暗墨落黑底反白"));
        // 2. accent2 (#C00000) shaded by 0x80 (~50.2%) -> #600000
        assert!(imported.markdown.contains("color:#600000\">主题暗红"));
        // 3. pct25 black over white -> #BFBFBF
        assert!(imported
            .markdown
            .contains("background-color:#BFBFBF\">灰底纹"));
        // 4. w14:textFill #8B0000 overrides legacy w:color #000000
        assert!(imported.markdown.contains("color:#8B0000\">现代字色"));
        // 5. highlight="none" clears inherited paragraph shading
        assert!(imported.markdown.contains("清除继承底纹"));
        assert!(!imported
            .markdown
            .contains("background-color:#7B1113\">清除继承底纹"));
    }

    #[test]
    fn imports_paragraph_box_borders_merged_tables_textboxes_omml_and_section_grid() {
        let mut parts = BTreeMap::new();
        parts.insert(
            "[Content_Types].xml".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>
</Types>"#
                .to_vec(),
        );
        parts.insert(
            "_rels/.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/_rels/document.xml.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/footer1.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:p><w:r><w:t>博雅通识系列教材</w:t></w:r></w:p>
</w:ftr>"#
                .as_bytes()
                .to_vec(),
        );
        parts.insert(
            "word/document.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"
            xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">
  <w:body>
    <w:p>
      <w:pPr>
        <w:shd w:val="clear" w:fill="1E3A5F"/>
        <w:pBdr><w:left w:val="single" w:sz="24" w:color="7B1113"/><w:bottom w:val="single" w:sz="12" w:color="000000"/></w:pBdr>
      </w:pPr>
      <w:r><w:t>整行深蓝底纹与左红底黑边框</w:t></w:r>
    </w:p>
    <w:tbl>
      <w:tblPr><w:tblBorders><w:top w:val="single" w:color="445566"/></w:tblBorders></w:tblPr>
      <w:tblGrid><w:gridCol w:w="2400"/><w:gridCol w:w="7200"/></w:tblGrid>
      <w:tr>
        <w:tc><w:tcPr><w:gridSpan w:val="2"/><w:shd w:val="clear" w:fill="E9ECEF"/></w:tcPr><w:p><w:r><w:t>合并表头</w:t></w:r></w:p></w:tc>
      </w:tr>
      <w:tr>
        <w:tc><w:tcPr><w:vMerge w:val="restart"/></w:tcPr><w:p><w:r><w:t>跨行类目</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>第一项</w:t></w:r></w:p></w:tc>
      </w:tr>
      <w:tr>
        <w:tc><w:tcPr><w:vMerge/></w:tcPr><w:p/></w:tc>
        <w:tc><w:p><w:r><w:t>第二项</w:t></w:r></w:p></w:tc>
      </w:tr>
    </w:tbl>
    <w:p>
      <w:r><w:t>公式：</w:t></w:r>
      <m:oMath><m:f><m:num><m:r><m:t>a</m:t></m:r></m:num><m:den><m:r><m:t>b</m:t></m:r></m:den></m:f></m:oMath>
    </w:p>
    <w:p>
      <mc:AlternateContent>
        <mc:Choice><w:drawing><w:txbxContent><w:p><w:r><w:t>浮动文本框正文</w:t></w:r></w:p></w:txbxContent></w:drawing></mc:Choice>
        <mc:Fallback><w:pict><w:txbxContent><w:p><w:r><w:t>重复回退文本</w:t></w:r></w:p></w:txbxContent></w:pict></mc:Fallback>
      </mc:AlternateContent>
    </w:p>
    <w:sectPr>
      <w:titlePg/>
      <w:docGrid w:type="lines" w:linePitch="312"/>
    </w:sectPr>
  </w:body>
</w:document>"#
                .as_bytes()
                .to_vec(),
        );
        let raw = crate::opc::zip_parts(&parts).expect("zip");
        let pkg = Package::read(&raw).expect("read");
        let imported = pkg.import_to_can_markdown().expect("import");
        assert!(imported.different_first_page);
        assert_eq!(imported.footer_text.as_deref(), Some("博雅通识系列教材"));
        assert!((imported.doc_grid_line_pitch_pt.unwrap_or(0.0) - 15.6).abs() < 0.05);
        assert!(imported.markdown.contains("pbg=1E3A5F"));
        assert!(imported
            .markdown
            .contains("bdr=b:1.50:000000,l:3.00:7B1113"));
        assert!(imported
            .markdown
            .contains("color:#FFFFFF\">整行深蓝底纹与左红底黑边框"));
        assert!(imported.markdown.contains(
            "<!-- can:tbl cols=25.0,75.0;bdr=445566;cells=0,0:2:1:E9ECEF|1,0:1:2:|2,0:1:0: -->"
        ));
        assert!(imported.markdown.contains("公式：(a)/(b)"));
        assert!(imported.markdown.contains("浮动文本框正文"));
        assert!(!imported.markdown.contains("重复回退文本"));
    }

    #[test]
    fn suppresses_cached_page_number_footer_and_preserves_hanging_indent() {
        let mut parts = BTreeMap::new();
        parts.insert(
            "[Content_Types].xml".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>
</Types>"#
                .to_vec(),
        );
        parts.insert(
            "_rels/.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/_rels/document.xml.rels".into(),
            br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>
</Relationships>"#
                .to_vec(),
        );
        parts.insert(
            "word/footer1.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:p>
    <w:r><w:fldChar w:fldCharType="begin"/></w:r>
    <w:r><w:instrText> PAGE </w:instrText></w:r>
    <w:r><w:fldChar w:fldCharType="separate"/></w:r>
    <w:r><w:t>11</w:t></w:r>
    <w:r><w:fldChar w:fldCharType="end"/></w:r>
  </w:p>
</w:ftr>"#
                .as_bytes()
                .to_vec(),
        );
        parts.insert(
            "word/document.xml".into(),
            r#"<?xml version="1.0" encoding="UTF-8"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    <w:p>
      <w:pPr><w:ind w:left="420" w:hanging="420"/></w:pPr>
      <w:r><w:t>1. 型態邏輯概念涵義</w:t></w:r>
    </w:p>
  </w:body>
</w:document>"#
                .as_bytes()
                .to_vec(),
        );
        let raw = crate::opc::zip_parts(&parts).expect("zip");
        let pkg = Package::read(&raw).expect("read");
        let imported = pkg.import_to_can_markdown().expect("import");
        assert!(
            imported.footer_text.is_none(),
            "cached PAGE field digit should not become static footer: {:?}",
            imported.footer_text
        );
        assert!(imported.markdown.contains("hang=420;left=420"));
    }
}
