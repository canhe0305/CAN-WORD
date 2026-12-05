//! Process-crash recovery for a committed Markdown snapshot and a user-editable working file.
use crate::{
    project::{self, MARKDOWN_PATH},
    storage::{read, read_optional, read_within, replace_internal, sync_dir, within, write_new},
};
use can_document_core::{Block, Core, ReplaceRange, Revision};
use can_format::{escape_text, plain, Document, Kind, MAX_MARKDOWN};
use can_ooxml::Result;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    fs::{self, File, OpenOptions, TryLockError},
    io::ErrorKind,
    path::{Path, PathBuf},
    sync::Arc,
};

const DIRECTORY: &str = ".can/edits";
const HEAD: &str = "head.json";
const PENDING: &str = "pending.json";
const RECORD_LIMIT: usize = 4096;
const PATCH_LIMIT: usize = 1024 * 1024;

#[derive(Debug)]
pub struct Conflict {
    pub code: &'static str,
    message: &'static str,
    pub backup: Option<PathBuf>,
}

impl std::fmt::Display for Conflict {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(self.message)
    }
}
impl std::error::Error for Conflict {}

fn conflict<T>(code: &'static str, message: &'static str) -> Result<T> {
    Err(Box::new(Conflict {
        code,
        message,
        backup: None,
    }))
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Head {
    revision: Revision,
    markdown_sha256: String,
}

impl Head {
    fn new(revision: Revision, markdown: &[u8]) -> Self {
        Self {
            revision,
            markdown_sha256: project::sha(markdown),
        }
    }

    fn snapshot(&self) -> Result<PathBuf> {
        if self.markdown_sha256.len() != 64
            || !self
                .markdown_sha256
                .bytes()
                .all(|byte| byte.is_ascii_digit() || matches!(byte, b'a'..=b'f'))
        {
            return Err("invalid committed Markdown hash".into());
        }
        Ok(PathBuf::from(format!(
            "r{}-{}.md",
            self.revision, self.markdown_sha256
        )))
    }
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Pending {
    base: Head,
    next: Head,
    backup: String,
}

impl Pending {
    fn backup(&self) -> Result<PathBuf> {
        if !self.backup.starts_with("draft-")
            || !self
                .backup
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
        {
            return Err("invalid recovery backup directory".into());
        }
        Ok(Path::new(&self.backup).join("document.md"))
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PatchFile {
    edits: Vec<TextEdit>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TextEdit {
    id: String,
    range: Option<[usize; 2]>,
    text: String,
}

struct Store<'a> {
    project: &'a Path,
    directory: PathBuf,
    _lock: File,
}

impl<'a> Store<'a> {
    fn open(project: &'a Path) -> Result<Self> {
        let metadata = within(project, Path::new(".can"))?;
        let directory = metadata.join("edits");
        match fs::create_dir(&directory) {
            Ok(()) => sync_dir(&metadata)?,
            Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error.into()),
        }
        let directory = within(project, Path::new(DIRECTORY))?;
        let lock_path = directory.join("lock");
        if fs::symlink_metadata(&lock_path).is_ok_and(|meta| !meta.is_file()) {
            return Err("invalid document transaction lock file".into());
        }
        let lock = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(lock_path)?;
        match lock.try_lock() {
            Ok(()) => {}
            Err(TryLockError::WouldBlock) => {
                return conflict(
                    "project-busy",
                    "A Can.word transaction is already in progress.",
                )
            }
            Err(TryLockError::Error(error)) => return Err(error.into()),
        }
        let store = Self {
            project,
            directory,
            _lock: lock,
        };
        if read_optional(&store.directory, Path::new(HEAD), RECORD_LIMIT)?.is_none() {
            if store.pending()?.is_some() {
                return Err("transaction journal exists without a commit pointer".into());
            }
            let markdown = project::initial_markdown(project)?;
            let head = Head::new(0, &markdown);
            store.stage(&head, &markdown)?;
            write_new(&store.directory.join(HEAD), &serde_json::to_vec(&head)?)?;
        }
        Ok(store)
    }

    fn current(&self) -> Result<(Head, Vec<u8>)> {
        committed(&self.directory)
    }

    fn stage(&self, head: &Head, markdown: &[u8]) -> Result<()> {
        let name = head.snapshot()?;
        if let Some(previous) = read_optional(&self.directory, &name, MAX_MARKDOWN)? {
            if previous != markdown {
                return Err("staged snapshot does not match its hash".into());
            }
            return Ok(());
        }
        let path = self.directory.join(name);
        #[cfg(test)]
        if head.revision > 0 {
            use std::io::Write;
            return crate::storage::write_new_with(&path, |file| {
                let (prefix, suffix) = markdown.split_at(markdown.len() / 2);
                file.write_all(prefix)?;
                checkpoint("writing");
                file.write_all(suffix)
            });
        }
        write_new(&path, markdown)
    }

    fn pending(&self) -> Result<Option<Pending>> {
        pending_in(&self.directory)
    }

    fn recover_pending(&self) -> Result<Option<PathBuf>> {
        let Some(pending) = self.pending()? else {
            return Ok(None);
        };
        let (current, markdown) = self.current()?;
        if pending.base.revision.checked_add(1) != Some(pending.next.revision)
            || (current != pending.base && current != pending.next)
        {
            return Err("pending transaction does not match the committed revision".into());
        }

        let backup = pending.backup()?;
        let displaced = read_optional(&self.directory, &backup, MAX_MARKDOWN)?;
        let working = self.project.join(MARKDOWN_PATH);
        if current == pending.next {
            publish_if_vacant(&working, &markdown)?;
        } else if let Some(displaced) = &displaced {
            publish_if_vacant(&working, displaced)?;
        }
        fs::remove_file(self.directory.join(PENDING))?;
        sync_dir(&self.directory)?;
        Ok(displaced.map(|_| Path::new(DIRECTORY).join(backup)))
    }
}

fn pending_in(directory: &Path) -> Result<Option<Pending>> {
    read_optional(directory, Path::new(PENDING), RECORD_LIMIT)?
        .map(|bytes| serde_json::from_slice(&bytes).map_err(Into::into))
        .transpose()
}

fn committed(directory: &Path) -> Result<(Head, Vec<u8>)> {
    let head: Head =
        serde_json::from_slice(&read_within(directory, Path::new(HEAD), RECORD_LIMIT)?)?;
    let markdown = read_within(directory, &head.snapshot()?, MAX_MARKDOWN)?;
    if project::sha(&markdown) != head.markdown_sha256 {
        return Err("committed Markdown does not match the revision hash".into());
    }
    Ok((head, markdown))
}

/// A concurrently created working draft keeps the path and is never replaced.
fn publish_if_vacant(path: &Path, bytes: &[u8]) -> Result<()> {
    if fs::symlink_metadata(path).is_ok() {
        return Ok(());
    }
    match write_new(path, bytes) {
        Err(error)
            if error
                .downcast_ref::<crate::storage::PublishError>()
                .is_some_and(|error| error.kind() == ErrorKind::AlreadyExists) =>
        {
            Ok(())
        }
        result => result,
    }
}

fn working(project: &Path) -> Result<Option<Vec<u8>>> {
    read_optional(project, Path::new(MARKDOWN_PATH), MAX_MARKDOWN)
}

fn summary(
    operation: &str,
    project: &Path,
    head: &Head,
    pending: bool,
    backup: Option<&Path>,
) -> Result<Value> {
    let draft = match working(project)? {
        None => "missing",
        Some(bytes) if project::sha(&bytes) == head.markdown_sha256 => "clean",
        Some(_) => "modified",
    };
    let snapshot = Path::new(DIRECTORY).join(head.snapshot()?);
    let snapshot = project.join(&snapshot).exists().then_some(snapshot);
    Ok(json!({
        "operation": operation, "revision": head.revision, "markdownSha256": head.markdown_sha256,
        "draft": draft, "recoveryPending": pending, "draftBackup": backup, "committedMarkdown": snapshot,
        "diagnostics": []
    }))
}

pub fn status(project: &Path) -> Result<Value> {
    Ok(snapshot(project)?.1)
}

pub fn snapshot(project: &Path) -> Result<(Vec<u8>, Value)> {
    let initialized =
        read_optional(project, &Path::new(DIRECTORY).join(HEAD), RECORD_LIMIT)?.is_some();
    if initialized {
        let directory = within(project, Path::new(DIRECTORY))?;
        let (head, markdown) = committed(&directory)?;
        let pending = pending_in(&directory)?;
        let backup = pending
            .as_ref()
            .map(|pending| pending.backup())
            .transpose()?
            .map(|path| Path::new(DIRECTORY).join(path));
        let report = summary(
            "status",
            project,
            &head,
            pending.is_some(),
            backup.as_deref(),
        )?;
        Ok((markdown, report))
    } else {
        let markdown = project::initial_markdown(project)?;
        let report = summary("status", project, &Head::new(0, &markdown), false, None)?;
        Ok((markdown, report))
    }
}

pub fn recover(project: &Path) -> Result<Value> {
    let store = Store::open(project)?;
    let recovered = store.recover_pending()?;
    let (head, markdown) = store.current()?;
    publish_if_vacant(&project.join(MARKDOWN_PATH), &markdown)?;
    summary("recover", project, &head, false, recovered.as_deref())
}

pub fn apply(project: &Path, base: Revision, patch_file: &Path) -> Result<Value> {
    let PatchFile { edits } = serde_json::from_slice(&read(patch_file, PATCH_LIMIT)?)?;
    let store = Store::open(project)?;
    store.recover_pending()?;
    let (current, markdown) = store.current()?;
    if base != current.revision {
        return conflict("stale-revision", "The patch targets an earlier or unknown revision. Read canword status and rebase the patch.");
    }
    if working(project)?.as_deref() != Some(markdown.as_slice()) {
        return conflict("working-draft", "document.md differs from the committed revision. Preserve or reconcile the working draft before applying.");
    }

    let (revision, changed, candidate) = apply_text(&markdown, base, edits)?;
    let candidate = project::verify_edit(project, candidate)?;
    let next = Head::new(revision, &candidate);
    store.stage(&next, &candidate)?;
    checkpoint("staged");

    // Keep the exact displaced inode, including any edits made through an open file descriptor.
    let backup = tempfile::Builder::new()
        .prefix("draft-")
        .tempdir_in(&store.directory)?
        .keep();
    sync_dir(&store.directory)?;
    let journal = Pending {
        base: current.clone(),
        next: next.clone(),
        backup: backup
            .file_name()
            .and_then(|name| name.to_str())
            .ok_or("invalid backup name")?
            .to_owned(),
    };
    write_new(
        &store.directory.join(PENDING),
        &serde_json::to_vec(&journal)?,
    )?;
    checkpoint("journaled");
    if working(project)?.as_deref() != Some(markdown.as_slice()) {
        store.recover_pending()?;
        return conflict(
            "working-draft",
            "document.md changed while preparing the edit. The draft was preserved.",
        );
    }
    let displaced = backup.join(MARKDOWN_PATH);
    fs::rename(project.join(MARKDOWN_PATH), &displaced)?;
    sync_dir(&backup)?;
    sync_dir(project)?;
    checkpoint("displaced");
    if read_within(&backup, Path::new(MARKDOWN_PATH), MAX_MARKDOWN)? != markdown
        || fs::symlink_metadata(project.join(MARKDOWN_PATH)).is_ok()
    {
        let draft_backup = store.recover_pending()?;
        return Err(Box::new(Conflict {
            code: "working-draft",
            message: "document.md changed during publication. The draft and recovery files were preserved.",
            backup: draft_backup,
        }));
    }

    replace_internal(&store.directory.join(HEAD), &serde_json::to_vec(&next)?)?;
    checkpoint("committed");
    publish_if_vacant(&project.join(MARKDOWN_PATH), &candidate)?;
    checkpoint("published");
    let recovered = store.recover_pending()?;
    let mut report = summary("apply", project, &next, false, recovered.as_deref())?;
    report["baseRevision"] = json!(base);
    report["changed"] = json!(changed);
    if report["draft"] != "clean"
        || read_within(&backup, Path::new(MARKDOWN_PATH), MAX_MARKDOWN)? != markdown
    {
        report["diagnostics"] = json!([{
            "severity": "warning", "code": "concurrent-draft", "action": "preserve",
            "message": "A concurrent draft was preserved in the working file or draftBackup."
        }]);
    }
    Ok(report)
}

fn apply_text(
    markdown: &[u8],
    base: Revision,
    edits: Vec<TextEdit>,
) -> Result<(Revision, Vec<String>, Vec<u8>)> {
    let source = std::str::from_utf8(markdown)?;
    let document = Document::parse(source)?;
    let editable: BTreeMap<_, _> = document
        .blocks
        .iter()
        .filter_map(|block| {
            let id = block.id.as_deref()?;
            let (level, items) = match &block.kind {
                Kind::Paragraph(items) => (0, items),
                Kind::Heading(level, items) => (*level, items),
                _ => return None,
            };
            Some((id, (block, level, plain(items)?)))
        })
        .collect();
    let mut core = Core::at_revision(
        editable
            .iter()
            .map(|(id, (_, _, text))| Block {
                id: (*id).to_owned(),
                text: Arc::from(text.as_str()),
            })
            .collect(),
        base,
    )?;
    let ranges = edits
        .into_iter()
        .map(|edit| {
            if edit.text.chars().any(char::is_control) {
                return Err("patch text must be a single line without control characters".into());
            }
            let (_, _, previous) = editable
                .get(edit.id.as_str())
                .ok_or_else(|| format!("node {} is not an editable plain-text block", edit.id))?;
            let [start, end] = edit.range.unwrap_or([0, previous.encode_utf16().count()]);
            Ok(ReplaceRange {
                id: edit.id,
                utf16: start..end,
                text: edit.text,
            })
        })
        .collect::<Result<_>>()?;
    let change = core.replace_ranges(base, ranges)?;
    let mut replacements = Vec::new();
    for edit in &change.edits {
        if edit.text.trim() != edit.text || edit.text.is_empty() {
            return Err(
                "edited block must have nonempty text without leading or trailing whitespace"
                    .into(),
            );
        }
        let (block, level, _) = &editable[edit.id.as_str()];
        let mut replacement = escape_text(&edit.text);
        if *level != 0 {
            replacement = format!("{} {replacement}", "#".repeat(usize::from(*level)));
        }
        replacements.push((
            block.range.start,
            block.range.start + block.source.len(),
            replacement,
        ));
    }
    replacements.sort_unstable_by_key(|(start, _, _)| *start);
    let mut candidate = source.to_owned();
    for (start, end, replacement) in replacements.into_iter().rev() {
        candidate.replace_range(start..end, &replacement);
    }
    let reparsed = Document::parse(&candidate)?;
    let by_id: BTreeMap<_, _> = reparsed
        .blocks
        .iter()
        .filter_map(|block| Some((block.id.as_deref()?, &block.kind)))
        .collect();
    for edit in &change.edits {
        let text = match by_id.get(edit.id.as_str()) {
            Some(Kind::Paragraph(items) | Kind::Heading(_, items)) => plain(items),
            _ => None,
        };
        if text.as_deref() != Some(&edit.text) {
            return Err(format!(
                "Markdown cannot preserve the literal text for node {}",
                edit.id
            )
            .into());
        }
    }
    Ok((change.revision, change.changed, candidate.into_bytes()))
}

#[cfg(not(test))]
fn checkpoint(_: &str) {}

#[cfg(test)]
fn checkpoint(name: &str) {
    if let Some(expected) = std::env::var_os("CANWORD_TEST_CHECKPOINT") {
        if expected == name {
            let ready = std::env::var_os("CANWORD_TEST_READY").unwrap();
            fs::write(ready, name).unwrap();
            let resume = std::env::var_os("CANWORD_TEST_RESUME").map(PathBuf::from);
            while !resume.as_ref().is_some_and(|path| path.exists()) {
                std::thread::park_timeout(std::time::Duration::from_millis(10));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        process::{Child, Command, Stdio},
        thread::sleep,
        time::{Duration, Instant},
    };

    struct Worker {
        child: Child,
        root: tempfile::TempDir,
        project: PathBuf,
        base: Vec<u8>,
    }

    impl Drop for Worker {
        fn drop(&mut self) {
            let _ = self.child.kill();
            let _ = self.child.wait();
        }
    }

    impl Worker {
        fn paused_at(checkpoint: &str) -> Self {
            let root = tempfile::tempdir().unwrap();
            let project = root.path().join("project");
            let md = Document::parse("崩溃前的正文\n").unwrap();
            let bytes = can_ooxml::generate(&md, |_| unreachable!()).unwrap();
            let input = root.path().join("input.docx");
            fs::write(&input, bytes).unwrap();
            project::import(&input, &project).unwrap();
            let base = fs::read(project.join(MARKDOWN_PATH)).unwrap();
            let patch = root.path().join("patch.json");
            fs::write(
                &patch,
                r#"{"edits":[{"id":"p-000001","text":"崩溃后的已提交正文"}]}"#,
            )
            .unwrap();
            let ready = root.path().join("ready");
            let child = Command::new(std::env::current_exe().unwrap())
                .args([
                    "--exact",
                    "revisions::tests::crash_worker",
                    "--ignored",
                    "--nocapture",
                ])
                .env("CANWORD_TEST_CHECKPOINT", checkpoint)
                .env("CANWORD_TEST_PROJECT", &project)
                .env("CANWORD_TEST_PATCH", &patch)
                .env("CANWORD_TEST_READY", &ready)
                .env("CANWORD_TEST_RESUME", root.path().join("resume"))
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .spawn()
                .unwrap();
            let mut worker = Self {
                child,
                root,
                project,
                base,
            };
            let deadline = Instant::now() + Duration::from_secs(10);
            while !ready.exists() {
                assert!(
                    worker.child.try_wait().unwrap().is_none(),
                    "worker exited before {checkpoint}"
                );
                assert!(
                    Instant::now() < deadline,
                    "worker never reached {checkpoint}"
                );
                sleep(Duration::from_millis(10));
            }
            worker
        }

        fn kill(&mut self) {
            self.child.kill().unwrap();
            assert!(!self.child.wait().unwrap().success());
        }
    }

    #[test]
    #[ignore = "subprocess driver for crash tests"]
    fn crash_worker() {
        let path = |name| PathBuf::from(std::env::var_os(name).unwrap());
        let project = path("CANWORD_TEST_PROJECT");
        let patch = path("CANWORD_TEST_PATCH");
        let result = crate::run(
            "apply",
            [
                project.into_os_string(),
                "--base".into(),
                "0".into(),
                "--patch".into(),
                patch.into_os_string(),
            ]
            .into_iter(),
        )
        .unwrap();
        println!("{result}");
    }

    #[test]
    fn killed_workers_recover_at_each_publication_boundary_and_can_retry() {
        for point in [
            "writing",
            "staged",
            "journaled",
            "displaced",
            "committed",
            "published",
        ] {
            let mut worker = Worker::paused_at(point);
            let original = read_within(
                &worker.project,
                Path::new(".can/original.docx"),
                can_ooxml::MAX_PACKAGE,
            )
            .unwrap();
            worker.kill();
            let expects_new = matches!(point, "committed" | "published");
            let after_kill = status(&worker.project).unwrap();
            assert_eq!(after_kill["revision"], u8::from(expects_new), "{point}");
            let recovered = recover(&worker.project).unwrap();
            assert_eq!(recovered["recoveryPending"], false, "{point}");
            assert_eq!(recovered["draft"], "clean", "{point}");
            let markdown = fs::read(worker.project.join(MARKDOWN_PATH)).unwrap();
            if expects_new {
                assert!(
                    std::str::from_utf8(&markdown)
                        .unwrap()
                        .contains("崩溃后的已提交正文"),
                    "{point}"
                );
            } else {
                assert_eq!(markdown, worker.base, "{point}");
                let retry =
                    apply(&worker.project, 0, &worker.root.path().join("patch.json")).unwrap();
                assert_eq!(retry["revision"], 1, "{point}");
            }
            assert_eq!(
                read_within(
                    &worker.project,
                    Path::new(".can/original.docx"),
                    can_ooxml::MAX_PACKAGE
                )
                .unwrap(),
                original
            );
        }
    }

    #[test]
    fn a_concurrent_working_draft_survives_precommit_recovery() {
        let mut worker = Worker::paused_at("displaced");
        let draft = "外部编辑器在提交前写入的草稿\n";
        fs::write(worker.project.join(MARKDOWN_PATH), draft).unwrap();
        worker.kill();
        let recovered = recover(&worker.project).unwrap();
        assert_eq!(recovered["revision"], 0);
        assert_eq!(recovered["draft"], "modified");
        assert_eq!(
            fs::read_to_string(worker.project.join(MARKDOWN_PATH)).unwrap(),
            draft
        );
        let backup = worker
            .project
            .join(recovered["draftBackup"].as_str().unwrap());
        assert_eq!(fs::read(backup).unwrap(), worker.base);
    }

    #[test]
    fn delayed_external_save_is_kept_when_the_commit_has_already_advanced() {
        let mut worker = Worker::paused_at("committed");
        let contender =
            apply(&worker.project, 0, &worker.root.path().join("patch.json")).unwrap_err();
        assert_eq!(
            contender.downcast_ref::<Conflict>().unwrap().code,
            "project-busy"
        );
        let draft = "外部编辑器在提交后写入的草稿\n";
        fs::write(worker.project.join(MARKDOWN_PATH), draft).unwrap();
        fs::write(worker.root.path().join("resume"), b"continue").unwrap();
        assert!(worker.child.wait().unwrap().success());

        let report = status(&worker.project).unwrap();
        assert_eq!(report["revision"], 1);
        assert_eq!(report["draft"], "modified");
        assert_eq!(report["recoveryPending"], false);
        assert_eq!(
            fs::read_to_string(worker.project.join(MARKDOWN_PATH)).unwrap(),
            draft
        );
        let snapshot = worker
            .project
            .join(report["committedMarkdown"].as_str().unwrap());
        assert!(fs::read_to_string(snapshot)
            .unwrap()
            .contains("崩溃后的已提交正文"));
    }
}
