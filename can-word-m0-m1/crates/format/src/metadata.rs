use crate::Error;
use std::collections::BTreeMap;
use yaml_rust2::{
    parser::{Event, Parser},
    yaml::Hash,
    Yaml, YamlLoader,
};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Metadata {
    pub page: Page,
    pub styles: BTreeMap<String, Style>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Page {
    pub width: i64,
    pub height: i64,
    pub margin: [i64; 4],
    pub landscape: bool,
}

impl Default for Page {
    fn default() -> Self {
        Self {
            width: 210 * 36000,
            height: 297 * 36000,
            margin: [25 * 36000; 4],
            landscape: false,
        }
    }
}

impl Page {
    pub fn text_width(&self) -> i64 {
        self.width - self.margin[1] - self.margin[3]
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Style {
    pub based_on: Option<String>,
    pub font: Option<String>,
    pub east_asia_font: Option<String>,
    pub font_size: Option<i64>,
    pub space_after: Option<i64>,
    pub line_height: Option<i64>,
    pub bold: Option<bool>,
    pub italic: Option<bool>,
    pub keep_with_next: Option<bool>,
}

pub(crate) fn parse(source: &str) -> Result<(Metadata, usize), Error> {
    let Some(open) = source.lines().next().filter(|line| *line == "---") else {
        return Ok((Metadata::default(), 0));
    };
    let start = open.len() + if source.starts_with("---\r\n") { 2 } else { 1 };
    if start > source.len() {
        return Ok((Metadata::default(), 0));
    }
    let mut end = start;
    for line in source[start..].split_inclusive('\n') {
        if line.trim_end_matches(['\r', '\n']) == "---" {
            if end - start > 65536 {
                return Err(Error::new("YAML front matter exceeds size limit"));
            }
            let data = read_yaml(&source[start..end]).map_err(|error| error.at(start..end))?;
            return Ok(match data {
                Some(data) => (data, end + line.len()),
                None => (Metadata::default(), 0),
            });
        }
        end += line.len();
    }
    Ok((Metadata::default(), 0))
}

fn read_yaml(source: &str) -> Result<Option<Metadata>, Error> {
    let invalid =
        |error: yaml_rust2::scanner::ScanError| Error::new(format!("invalid YAML: {error}"));
    let mut parser = Parser::new_from_str(source);
    let mut depth = 0;
    loop {
        match parser.next_token().map_err(invalid)?.0 {
            Event::Alias(_)
            | Event::Scalar(_, _, 1.., _)
            | Event::Scalar(_, _, _, Some(_))
            | Event::MappingStart(1.., _)
            | Event::MappingStart(_, Some(_))
            | Event::SequenceStart(1.., _)
            | Event::SequenceStart(_, Some(_)) => {
                return Err(Error::new(
                    "YAML anchors, aliases and explicit tags are unsupported",
                ));
            }
            Event::MappingStart(..) | Event::SequenceStart(..) => {
                depth += 1;
                if depth > 16 {
                    return Err(Error::new("YAML nesting limit exceeded"));
                }
            }
            Event::MappingEnd | Event::SequenceEnd => depth -= 1,
            Event::StreamEnd => break,
            _ => {}
        }
    }
    let docs = YamlLoader::load_from_str(source).map_err(invalid)?;
    let root = match docs.as_slice() {
        [root] if root.as_hash().is_some() => root,
        [] | [_] => return Ok(None),
        _ => return Err(Error::new("one YAML mapping required")),
    };
    let fields = mapping(root, &["can-format", "page", "styles"])?;
    if let Some(value) = field(fields, "can-format") {
        if value.as_str() != Some("0.1") {
            return Err(Error::new("unsupported format version; expected \"0.1\""));
        }
    }
    let page = field(fields, "page")
        .map(page)
        .transpose()?
        .unwrap_or_default();
    let styles = field(fields, "styles")
        .map(styles)
        .transpose()?
        .unwrap_or_default();
    Ok(Some(Metadata { page, styles }))
}

fn field<'a>(map: &'a Hash, key: &str) -> Option<&'a Yaml> {
    map.get(&Yaml::String(key.to_owned()))
}

fn mapping<'a>(value: &'a Yaml, keys: &[&str]) -> Result<&'a Hash, Error> {
    let map = value
        .as_hash()
        .ok_or_else(|| Error::new("expected YAML mapping"))?;
    for key in map.keys() {
        let name = key
            .as_str()
            .ok_or_else(|| Error::new("YAML attribute must be a string"))?;
        if !keys.contains(&name) {
            return Err(Error::new(format!("unsupported YAML attribute {name}")));
        }
    }
    Ok(map)
}

fn string(value: &Yaml) -> Result<&str, Error> {
    value
        .as_str()
        .ok_or_else(|| Error::new("expected YAML string"))
}

fn boolean(value: &Yaml) -> Result<bool, Error> {
    value
        .as_bool()
        .ok_or_else(|| Error::new("expected YAML boolean"))
}

fn dimension(value: &Yaml) -> Result<i64, Error> {
    length(string(value)?)
}

pub fn length(value: &str) -> Result<i64, Error> {
    for (unit, factor) in [
        ("mm", 36000.0),
        ("cm", 360000.0),
        ("in", 914400.0),
        ("pt", 12700.0),
    ] {
        if let Some(value) = value.strip_suffix(unit) {
            if let Ok(amount) = value.parse::<f64>() {
                let scaled = amount * factor;
                if scaled.is_finite() && (0.0..=100_000_000.0).contains(&scaled) {
                    return Ok(scaled.round() as i64);
                }
            }
        }
    }
    Err(Error::new(
        "expected a bounded nonnegative length with unit mm, cm, in or pt",
    ))
}

fn page(value: &Yaml) -> Result<Page, Error> {
    let map = mapping(value, &["size", "width", "height", "margin", "orientation"])?;
    let mut page = Page::default();
    match field(map, "size").map(string).transpose()?.unwrap_or("A4") {
        "A4" | "Letter" if field(map, "width").is_some() || field(map, "height").is_some() => {
            return Err(Error::new("explicit dimensions require custom page size"));
        }
        "A4" => {}
        "Letter" => {
            page.width = 7_772_400;
            page.height = 10_058_400;
        }
        "custom" => {
            page.width = dimension(
                field(map, "width").ok_or_else(|| Error::new("custom page width missing"))?,
            )?;
            page.height = dimension(
                field(map, "height").ok_or_else(|| Error::new("custom page height missing"))?,
            )?;
        }
        _ => return Err(Error::new("unsupported page size")),
    }
    match field(map, "orientation")
        .map(string)
        .transpose()?
        .unwrap_or("portrait")
    {
        "portrait" => {}
        "landscape" => {
            page.landscape = true;
            std::mem::swap(&mut page.width, &mut page.height);
        }
        _ => return Err(Error::new("unsupported page orientation")),
    }
    if let Some(margins) = field(map, "margin") {
        let Some([top, right, bottom, left]) = margins.as_vec().map(Vec::as_slice) else {
            return Err(Error::new("page margin requires four lengths"));
        };
        page.margin = [
            dimension(top)?,
            dimension(right)?,
            dimension(bottom)?,
            dimension(left)?,
        ];
    }
    if page.text_width() < 635
        || page.height - page.margin[0] - page.margin[2] < 635
        || page.width > 20_116_800
        || page.height > 20_116_800
    {
        return Err(Error::new("invalid or unsupported page area"));
    }
    Ok(page)
}

fn styles(value: &Yaml) -> Result<BTreeMap<String, Style>, Error> {
    let map = value
        .as_hash()
        .ok_or_else(|| Error::new("styles must be a mapping"))?;
    let mut styles = BTreeMap::new();
    for (id, value) in map {
        let id = string(id)?;
        if id != "Normal" && !heading_style(id) {
            return Err(Error::new(format!("unsupported named style {id}")));
        }
        let map = mapping(
            value,
            &[
                "based-on",
                "font-family",
                "font-size",
                "space-after",
                "line-height",
                "bold",
                "italic",
                "keep-with-next",
            ],
        )?;
        let mut style = Style {
            based_on: field(map, "based-on")
                .map(string)
                .transpose()?
                .map(str::to_owned),
            font_size: field(map, "font-size").map(dimension).transpose()?,
            space_after: field(map, "space-after").map(dimension).transpose()?,
            bold: field(map, "bold").map(boolean).transpose()?,
            italic: field(map, "italic").map(boolean).transpose()?,
            keep_with_next: field(map, "keep-with-next").map(boolean).transpose()?,
            ..Style::default()
        };
        if style
            .font_size
            .is_some_and(|size| !(12_700..=20_802_600).contains(&size))
        {
            return Err(Error::new("font size outside supported range"));
        }
        if let Some(value) = field(map, "line-height") {
            let factor = value
                .as_f64()
                .or_else(|| value.as_i64().map(|v| v as f64))
                .ok_or_else(|| Error::new("line-height requires a number"))?;
            if !factor.is_finite() || !(0.05..=20.0).contains(&factor) {
                return Err(Error::new("line-height outside supported range"));
            }
            style.line_height = Some((factor * 240.0).round() as i64);
        }
        if let Some(value) = field(map, "font-family") {
            match value.as_vec().map(Vec::as_slice) {
                Some([latin]) => style.font = Some(string(latin)?.to_owned()),
                Some([latin, east_asian]) => {
                    style.font = Some(string(latin)?.to_owned());
                    style.east_asia_font = Some(string(east_asian)?.to_owned());
                }
                _ => {
                    return Err(Error::new(
                        "font-family requires one font or a Latin/CJK pair",
                    ))
                }
            }
        }
        styles.insert(id.to_owned(), style);
    }
    for id in styles.keys() {
        let mut cursor = Some(id.as_str());
        let mut visited = std::collections::BTreeSet::new();
        while let Some(id) = cursor {
            if !visited.insert(id) {
                return Err(Error::new("cyclic style inheritance"));
            }
            if id != "Normal" && !heading_style(id) {
                return Err(Error::new("unknown parent style"));
            }
            cursor = styles
                .get(id)
                .and_then(|style| style.based_on.as_deref())
                .or(if id == "Normal" { None } else { Some("Normal") });
        }
    }
    Ok(styles)
}

fn heading_style(id: &str) -> bool {
    matches!(
        id,
        "Heading1" | "Heading2" | "Heading3" | "Heading4" | "Heading5" | "Heading6"
    )
}
