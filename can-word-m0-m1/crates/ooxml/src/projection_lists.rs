use crate::{
    opc::{xml, Package},
    original::{child, elements, Element},
    Result, W,
};
use std::collections::BTreeMap;

pub(crate) type Numbering = BTreeMap<u32, Option<u64>>;

pub(crate) fn definitions(package: &Package) -> Result<Numbering> {
    let Some(part) = package.related_part("numbering") else {
        return Ok(BTreeMap::new());
    };
    let doc = xml(part)?;
    let root = doc.root_element();
    if !root.has_tag_name((W, "numbering")) {
        return Ok(BTreeMap::new());
    }
    let levels: BTreeMap<_, _> = elements(root)
        .filter_map(|node| {
            if !node.has_tag_name((W, "abstractNum")) {
                return None;
            }
            let id = node.attribute((W, "abstractNumId"))?.parse::<u32>().ok()?;
            let [mode, level] = elements(node).collect::<Vec<_>>().try_into().ok()?;
            if !mode.has_tag_name((W, "multiLevelType"))
                || mode.attribute((W, "val")) != Some("singleLevel")
                || !level.has_tag_name((W, "lvl"))
                || level.attribute((W, "ilvl")) != Some("0")
            {
                return None;
            }
            if elements(level).any(|n| {
                n.tag_name().namespace() != Some(W)
                    || !matches!(
                        n.tag_name().name(),
                        "start" | "numFmt" | "lvlText" | "lvlJc" | "pPr"
                    )
            }) {
                return None;
            }
            let format = child(level, W, "numFmt")?.attribute((W, "val"))?;
            let symbol = child(level, W, "lvlText")?.attribute((W, "val"))?;
            let start = match (format, symbol) {
                ("bullet", "•") => None,
                ("decimal", "%1.") => {
                    let number = child(level, W, "start")?
                        .attribute((W, "val"))?
                        .parse::<u64>()
                        .ok()?;
                    if number > 999_999_999 {
                        return None;
                    }
                    Some(number)
                }
                _ => return None,
            };
            Some((id, start))
        })
        .collect();
    let mut result = BTreeMap::new();
    for node in elements(root).filter(|n| n.has_tag_name((W, "num"))) {
        if let Some((id, start)) = instance(node, &levels) {
            if result.insert(id, start).is_some() {
                return Ok(BTreeMap::new());
            }
        }
    }
    Ok(result)
}

fn instance(node: Element<'_>, levels: &Numbering) -> Option<(u32, Option<u64>)> {
    let id = node.attribute((W, "numId"))?.parse::<u32>().ok()?;
    let [reference] = elements(node).collect::<Vec<_>>().try_into().ok()?;
    if !reference.has_tag_name((W, "abstractNumId")) {
        return None;
    }
    let key = reference.attribute((W, "val"))?.parse::<u32>().ok()?;
    Some((id, *levels.get(&key)?))
}

pub(crate) fn instance_id(node: Element<'_>) -> Option<u32> {
    if !node.has_tag_name((W, "p")) {
        return None;
    }
    let props = child(node, W, "pPr")?;
    let [num] = elements(props).collect::<Vec<_>>().try_into().ok()?;
    if !num.has_tag_name((W, "numPr")) {
        return None;
    }
    let [level, id] = elements(num).collect::<Vec<_>>().try_into().ok()?;
    if !level.has_tag_name((W, "ilvl"))
        || level.attribute((W, "val")) != Some("0")
        || !id.has_tag_name((W, "numId"))
    {
        return None;
    }
    id.attribute((W, "val"))?.parse::<u32>().ok()
}
