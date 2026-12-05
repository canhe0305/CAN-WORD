use serde_json::{json, Value};
use std::{
    fs,
    path::{Path, PathBuf},
    process::Command,
};
use tempfile::TempDir;

fn cli(command: &str, project: &Path, args: &[&str]) -> (i32, Value) {
    let output = Command::new(env!("CARGO_BIN_EXE_canword"))
        .arg(command)
        .arg(project)
        .args(args)
        .output()
        .unwrap();
    assert!(output.stderr.is_empty(), "{:?}", output);
    (
        output.status.code().unwrap(),
        serde_json::from_slice(&output.stdout).unwrap(),
    )
}

struct Project {
    _root: TempDir,
    dir: PathBuf,
    patch: PathBuf,
}

impl Project {
    fn new() -> Self {
        let root = TempDir::new().unwrap();
        let md = root.path().join("source.md");
        fs::write(&md, "# 标题\n\n原稿板块 😀 完整保留\n\n第二段\n").unwrap();
        let docx = root.path().join("source.docx");
        assert_eq!(cli("new", &md, &["--out", docx.to_str().unwrap()]).0, 0);
        let dir = root.path().join("project");
        assert_eq!(cli("import", &docx, &["--out", dir.to_str().unwrap()]).0, 0);
        Self {
            patch: root.path().join("patch.json"),
            _root: root,
            dir,
        }
    }

    fn apply(&self, base: &str, patch: Value) -> (i32, Value) {
        fs::write(&self.patch, serde_json::to_vec(&patch).unwrap()).unwrap();
        cli(
            "apply",
            &self.dir,
            &[
                "--base",
                base,
                "--patch",
                self.patch.to_str().unwrap(),
                "--json",
            ],
        )
    }

    fn markdown(&self) -> String {
        fs::read_to_string(self.dir.join("document.md")).unwrap()
    }
}

#[test]
fn commits_apply_through_core_and_survive_reopen_and_export() {
    let project = Project::new();
    assert_eq!(cli("status", &project.dir, &[]).1["revision"], 0);
    assert!(!project.dir.join(".can/edits").exists());

    let (code, result) = project.apply(
        "0",
        json!({
            "edits": [{"id":"p-000002","range":[0,2],"text":"初稿"}]
        }),
    );
    assert_eq!(code, 0, "{result}");
    assert_eq!(result["revision"], 1);
    assert_eq!(result["changed"], json!(["p-000002"]));
    assert_eq!(result["draft"], "clean");
    assert!(project.markdown().contains("初稿板块 😀 完整保留"));

    let (code, result) = project.apply(
        "1",
        json!({
            "edits": [{"id":"p-000003","text":"*字面星号*"}]
        }),
    );
    assert_eq!(code, 0, "{result}");
    assert_eq!(result["revision"], 2);
    assert!(project.markdown().contains(r"\*字面星号\*"));
    let (_, status) = cli("status", &project.dir, &[]);
    assert_eq!(status["revision"], 2);
    let snapshot = project
        .dir
        .join(status["committedMarkdown"].as_str().unwrap());
    assert_eq!(fs::read_to_string(snapshot).unwrap(), project.markdown());
    let output = project.dir.join("result.docx");
    let (code, report) = cli("export", &project.dir, &["--out", output.to_str().unwrap()]);
    assert_eq!(code, 0, "{report}");
    assert_eq!(report["changed"], json!(["p-000002", "p-000003"]));
}

#[test]
fn stale_revision_and_external_draft_conflict_have_no_partial_edits() {
    let project = Project::new();
    let patch = json!({ "edits": [{"id":"p-000002","text":"新正文"}] });
    assert_eq!(project.apply("0", patch.clone()).0, 0);
    let committed = project.markdown();
    let (code, stale) = project.apply("0", patch.clone());
    assert_eq!(code, 3);
    assert_eq!(stale["diagnostics"][0]["code"], "stale-revision");
    assert_eq!(project.markdown(), committed);

    let draft = format!("{committed}\n外部草稿，新内容\n");
    fs::write(project.dir.join("document.md"), &draft).unwrap();
    let (code, conflict) = project.apply("1", patch);
    assert_eq!(code, 3);
    assert_eq!(conflict["diagnostics"][0]["code"], "working-draft");
    assert_eq!(cli("status", &project.dir, &[]).1["draft"], "modified");
    let (code, recovered) = cli("recover", &project.dir, &[]);
    assert_eq!(code, 0, "{recovered}");
    assert_eq!(recovered["revision"], 1);
    assert_eq!(recovered["draft"], "modified");
    assert_eq!(project.markdown(), draft);
}

#[test]
fn a_first_edit_never_adopts_the_existing_working_draft() {
    let project = Project::new();
    let original = project.markdown();
    let draft = original.replace("第二段", "先编辑的外部草稿");
    fs::write(project.dir.join("document.md"), &draft).unwrap();
    let (code, result) = project.apply("0", json!({"edits":[{"id":"p-000002","text":"另一段"}]}));
    assert_eq!(code, 3, "{result}");
    assert_eq!(project.markdown(), draft);
    let (_, status) = cli("status", &project.dir, &[]);
    assert_eq!(status["revision"], 0);
    let committed = project
        .dir
        .join(status["committedMarkdown"].as_str().unwrap());
    assert_eq!(fs::read_to_string(committed).unwrap(), original);
}

#[test]
fn invalid_utf16_boundary_rejects_the_whole_batch() {
    let project = Project::new();
    let original = project.markdown();
    let (code, _) = project.apply(
        "0",
        json!({
            "edits": [
                {"id":"p-000003","text":"不能部分写入"},
                {"id":"p-000002","range":[6,7],"text":"区间切断了 emoji"}
            ]
        }),
    );
    assert_eq!(code, 1);
    assert_eq!(project.markdown(), original);
    assert_eq!(cli("status", &project.dir, &[]).1["revision"], 0);
}
