use can_ooxml::Result;
use std::{
    fs::{self, File},
    io::{Read, Write},
    path::{Component, Path},
};

pub fn read(path: &Path, limit: usize) -> Result<Vec<u8>> {
    let file = File::open(path)?;
    let metadata = file.metadata()?;
    if !metadata.is_file() || metadata.len() > limit as u64 {
        return Err(format!(
            "expected a regular file within size limit: {}",
            path.display()
        )
        .into());
    }
    let mut bytes = Vec::new();
    file.take(limit as u64 + 1).read_to_end(&mut bytes)?;
    if bytes.len() > limit {
        return Err(format!("file grew beyond size limit: {}", path.display()).into());
    }
    Ok(bytes)
}

pub fn within(root: &Path, relative: &Path) -> Result<std::path::PathBuf> {
    let root = root.canonicalize()?;
    let mut path = root.clone();
    for component in relative.components() {
        let Component::Normal(component) = component else {
            return Err("document path must be relative with no traversal".into());
        };
        path.push(component);
        if fs::symlink_metadata(&path)?.file_type().is_symlink() {
            return Err("symlink inside project is unsupported".into());
        }
    }
    let canonical = path.canonicalize()?;
    if !canonical.starts_with(&root) {
        return Err("document path escapes project".into());
    }
    Ok(canonical)
}

pub fn read_within(root: &Path, path: &Path, limit: usize) -> Result<Vec<u8>> {
    read(&within(root, path)?, limit)
}

pub fn read_optional(root: &Path, relative: &Path, limit: usize) -> Result<Option<Vec<u8>>> {
    match fs::symlink_metadata(root.join(relative)) {
        Ok(_) => read_within(root, relative, limit).map(Some),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(error.into()),
    }
}

/// Replace a Can.word-owned commit pointer. Working documents use no-clobber publication.
pub fn replace_internal(path: &Path, bytes: &[u8]) -> Result<()> {
    let parent = path
        .parent()
        .ok_or("commit pointer needs a parent directory")?;
    let mut temporary = tempfile::NamedTempFile::new_in(parent)?;
    temporary.write_all(bytes)?;
    temporary.as_file().sync_all()?;
    temporary.persist(path)?;
    sync_dir(parent)
}

pub fn write_new(path: &Path, bytes: &[u8]) -> Result<()> {
    write_new_with(path, |file| file.write_all(bytes))
}

pub fn write_new_with(
    path: &Path,
    write: impl FnOnce(&mut File) -> std::io::Result<()>,
) -> Result<()> {
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut temporary = tempfile::NamedTempFile::new_in(parent)?;
    write(temporary.as_file_mut())?;
    temporary.as_file().sync_all()?;
    temporary
        .persist_noclobber(path)
        .map_err(|error| PublishError {
            path: path.to_owned(),
            error: error.error,
        })?;
    sync_dir(parent)?;
    Ok(())
}

#[derive(Debug)]
pub struct PublishError {
    path: std::path::PathBuf,
    error: std::io::Error,
}

impl PublishError {
    pub fn kind(&self) -> std::io::ErrorKind {
        self.error.kind()
    }
}

impl std::fmt::Display for PublishError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            formatter,
            "cannot publish {} without replacing an existing file: {}",
            self.path.display(),
            self.error
        )
    }
}
impl std::error::Error for PublishError {}

pub fn sync_dir(path: &Path) -> Result<()> {
    #[cfg(unix)]
    File::open(path)?.sync_all()?;
    #[cfg(not(unix))]
    let _ = path;
    Ok(())
}
