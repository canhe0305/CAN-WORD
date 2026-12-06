//! In-process C-ABI bridge exposing Rust can-format, can-layout, and can-ooxml to native shells.
use can_format::{Document, Inline, Kind, MAX_MARKDOWN};
use can_layout::layout_document;
use can_ooxml::{Package, MAX_PACKAGE};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{
    ffi::{CStr, CString},
    fmt::Write as _,
    fs,
    os::raw::c_char,
    path::Path,
    time::Instant,
};

fn into_c_string(value: serde_json::Value) -> *mut c_char {
    let text = value.to_string();
    CString::new(text)
        .unwrap_or_else(|_| CString::new(r#"{"ok":false,"error":"nul byte in json"}"#).unwrap())
        .into_raw()
}

unsafe fn read_c_str<'a>(ptr: *const c_char) -> Result<&'a str, &'static str> {
    if ptr.is_null() {
        return Err("null pointer");
    }
    CStr::from_ptr(ptr).to_str().map_err(|_| "invalid utf-8")
}

/// # Safety
/// `md_utf8` must be a valid, NUL-terminated UTF-8 C string (or null, which returns an error JSON).
#[no_mangle]
pub unsafe extern "C" fn can_engine_analyze_markdown(md_utf8: *const c_char) -> *mut c_char {
    let started = Instant::now();
    let source = match read_c_str(md_utf8) {
        Ok(s) => s,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e })),
    };
    let doc = match Document::parse(source) {
        Ok(d) => d,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e.to_string() })),
    };
    let plan = layout_document(&doc);
    let headings: Vec<_> = doc
        .blocks
        .iter()
        .filter_map(|b| match &b.kind {
            Kind::Heading(level, inlines) => {
                let title: String = inlines
                    .iter()
                    .filter_map(|i| match i {
                        Inline::Text(t, _) => Some(t.as_str()),
                        _ => None,
                    })
                    .collect();
                Some(json!({ "level": level, "title": title, "byteStart": b.range.start }))
            }
            _ => None,
        })
        .collect();
    let chars = source.chars().count();
    let non_ws = source.chars().filter(|c| !c.is_whitespace()).count();
    let elapsed_us = started.elapsed().as_micros() as u64;
    into_c_string(json!({
        "ok": true,
        "elapsedUs": elapsed_us,
        "bytes": source.len(),
        "chars": chars,
        "nonWhitespaceChars": non_ws,
        "blocks": doc.blocks.len(),
        "headings": headings,
        "layout": plan
    }))
}

/// # Safety
/// All pointer arguments must be valid, NUL-terminated UTF-8 C strings.
#[no_mangle]
pub unsafe extern "C" fn can_engine_export_docx(
    md_utf8: *const c_char,
    assets_root: *const c_char,
    out_docx: *const c_char,
) -> *mut c_char {
    let started = Instant::now();
    let source = match read_c_str(md_utf8) {
        Ok(s) => s,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e })),
    };
    let root_str = match read_c_str(assets_root) {
        Ok(s) => s,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e })),
    };
    let out_str = match read_c_str(out_docx) {
        Ok(s) => s,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e })),
    };
    let doc = match Document::parse(source) {
        Ok(d) => d,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e.to_string() })),
    };
    let root = Path::new(root_str);
    let template_bytes = [
        root.join(".can").join("original.docx"),
        root.parent()
            .map(|p| p.join(".can").join("original.docx"))
            .unwrap_or_default(),
    ]
    .into_iter()
    .find(|p| p.is_file())
    .and_then(|p| fs::read(p).ok());

    let raw = match can_ooxml::generate_with_template(&doc, template_bytes.as_deref(), |rel| {
        let target = root.join(rel);
        fs::read(&target)
            .map_err(|err| format!("failed to read asset {}: {err}", rel.display()).into())
    }) {
        Ok(bytes) => bytes,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e.to_string() })),
    };
    if let Err(e) = fs::write(out_str, &raw) {
        return into_c_string(json!({ "ok": false, "error": e.to_string() }));
    }
    let elapsed_us = started.elapsed().as_micros() as u64;
    into_c_string(json!({
        "ok": true,
        "bytes": raw.len(),
        "elapsedUs": elapsed_us
    }))
}

fn sha256_hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(64);
    for byte in Sha256::digest(bytes) {
        let _ = write!(out, "{byte:02x}");
    }
    out
}

/// # Safety
/// `docx_path` and `out_project_dir` must be valid, NUL-terminated UTF-8 C strings.
#[no_mangle]
pub unsafe extern "C" fn can_engine_import_docx(
    docx_path: *const c_char,
    out_project_dir: *const c_char,
) -> *mut c_char {
    let started = Instant::now();
    let src_str = match read_c_str(docx_path) {
        Ok(s) => s,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e })),
    };
    let out_str = match read_c_str(out_project_dir) {
        Ok(s) => s,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e })),
    };
    let raw = match fs::read(src_str) {
        Ok(bytes) if bytes.len() <= MAX_PACKAGE => bytes,
        Ok(_) => return into_c_string(json!({ "ok": false, "error": "DOCX exceeds size limit" })),
        Err(e) => return into_c_string(json!({ "ok": false, "error": e.to_string() })),
    };
    let package = match Package::read(&raw) {
        Ok(p) => p,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e.to_string() })),
    };
    let imported = match package.import_to_can_markdown() {
        Ok(p) => p,
        Err(e) => return into_c_string(json!({ "ok": false, "error": e.to_string() })),
    };
    let markdown = imported.markdown;
    if markdown.len() > MAX_MARKDOWN {
        return into_c_string(json!({ "ok": false, "error": "projected Markdown exceeds limit" }));
    }
    let project = Path::new(out_str);
    if let Err(e) = fs::create_dir_all(project.join(".can")) {
        return into_c_string(json!({ "ok": false, "error": e.to_string() }));
    }
    if !imported.assets.is_empty() {
        if let Err(e) = fs::create_dir_all(project.join("assets")) {
            return into_c_string(json!({ "ok": false, "error": e.to_string() }));
        }
        for (rel, bytes) in &imported.assets {
            let dest = project.join(rel);
            if let Some(parent) = dest.parent() {
                if let Err(e) = fs::create_dir_all(parent) {
                    return into_c_string(json!({ "ok": false, "error": e.to_string() }));
                }
            }
            if let Err(e) = fs::write(&dest, bytes) {
                return into_c_string(json!({ "ok": false, "error": e.to_string() }));
            }
        }
    }
    let md_path = project.join("document.md");
    if let Err(e) = fs::write(&md_path, markdown.as_bytes()) {
        return into_c_string(json!({ "ok": false, "error": e.to_string() }));
    }
    if let Err(e) = fs::write(project.join(".can").join("original.docx"), &raw) {
        return into_c_string(json!({ "ok": false, "error": e.to_string() }));
    }
    let source_hash = sha256_hex(&raw);
    let elapsed_us = started.elapsed().as_micros() as u64;
    into_c_string(json!({
        "ok": true,
        "sourceHash": source_hash,
        "markdownPath": md_path.to_string_lossy(),
        "assets": imported.assets.len(),
        "landscape": imported.landscape,
        "pageWidthPt": imported.page_width_pt,
        "pageHeightPt": imported.page_height_pt,
        "marginLeftPt": imported.margin_left_pt,
        "marginRightPt": imported.margin_right_pt,
        "marginTopPt": imported.margin_top_pt,
        "marginBottomPt": imported.margin_bottom_pt,
        "defaultFontFamily": imported.default_font_family,
        "defaultFontSizePt": imported.default_font_size_pt,
        "headerText": imported.header_text,
        "footerText": imported.footer_text,
        "differentFirstPage": imported.different_first_page,
        "docGridLinePitchPt": imported.doc_grid_line_pitch_pt,
        "elapsedUs": elapsed_us
    }))
}

/// # Safety
/// `ptr` must be null or a pointer previously returned by a `can_engine_*` function and not yet freed.
#[no_mangle]
pub unsafe extern "C" fn can_engine_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn analyze_returns_a4_layout_and_timing() {
        let md = CString::new("# 标题\n\n正文内容。\n\n::pagebreak\n\n第二页。").unwrap();
        let ptr = unsafe { can_engine_analyze_markdown(md.as_ptr()) };
        assert!(!ptr.is_null());
        let text = unsafe { CStr::from_ptr(ptr).to_str().unwrap().to_owned() };
        unsafe { can_engine_free_string(ptr) };
        let parsed: serde_json::Value = serde_json::from_str(&text).unwrap();
        assert_eq!(parsed["ok"], true);
        assert_eq!(parsed["layout"]["pageCount"], 2);
        assert_eq!(parsed["headings"][0]["title"], "标题");
    }

    #[test]
    fn export_and_import_docx_roundtrip_in_process() {
        let dir = std::env::temp_dir().join(format!("can-ffi-rt-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let docx_path = dir.join("sample.docx");
        let project_dir = dir.join("proj.canword");

        let md = CString::new(
            "<!-- can:p align=center;line=360 -->\n# 标题一\n\n第一段<span style=\"color:#C00000;background-color:#FFFF00;text-decoration:underline\">高亮红字</span>正文。\n\n| 列A | 列B |\n| --- | --- |\n| 值1 | 值2 |\n\n::pagebreak\n\n第二页内容。",
        )
        .unwrap();
        let root = CString::new(dir.to_string_lossy().as_ref()).unwrap();
        let out_docx = CString::new(docx_path.to_string_lossy().as_ref()).unwrap();
        let exp_ptr =
            unsafe { can_engine_export_docx(md.as_ptr(), root.as_ptr(), out_docx.as_ptr()) };
        let exp_str = unsafe { CStr::from_ptr(exp_ptr).to_str().unwrap().to_owned() };
        unsafe { can_engine_free_string(exp_ptr) };
        let exp_json: serde_json::Value = serde_json::from_str(&exp_str).unwrap();
        assert_eq!(exp_json["ok"], true);

        let proj_c = CString::new(project_dir.to_string_lossy().as_ref()).unwrap();
        let imp_ptr = unsafe { can_engine_import_docx(out_docx.as_ptr(), proj_c.as_ptr()) };
        let imp_str = unsafe { CStr::from_ptr(imp_ptr).to_str().unwrap().to_owned() };
        unsafe { can_engine_free_string(imp_ptr) };
        let imp_json: serde_json::Value = serde_json::from_str(&imp_str).unwrap();
        assert_eq!(imp_json["ok"], true);
        assert_eq!(imp_json["sourceHash"].as_str().unwrap().len(), 64);

        let projected = fs::read_to_string(project_dir.join("document.md")).unwrap();
        assert!(!projected.contains("::opaque"));
        assert!(projected.contains("# ") && projected.contains("标题一"));
        assert!(projected.contains("align=center"));
        assert!(projected.contains("#C00000"));
        assert!(projected.contains("#FFFF00"));
        assert!(projected.contains("| 列A | 列B |"));
        assert!(projected.contains("::pagebreak"));
        assert!(projected.contains("第二页内容。"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn template_preserving_roundtrip_retains_pbg_pbdr_and_merged_table() {
        let dir = std::env::temp_dir().join(format!("can-ffi-tpl-rt-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        let src_docx = dir.join("source.docx");
        let proj_dir = dir.join("proj.canword");
        let out_docx = dir.join("reexported.docx");

        let md_init = CString::new(
            "<!-- can:p align=center;pbg=1E3A5F;bdr=b:1.50:000000,l:3.00:7B1113 -->\n# 封面总纲\n\n<!-- can:tbl cols=30.0,70.0;bdr=445566;cells=0,0:2:1:E9ECEF|1,0:1:2:|2,0:1:0: -->\n| 合并表头 |  |\n| --- | --- |\n| 跨行 | 第一项 |\n|  | 第二项 |",
        )
        .unwrap();
        let root_c = CString::new(dir.to_string_lossy().as_ref()).unwrap();
        let src_c = CString::new(src_docx.to_string_lossy().as_ref()).unwrap();
        let ptr1 =
            unsafe { can_engine_export_docx(md_init.as_ptr(), root_c.as_ptr(), src_c.as_ptr()) };
        let res1 = unsafe { CStr::from_ptr(ptr1).to_str().unwrap().to_owned() };
        unsafe { can_engine_free_string(ptr1) };
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&res1).unwrap()["ok"],
            true
        );

        let proj_c = CString::new(proj_dir.to_string_lossy().as_ref()).unwrap();
        let ptr2 = unsafe { can_engine_import_docx(src_c.as_ptr(), proj_c.as_ptr()) };
        let res2 = unsafe { CStr::from_ptr(ptr2).to_str().unwrap().to_owned() };
        unsafe { can_engine_free_string(ptr2) };
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&res2).unwrap()["ok"],
            true
        );

        let imported_md = fs::read_to_string(proj_dir.join("document.md")).unwrap();
        assert!(imported_md.contains("pbg=1E3A5F"));
        assert!(imported_md.contains("bdr=b:1.50:000000,l:3.00:7B1113"));
        assert!(imported_md.contains("<!-- can:tbl "));

        let export_md = imported_md.replace("<!-- can:tbl ", "\n<!-- can:tbl ");
        let exp_c = CString::new(export_md).unwrap();
        let out_c = CString::new(out_docx.to_string_lossy().as_ref()).unwrap();
        let ptr3 =
            unsafe { can_engine_export_docx(exp_c.as_ptr(), proj_c.as_ptr(), out_c.as_ptr()) };
        let res3 = unsafe { CStr::from_ptr(ptr3).to_str().unwrap().to_owned() };
        unsafe { can_engine_free_string(ptr3) };
        assert_eq!(
            serde_json::from_str::<serde_json::Value>(&res3).unwrap()["ok"],
            true
        );

        let raw_out = fs::read(&out_docx).unwrap();
        let pkg_out = Package::read(&raw_out).unwrap();
        let doc_xml = std::str::from_utf8(&pkg_out.parts()["word/document.xml"]).unwrap();
        assert!(doc_xml.contains("<w:pBdr>"));
        assert!(doc_xml.contains(r#"w:color="7B1113""#));
        assert!(doc_xml.contains(r#"w:fill="1E3A5F""#));
        assert!(doc_xml.contains(r#"<w:gridSpan w:val="2"/>"#));
        assert!(doc_xml.contains(r#"<w:vMerge w:val="restart"/>"#));
        assert!(doc_xml.contains("<w:vMerge/>"));
        assert!(doc_xml.contains(r#"w:fill="E9ECEF""#));
        let _ = fs::remove_dir_all(&dir);
    }
}
