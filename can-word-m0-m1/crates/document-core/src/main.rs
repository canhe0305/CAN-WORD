use can_document_core::{Block, Core, ReplaceRange};
use std::{hint::black_box, sync::Arc, time::Instant};

fn main() {
    if std::env::args().any(|arg| arg == "--bench") {
        benchmark();
        return;
    }
    let mut core = Core::new(vec![Block {
        id: "p-1".into(),
        text: Arc::from("Can.word"),
    }])
    .unwrap();
    let change = core
        .replace_ranges(
            0,
            vec![ReplaceRange {
                id: "p-1".into(),
                utf16: 0..8,
                text: "Markdown first".into(),
            }],
        )
        .unwrap();
    println!("revision={} changed={:?}", change.revision, change.changed);
}

fn benchmark() {
    println!(r#"{{"sampleUnit":"ns","operationsPerBatch":100,"samples":["#);
    for (index, count) in [10, 1_000, 10_000].into_iter().enumerate() {
        if index != 0 {
            println!(",");
        }
        let blocks = (0..count)
            .map(|id| Block {
                id: format!("p-{id}"),
                text: Arc::from("测试正文 with text 👩‍🔬"),
            })
            .collect();
        let mut core = Core::new(blocks).unwrap();
        let id = format!("p-{}", count / 2);
        let first = core.snapshot();
        let mut revision = 0;
        let mut batches = Vec::new();
        for _ in 0..20 {
            let start = Instant::now();
            for _ in 0..100 {
                let change = core
                    .replace_ranges(
                        revision,
                        vec![ReplaceRange {
                            id: id.clone(),
                            utf16: 0..2,
                            text: if revision % 2 == 0 {
                                "实测"
                            } else {
                                "测试"
                            }
                            .into(),
                        }],
                    )
                    .unwrap();
                revision = change.revision;
                black_box(core.snapshot());
            }
            batches.push(start.elapsed().as_nanos());
        }
        assert_eq!(first.blocks[&id].text.as_ref(), "测试正文 with text 👩‍🔬");
        assert_eq!(core.snapshot().blocks[&id].text, first.blocks[&id].text);
        print!(r#"{{"blocks":{count},"batches":{batches:?}}}"#);
    }
    println!("]}}");
}
