# Can.word

Can.word 使用 Markdown 作为原生工作格式，通过 Rust CLI 导入、检查和生成 DOCX。当前实现覆盖 M0/M1 的 headless 转换切片。长期桌面功能、排版引擎及阶段门槛见 [v0.3 白皮书](docs/spec-v0.3/WHITEPAPER.md) 和 [GATES](docs/spec-v0.3/GATES.md)。

## Mac 桌面原型

目前可导入 DOCX 或打开 Can.word 项目，浏览文档结构、预览图片和表格，选中纯文本段落或标题进行编辑，保存后导出 DOCX。macOS 原生界面可在本机离线使用。分页引擎和 Windows 界面仍在开发范围内。

```sh
app="$HOME/Library/Application Support/Can.word/Builds/Can.word.app"
sh tools/build_desktop.sh "$app"
open "$app"
```

应用输出需为新路径。使用 Apple Silicon 上的 Swift 工具链与 Rust；建议选择本机非同步目录，避免 File Provider 元数据影响应用签名。应用通过本机临时签名运行。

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

## CAN 系列接入

```sh
# 提取纯文本（默认输出文本本身，可接管道；--json 输出报告）
target/release/canword text examples/example.docx
target/release/canword text examples/example.docx | cantranslate translate --to en

# MCP 服务（JSON-RPC 2.0 over stdio）
target/release/canword mcp
```

MCP 工具：`word_extract_text`、`word_outline`、`word_stats`、`word_inspect`、`word_import_docx`、`word_export`。桌面端启动时写入 `~/.can/apps/can-word.json`，供 CAN HUB 发现；机器可读描述见仓库根目录的 [can-manifest.json](../can-manifest.json)。能力命名与错误码遵循 CAN-HUB `docs/series/CAPABILITIES.md`。

## 格式化 Markdown

```sh
target/release/canword format examples/example.md --out examples/example.formatted.md
```

格式化输出到新文件并保留原稿。当前规则统一 CRLF、选定单行标题、分页指令和块间连续空行。候选输出重新解析并核对语义。若常规改写会改变解析结果，命令会保留原结构并报告诊断。包含相对资源路径的 Markdown 可以输出到原稿同目录继续使用同一资源。

## 版本化编辑与恢复

在已导入的项目里查看 revision。补丁里的 `id` 取自 `document.md` 中的块 ID。省略 `range` 表示替换整段纯文本；给出范围时使用半开 UTF-16 偏移，并遵守字素边界。

```sh
target/release/canword status /tmp/canword-project
cat > /tmp/canword-change.json <<'JSON'
{"edits":[{"id":"p-000002","text":"这里是本次提交的正文。"}]}
JSON
target/release/canword apply /tmp/canword-project --base 0 --patch /tmp/canword-change.json
target/release/canword recover /tmp/canword-project
```

将 `--base` 设为 `status` 返回的 revision。过期版本、正在运行的事务及外部草稿会报告冲突，退出码为 3。正常重开可以用 `status` 查看已提交状态。中断后用 `recover` 恢复发布，原路径已有的外部草稿会保留。JSON 中的 `committedMarkdown` 与 `draftBackup` 是项目内的相对路径。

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
