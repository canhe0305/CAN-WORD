# Can.word

Can.word 使用 Markdown 作为原生工作格式，通过 Rust CLI 导入、检查和生成 DOCX。当前实现覆盖 M0/M1 的 headless 转换切片。长期桌面功能、排版引擎及阶段门槛见 [v0.3 白皮书](docs/spec-v0.3/WHITEPAPER.md) 和 [GATES](docs/spec-v0.3/GATES.md)。

## 本地构建和转换

从本目录执行。使用 Rust/Cargo 1.96.0 验证过以下命令，输出路径需为新路径。

```sh
cargo build --release --workspace --locked
cargo test --workspace --locked

target/release/canword new examples/example.md --out /tmp/canword-example.docx
target/release/canword import /tmp/canword-example.docx --out /tmp/canword-project
target/release/canword validate /tmp/canword-project --json
target/release/canword inspect /tmp/canword-project --json
# 在 document.md 里修改已导入的单一纯文本 run，保留 ID。
target/release/canword export /tmp/canword-project --format docx --mode strict --out /tmp/canword-edited.docx
```

Windows 原生构建使用 `target\release\canword.exe`。CLI 输出 JSON，转换被阻断时返回非零退出码。新建也支持使用 [带浮动图和跨列固定表格的规范示例](docs/spec-v0.3/reference-v0.1/example/document.md)。

已导入的目录同时保存 `document.md`、提取的 `assets/` 和 `.can/` 原始包及映射。无改动回写复制原始 DOCX。当前局部回写支持能定位到单一 XML 文本节点的纯文本改动，保留非目标 XML 字节和其它包部件。未映射对象继续由原包保存，严格模式会阻断难以确认的数据变动。百分比图片输出为当前页面宽度解析后的尺寸，CLI 带有动态布局诊断。

## 验证

```sh
cargo fmt --all -- --check
cargo clippy --workspace --locked --all-targets -- -D warnings
python3 tools/resource_report.py --out target/evidence
python3 tools/conversion_benchmark.py
```

macOS Word 实机测试需要本地 Word 和 .NET SDK 10，使用全新临时目录。测试脚本从样例制作副本，验证 Word 打开、编辑和重新保存；Open XML SDK 独立检查 DOCX 结构。

```sh
sh tools/word_smoke.sh target/word-smoke-local
```

独立 Python 原型可通过 `uv venv .venv`、`uv pip install -r requirements-reference.txt` 和 `.venv/bin/python -m unittest discover -s tests -v` 继续运行。

当前验收结果见 [DEVELOPMENT.md](DEVELOPMENT.md)，后续任务见 [TASKS.md](TASKS.md)。[原型交付记录](docs/STATUS.md) 保留早期环境与实现的证据。
