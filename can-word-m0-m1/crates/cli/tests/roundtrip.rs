use can_ooxml::Package;
use serde_json::Value;
use std::{
    fs,
    path::{Path, PathBuf},
    process::Command,
};
use tempfile::TempDir;

fn example(path: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join(path)
}

fn command(args: &[&Path], success: bool) -> Value {
    let result = Command::new(env!("CARGO_BIN_EXE_canword"))
        .args(args)
        .output()
        .unwrap();
    assert_eq!(
        result.status.success(),
        success,
        "{}",
        String::from_utf8_lossy(&result.stdout)
    );
    assert!(
        result.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    serde_json::from_slice(&result.stdout).unwrap()
}

fn exec(operation: &str, input: &Path, dst: &Path, success: bool) -> Value {
    command(
        &[Path::new(operation), input, Path::new("--out"), dst],
        success,
    )
}

fn read(path: &Path) -> String {
    fs::read_to_string(path).unwrap()
}

fn replace_file(path: &Path, old: &str, new: &str) {
    let source = read(path);
    assert!(source.contains(old), "missing {old:?} in {source}");
    fs::write(path, source.replace(old, new)).unwrap();
}

#[test]
fn legacy_import_export_is_unchanged() {
    let temp = TempDir::new().unwrap();
    let dst = temp.path().join("out.docx");
    exec("export", &example("examples/imported"), &dst, true);
    assert_eq!(
        fs::read(dst).unwrap(),
        fs::read(example("examples/imported/.can/original.docx")).unwrap()
    );
}

#[test]
fn reference_example_roundtrip_preserves_xml_and_media() {
    let temp = TempDir::new().unwrap();
    let source = example("docs/spec-v0.3/reference-v0.1/example/document.md");
    let docx = temp.path().join("first.docx");
    let identical = temp.path().join("same.docx");
    let changed = temp.path().join("changed.docx");
    let rebuilt = temp.path().join("from-markdown.docx");
    let imported = temp.path().join("imported");
    let markdown = imported.join("document.md");

    let first = exec("new", &source, &docx, true);
    assert_eq!(first["diagnostics"][0]["lossType"], "dynamic-layout");
    let original = fs::read(&docx).unwrap();
    let before = Package::read(&original).unwrap();
    let original_xml = std::str::from_utf8(&before.parts()[before.main_part()]).unwrap();
    assert!(original_xml.contains(r#"<wp:extent cx="2592000" cy="1620000"/>"#));
    assert!(original_xml.contains(r#"distL="108000" distR="108000""#));
    assert!(original_xml.contains(r#"<w:gridSpan w:val="2"/>"#));
    assert!(original_xml.contains(r#"<w:br w:type="page"/>"#));

    let report = exec("import", &docx, &imported, true);
    assert_eq!(report["assets"][0], "assets/image-000001.png");
    assert_eq!(report["diagnostics"].as_array().unwrap().len(), 0);
    let md = read(&markdown);
    assert!(md.contains("align=\"right\""));
    assert!(md.contains("width=\"72.000000mm\""));
    assert!(md.contains("anchor=\"p-000002\""));
    assert!(md.contains("colspan=\"2\""));
    assert!(md.contains("**粗体**、*斜体*"));
    assert!(md.contains("font-family: [\"Arial\", \"Noto Sans CJK SC\"]"));
    assert_eq!(
        fs::read(imported.join("assets/image-000001.png")).unwrap(),
        before.parts()["word/media/image1.png"]
    );

    exec("export", &imported, &identical, true);
    assert_eq!(fs::read(identical).unwrap(), original);

    replace_file(
        &markdown,
        "这里是显式分页后的内容。",
        "更新后的中文 & 符号。",
    );
    let report = exec("export", &imported, &changed, true);
    assert_eq!(report["changed"], serde_json::json!(["p-000007"]));
    let after = Package::read(&fs::read(changed).unwrap()).unwrap();
    assert_eq!(
        before.parts().keys().collect::<Vec<_>>(),
        after.parts().keys().collect::<Vec<_>>()
    );
    for (name, bytes) in before.parts() {
        if name == before.main_part() {
            let expected =
                original_xml.replace("这里是显式分页后的内容。", "更新后的中文 &amp; 符号。");
            assert_eq!(after.parts()[name], expected.as_bytes());
        } else {
            assert_eq!(&after.parts()[name], bytes, "unchanged part {name}");
        }
    }
    exec("new", &markdown, &rebuilt, true);
    let after = Package::read(&fs::read(rebuilt).unwrap()).unwrap();
    let projected = after.project().unwrap().markdown();
    assert!(projected.contains("更新后的中文 \\& 符号。"));
    assert!(projected.contains(r#"width="72.000000mm""#));
    assert!(projected.contains(r#"colspan="2""#));
}

#[test]
fn blocks_opaque_asset_and_metadata_changes() {
    let temp = TempDir::new().unwrap();
    let source = example("docs/spec-v0.3/reference-v0.1/example/document.md");
    let docx = temp.path().join("first.docx");
    let imported = temp.path().join("imported");
    let out = temp.path().join("refused.docx");
    exec("new", &source, &docx, true);
    exec("import", &docx, &imported, true);
    let markdown = imported.join("document.md");
    let baseline = read(&markdown);
    replace_file(&markdown, "72.000000mm", "73.000000mm");
    exec("export", &imported, &out, false);
    fs::write(&markdown, &baseline).unwrap();
    replace_file(&markdown, "font-size: \"11pt\"", "font-size: \"14pt\"");
    exec("export", &imported, &out, false);
    fs::write(&markdown, &baseline).unwrap();
    replace_file(&markdown, "p-000002", "missing");
    exec("export", &imported, &out, false);
    fs::write(&markdown, &baseline).unwrap();
    let map = imported.join(".can/source-map.json");
    let original = read(&map);
    replace_file(&map, "\"p-000001\"", "\"changed\"");
    exec("export", &imported, &out, false);
    fs::write(&map, original).unwrap();
    fs::write(imported.join("assets/image-000001.png"), b"changed").unwrap();
    exec("export", &imported, &out, false);
    assert!(!out.exists());
}

#[test]
fn competing_exports_cannot_replace_the_winner() {
    let temp = TempDir::new().unwrap();
    let source = example("examples/imported");
    let out = temp.path().join("competing.docx");
    let spawn = || {
        Command::new(env!("CARGO_BIN_EXE_canword"))
            .arg("export")
            .arg(&source)
            .arg("--out")
            .arg(&out)
            .stdout(std::process::Stdio::piped())
            .spawn()
            .unwrap()
    };
    let a = spawn();
    let b = spawn();
    let a = a.wait_with_output().unwrap();
    let b = b.wait_with_output().unwrap();
    assert_ne!(a.status.success(), b.status.success());
    assert_eq!(
        fs::read(&out).unwrap(),
        fs::read(source.join(".can/original.docx")).unwrap()
    );
    exec("export", &source, &out, false);
    assert_eq!(
        fs::read(&out).unwrap(),
        fs::read(source.join(".can/original.docx")).unwrap()
    );
}

#[test]
fn incomplete_import_and_existing_destination_are_rejected() {
    let temp = TempDir::new().unwrap();
    let empty = temp.path().join("reserved");
    fs::create_dir(&empty).unwrap();
    let example = example("examples/example.docx");
    exec("import", &example, &empty, false);
    assert_eq!(fs::read_dir(&empty).unwrap().count(), 0);
    let project = temp.path().join("incomplete");
    exec("import", &example, &project, true);
    fs::remove_file(project.join(".can/manifest.json")).unwrap();
    let out = temp.path().join("refuse.docx");
    let report = exec("export", &project, &out, false);
    assert!(report["diagnostics"][0]["message"]
        .as_str()
        .unwrap()
        .contains("incomplete"));
    assert!(!out.exists());
}

#[cfg(unix)]
#[test]
fn rejects_symlink_assets_and_relative_traversal() {
    use std::os::unix::fs::symlink;
    let temp = TempDir::new().unwrap();
    let outside = example("docs/spec-v0.3/reference-v0.1/example/assets/work.png")
        .canonicalize()
        .unwrap();
    let md = temp.path().join("test.md");
    let out = temp.path().join("refused.docx");
    fs::create_dir(temp.path().join("assets")).unwrap();
    symlink(outside, temp.path().join("assets/escape.png")).unwrap();
    for source in [
        "![a](assets/escape.png)",
        "![a](assets/../escape.png)",
        "![a](https://example.invalid/image.png)",
    ] {
        fs::write(&md, source).unwrap();
        exec("new", &md, &out, false);
        assert!(!out.exists());
    }
}

#[test]
fn inline_png_lists_and_gfm_table_project_as_objects() {
    let temp = TempDir::new().unwrap();
    let md = temp.path().join("example.md");
    let asset = example("docs/spec-v0.3/reference-v0.1/example/assets/work.png");
    let assets = temp.path().join("assets");
    fs::create_dir(&assets).unwrap();
    fs::copy(asset, assets.join("test.png")).unwrap();
    fs::write(&md, "![测试图](assets/test.png)\n\n3. 第一项\n4. **第二项**\n\n- 另一组\n- 内容\n\n| 标题 | 右列 |\n| --- | ---: |\n| 内容 | 值 |\n").unwrap();
    let docx = temp.path().join("first.docx");
    let imported = temp.path().join("imported");
    exec("new", &md, &docx, true);
    let report = exec("import", &docx, &imported, true);
    assert_eq!(report["blocks"], 4);
    assert_eq!(report["diagnostics"], serde_json::json!([]));
    let text = read(&imported.join("document.md"));
    assert!(text.contains("wrap=\"inline\""));
    assert!(text.contains("3. 第一项\n4. **第二项**"));
    assert!(text.contains("- 另一组\n- 内容"));
    assert!(text.contains("| 标题 | 右列 |\n| --- | ---: |"));
    let same = temp.path().join("same.docx");
    exec("export", &imported, &same, true);
    assert_eq!(fs::read(same).unwrap(), fs::read(docx).unwrap());
}

#[test]
fn markdown_format_matches_docx_generation_and_is_idempotent() {
    let temp = TempDir::new().unwrap();
    let reference = example("docs/spec-v0.3/reference-v0.1/example/document.md");
    let source = temp.path().join("input.md");
    let normalized = temp.path().join("normalized.md");
    let again = temp.path().join("again.md");
    let assets = temp.path().join("assets");
    fs::create_dir(&assets).unwrap();
    fs::copy(
        reference.parent().unwrap().join("assets/work.png"),
        assets.join("work.png"),
    )
    .unwrap();
    let original = read(&reference)
        .replace("\r\n", "\n")
        .replacen("# Can.word", "#   Can.word", 1)
        .replace('\n', "\r\n");
    fs::write(&source, &original).unwrap();
    let report = exec("format", &source, &normalized, true);
    assert_eq!(report["mode"], "canonical");
    assert_eq!(report["changed"], true);
    assert_eq!(report["diagnostics"], serde_json::json!([]));
    assert_eq!(fs::read(&source).unwrap(), original.as_bytes());
    let repeated = exec("format", &normalized, &again, true);
    assert_eq!(repeated["changed"], false);
    assert_eq!(fs::read(&normalized).unwrap(), fs::read(again).unwrap());

    let a = temp.path().join("original.docx");
    let b = temp.path().join("formatted.docx");
    let docx_original = exec("new", &source, &a, true);
    let docx_formatted = exec("new", &normalized, &b, true);
    assert_eq!(docx_original["targetHash"], docx_formatted["targetHash"]);
}

#[test]
fn markdown_format_rejects_invalid_syntax_and_keeps_existing_files() {
    let temp = TempDir::new().unwrap();
    let source = temp.path().join("input.md");
    let output = temp.path().join("output.md");
    let duplicated = "<!-- can:id=p -->\n一\n\n<!-- can:id=p -->\n二\n";
    fs::write(&source, duplicated).unwrap();
    let report = exec("format", &source, &output, false);
    assert_eq!(report["mode"], "canonical");
    assert!(report["diagnostics"][0]["sourceLocation"].is_array());
    assert!(!output.exists());

    fs::write(&source, "##   标题\n").unwrap();
    fs::write(&output, "keep\n").unwrap();
    exec("format", &source, &output, false);
    exec("format", &source, &source, false);
    assert_eq!(read(&output), "keep\n");
    assert_eq!(read(&source), "##   标题\n");
}

#[test]
fn desktop_view_exposes_committed_content_and_guards_export_revision() {
    let temp = TempDir::new().unwrap();
    let source = example("docs/spec-v0.3/reference-v0.1/example/document.md");
    let original = temp.path().join("desktop.docx");
    let project = temp.path().join("project");
    exec("new", &source, &original, true);
    exec("import", &original, &project, true);

    let read_view = || command(&[Path::new("view"), &project], true);
    let view = read_view();
    let blocks = view["blocks"].as_array().unwrap();
    assert_eq!(view["revision"], 0);
    assert!(blocks.iter().any(|block| block["kind"] == "heading"));
    assert!(blocks
        .iter()
        .any(|block| { block["kind"] == "image" && block["images"][0]["anchor"] == "p-000002" }));
    assert!(blocks
        .iter()
        .any(|block| { block["kind"] == "table" && block["rows"][0][0]["span"] == 2 }));
    assert!(blocks
        .iter()
        .any(|block| block["id"] == "p-000007" && block["editable"] == true));
    assert!(blocks
        .iter()
        .any(|block| block["id"] == "p-000003" && block["editable"] == false));

    let output = temp.path().join("committed.docx");
    let export = |revision: &str, succeeded| {
        command(
            &[
                Path::new("export"),
                &project,
                Path::new("--base"),
                Path::new(revision),
                Path::new("--out"),
                &output,
            ],
            succeeded,
        )
    };
    export("1", false);
    assert!(!output.exists());
    let markdown = project.join("document.md");
    let working = read(&markdown);
    fs::write(
        &markdown,
        working.replace("这里是显式分页后的内容。", "外部草稿。"),
    )
    .unwrap();

    let view = read_view();
    assert_eq!(view["draft"], "modified");
    assert!(view["blocks"]
        .as_array()
        .unwrap()
        .iter()
        .all(|block| block["editable"] == false));
    assert!(view["blocks"].as_array().unwrap().iter().any(|block| {
        block["id"] == "p-000007" && block["text"] == "这里是显式分页后的内容。"
    }));
    export("0", false);
    assert!(!output.exists());

    fs::write(markdown, working).unwrap();
    let report = export("0", true);
    assert_eq!(report["revision"], 0);
    assert_eq!(fs::read(output).unwrap(), fs::read(original).unwrap());
}

#[test]
fn literal_writing_export_keeps_empty_lines_tabs_and_markdown_characters() {
    let temp = TempDir::new().unwrap();
    let input = temp.path().join("writing.md");
    let output = temp.path().join("writing.docx");
    fs::write(&input, "# 标题 *字面星号*\r\n\r\n\t继续输入中文 😀\r末段。").unwrap();
    command(
        &[
            Path::new("new"),
            &input,
            Path::new("--plain-text"),
            Path::new("--out"),
            &output,
        ],
        true,
    );
    let bytes = fs::read(output).unwrap();
    let package = Package::read(&bytes).unwrap();
    let xml = std::str::from_utf8(&package.parts()[package.main_part()]).unwrap();
    assert_eq!(xml.matches("<w:p>").count(), 4);
    assert!(xml.contains("# 标题 *字面星号*"));
    assert!(xml.contains("<w:p></w:p>"));
    assert!(xml.contains(r#"<w:tab/><w:t xml:space="preserve">继续输入中文 😀</w:t>"#));
    assert!(xml.contains("末段。"));
    assert!(!xml.contains("<w:pStyle"));
    assert!(!xml.contains("<w:b/>"));
}
