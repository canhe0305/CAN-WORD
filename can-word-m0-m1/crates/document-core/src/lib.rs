//! Single-writer document state with immutable, path-copied block snapshots.
use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    ops::{Index, Range},
    sync::Arc,
};

use unicode_segmentation::UnicodeSegmentation;

pub type Revision = u64;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Block {
    pub id: String,
    pub text: Arc<str>,
}

#[derive(Debug)]
enum Node {
    Leaf(Block),
    Branch {
        pivot: usize,
        left: Arc<Node>,
        right: Arc<Node>,
    },
}

impl Node {
    fn build(blocks: &mut impl Iterator<Item = Block>, start: usize, end: usize) -> Arc<Self> {
        if end - start == 1 {
            return Arc::new(Self::Leaf(blocks.next().expect("one block per slot")));
        }
        let pivot = start + (end - start) / 2;
        Arc::new(Self::Branch {
            pivot,
            left: Self::build(blocks, start, pivot),
            right: Self::build(blocks, pivot, end),
        })
    }

    fn get(&self, slot: usize) -> &Block {
        match self {
            Self::Leaf(block) => block,
            Self::Branch { pivot, left, right } => {
                if slot < *pivot { left } else { right }.get(slot)
            }
        }
    }

    fn replace(&self, slot: usize, text: Arc<str>) -> Arc<Self> {
        Arc::new(match self {
            Self::Leaf(block) => Self::Leaf(Block {
                id: block.id.clone(),
                text,
            }),
            Self::Branch { pivot, left, right } if slot < *pivot => Self::Branch {
                pivot: *pivot,
                left: left.replace(slot, text),
                right: Arc::clone(right),
            },
            Self::Branch { pivot, left, right } => Self::Branch {
                pivot: *pivot,
                left: Arc::clone(left),
                right: right.replace(slot, text),
            },
        })
    }
}

#[derive(Clone, Debug)]
pub struct Blocks {
    slots: Arc<BTreeMap<String, usize>>,
    root: Option<Arc<Node>>,
}

impl Blocks {
    pub fn get(&self, id: &str) -> Option<&Block> {
        let slot = self.slots.get(id)?;
        Some(self.root.as_ref()?.get(*slot))
    }

    pub fn contains_key(&self, id: &str) -> bool {
        self.slots.contains_key(id)
    }

    pub fn len(&self) -> usize {
        self.slots.len()
    }

    pub fn is_empty(&self) -> bool {
        self.slots.is_empty()
    }
}

impl Index<&str> for Blocks {
    type Output = Block;

    fn index(&self, id: &str) -> &Block {
        self.get(id).expect("unknown block ID")
    }
}

#[derive(Clone, Debug)]
pub struct Snapshot {
    pub revision: Revision,
    pub blocks: Blocks,
    pub order: Arc<Vec<String>>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Error {
    DuplicateId,
    InvalidId,
    MissingId,
    DuplicateEdit,
    StaleRevision,
    EmptyTransaction,
    RevisionOverflow,
    NoHistory,
    InvalidRange,
}

impl std::fmt::Display for Error {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(formatter, "{self:?}")
    }
}
impl std::error::Error for Error {}

#[derive(Clone, Debug)]
pub struct Replace {
    pub id: String,
    pub text: String,
}

#[derive(Clone, Debug)]
pub struct ReplaceRange {
    pub id: String,
    pub utf16: Range<usize>,
    pub text: String,
}

#[derive(Clone, Debug)]
pub struct ChangeSet {
    pub base_revision: Revision,
    pub revision: Revision,
    pub changed: Vec<String>,
    pub edits: Vec<Replace>,
}

pub struct Core {
    current: Snapshot,
    undo: VecDeque<Snapshot>,
    redo: Vec<Snapshot>,
    history_limit: usize,
}

impl Core {
    pub fn new(blocks: Vec<Block>) -> Result<Self, Error> {
        Self::with_history_limit(blocks, 64)
    }

    /// Rehydrate an already validated committed snapshot at its durable revision.
    pub fn at_revision(blocks: Vec<Block>, revision: Revision) -> Result<Self, Error> {
        let mut core = Self::new(blocks)?;
        core.current.revision = revision;
        Ok(core)
    }

    pub fn with_history_limit(blocks: Vec<Block>, history_limit: usize) -> Result<Self, Error> {
        let mut slots = BTreeMap::new();
        let mut order = Vec::with_capacity(blocks.len());
        for (slot, block) in blocks.iter().enumerate() {
            if !valid_id(&block.id) {
                return Err(Error::InvalidId);
            }
            if slots.insert(block.id.clone(), slot).is_some() {
                return Err(Error::DuplicateId);
            }
            order.push(block.id.clone());
        }
        let root =
            (!order.is_empty()).then(|| Node::build(&mut blocks.into_iter(), 0, order.len()));
        Ok(Self {
            current: Snapshot {
                revision: 0,
                blocks: Blocks {
                    slots: Arc::new(slots),
                    root,
                },
                order: Arc::new(order),
            },
            undo: VecDeque::new(),
            redo: Vec::new(),
            history_limit,
        })
    }

    pub fn snapshot(&self) -> Snapshot {
        self.current.clone()
    }

    pub fn replace(&mut self, base: Revision, edits: Vec<Replace>) -> Result<ChangeSet, Error> {
        self.check_revision(base)?;
        if edits.is_empty() {
            return Err(Error::EmptyTransaction);
        }
        let mut changed = BTreeSet::new();
        for edit in &edits {
            if !self.current.blocks.contains_key(&edit.id) {
                return Err(Error::MissingId);
            }
            if !changed.insert(edit.id.clone()) {
                return Err(Error::DuplicateEdit);
            }
        }

        let revision = base.checked_add(1).ok_or(Error::RevisionOverflow)?;
        let mut next = self.current.clone();
        let mut root = Arc::clone(next.blocks.root.as_ref().expect("validated edit IDs"));
        for edit in &edits {
            root = root.replace(next.blocks.slots[&edit.id], Arc::from(edit.text.as_str()));
        }
        next.blocks.root = Some(root);
        next.revision = revision;
        let previous = std::mem::replace(&mut self.current, next);
        self.remember(previous);
        self.redo.clear();
        Ok(ChangeSet {
            base_revision: base,
            revision,
            changed: changed.into_iter().collect(),
            edits,
        })
    }

    /// Accepts one range per block, in UTF-16 units of the specified revision.
    /// Both offsets must fall on extended grapheme boundaries.
    pub fn replace_ranges(
        &mut self,
        base: Revision,
        ranges: Vec<ReplaceRange>,
    ) -> Result<ChangeSet, Error> {
        self.check_revision(base)?;
        let mut edits = Vec::with_capacity(ranges.len());
        for edit in ranges {
            let block = self.current.blocks.get(&edit.id).ok_or(Error::MissingId)?;
            let start = utf16_offset(&block.text, edit.utf16.start)?;
            let end = utf16_offset(&block.text, edit.utf16.end)?;
            if start > end {
                return Err(Error::InvalidRange);
            }
            let mut text = block.text.to_string();
            text.replace_range(start..end, &edit.text);
            edits.push(Replace { id: edit.id, text });
        }
        self.replace(base, edits)
    }

    pub fn undo(&mut self) -> Result<Snapshot, Error> {
        let revision = self
            .current
            .revision
            .checked_add(1)
            .ok_or(Error::RevisionOverflow)?;
        let mut next = self.undo.pop_back().ok_or(Error::NoHistory)?;
        next.revision = revision;
        self.redo.push(std::mem::replace(&mut self.current, next));
        Ok(self.snapshot())
    }

    pub fn redo(&mut self) -> Result<Snapshot, Error> {
        let revision = self
            .current
            .revision
            .checked_add(1)
            .ok_or(Error::RevisionOverflow)?;
        let mut next = self.redo.pop().ok_or(Error::NoHistory)?;
        next.revision = revision;
        let previous = std::mem::replace(&mut self.current, next);
        self.remember(previous);
        Ok(self.snapshot())
    }

    fn check_revision(&self, base: Revision) -> Result<(), Error> {
        if base != self.current.revision {
            return Err(Error::StaleRevision);
        }
        Ok(())
    }

    fn remember(&mut self, snapshot: Snapshot) {
        if self.history_limit == 0 {
            return;
        }
        if self.undo.len() == self.history_limit {
            self.undo.pop_front();
        }
        self.undo.push_back(snapshot);
    }
}

pub fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_')
}

fn utf16_offset(source: &str, target: usize) -> Result<usize, Error> {
    let mut units = 0;
    for (byte, grapheme) in source.grapheme_indices(true) {
        if units == target {
            return Ok(byte);
        }
        units += grapheme.encode_utf16().count();
        if units > target {
            return Err(Error::InvalidRange);
        }
    }
    if units == target {
        Ok(source.len())
    } else {
        Err(Error::InvalidRange)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn blocks() -> Vec<Block> {
        vec![
            Block {
                id: "p-1".into(),
                text: Arc::from("中文😀"),
            },
            Block {
                id: "p-2".into(),
                text: Arc::from("unchanged"),
            },
        ]
    }

    fn edit(id: &str, text: &str) -> Replace {
        Replace {
            id: id.into(),
            text: text.into(),
        }
    }

    #[test]
    fn atomic_and_stale() {
        let mut core = Core::new(blocks()).unwrap();
        let old = core.snapshot();
        assert_eq!(
            core.replace(0, vec![edit("p-1", "new"), edit("unknown", "x")])
                .unwrap_err(),
            Error::MissingId
        );
        assert_eq!(core.snapshot().revision, 0);
        core.replace(0, vec![edit("p-1", "新文本")]).unwrap();
        assert_eq!(&*old.blocks["p-1"].text, "中文😀");
        assert_eq!(core.replace(0, vec![]).unwrap_err(), Error::StaleRevision);
    }

    #[test]
    fn history() {
        let mut core = Core::with_history_limit(blocks(), 1).unwrap();
        core.replace(0, vec![edit("p-1", "new")]).unwrap();
        core.replace(1, vec![edit("p-1", "newer")]).unwrap();
        assert_eq!(&*core.undo().unwrap().blocks["p-1"].text, "new");
        assert_eq!(core.undo().unwrap_err(), Error::NoHistory);
        assert_eq!(&*core.redo().unwrap().blocks["p-1"].text, "newer");
        assert_eq!(core.snapshot().revision, 4);
        core.undo().unwrap();
        core.replace(5, vec![edit("p-1", "branch")]).unwrap();
        assert_eq!(core.redo().unwrap_err(), Error::NoHistory);
    }

    #[test]
    fn refuses_partial_graphemes() {
        let mut core = Core::new(vec![Block {
            id: "p-1".into(),
            text: Arc::from("e\u{0301}👩‍🔬"),
        }])
        .unwrap();
        let replace = |utf16| ReplaceRange {
            id: "p-1".into(),
            utf16,
            text: "字".into(),
        };
        assert_eq!(
            core.replace_ranges(0, vec![replace(0..1)]).unwrap_err(),
            Error::InvalidRange
        );
        assert_eq!(
            core.replace_ranges(0, vec![replace(2..4)]).unwrap_err(),
            Error::InvalidRange
        );
        core.replace_ranges(0, vec![replace(2..7)]).unwrap();
        assert_eq!(&*core.snapshot().blocks["p-1"].text, "e\u{0301}字");
    }

    #[test]
    fn range_changes_replay_and_share_untouched_nodes() {
        let mut core = Core::new(blocks()).unwrap();
        let old = core.snapshot();
        let range = |utf16| ReplaceRange {
            id: "p-1".into(),
            utf16,
            text: "改".into(),
        };
        assert_eq!(
            core.replace_ranges(0, vec![range(3..4)]).unwrap_err(),
            Error::InvalidRange
        );
        let delta = core.replace_ranges(0, vec![range(2..4)]).unwrap();
        let next = core.snapshot();
        let mut replay = Core::new(blocks()).unwrap();
        assert_eq!(
            replay
                .replace(delta.base_revision, delta.edits)
                .unwrap()
                .revision,
            delta.revision
        );
        assert_eq!(next.blocks["p-1"], replay.snapshot().blocks["p-1"]);
        assert_eq!(&*next.blocks["p-1"].text, "中文改");
        assert!(std::ptr::eq(&old.blocks["p-2"], &next.blocks["p-2"]));
    }
}
