# Can.word 开发记录

## 2026-12-05 · macOS 桌面原型

- 构建 SwiftUI/AppKit 窗口与本机 Rust 引擎。支持打开项目、导入 DOCX、查看提交快照、编辑可回写的纯文本块、版本化保存、恢复和导出。图片、表格及手动分页符在画布中预览。存量 CLI 工作流保留，新增 `view` 与按已提交 revision 导出的 `export --base`。 [桌面边界及分发 ADR](adr/0005-macos-desktop-prototype.md)
- 调试包流程测试通过导入、暂存编辑、保存、用新桌面状态重新打开及导出。另在实际 release Mac 窗口选中末段、粘贴中文、按 ⌘S 保存到 revision 2，并从导出对话框输出 DOCX。两个导出样例都经 Word 16.115.3 打开，识别正确正文、一张表和一张可调整尺寸的浮动图片，Open XML SDK 各返回 0 项结构错误。新窗口测试没有覆盖中文输入法组合输入。 [桌面工作流](docs/evidence/desktop/workflow.txt) · [实际窗口与 Word](docs/evidence/desktop/native-window.txt)
- Apple Silicon macOS 26.3.1 (a)，Swift 6.2.4，Rust 1.96.0。33 项 Rust 测试和 Clippy 通过，Windows x64 目标完成交叉类型检查。 [测试日志](docs/evidence/desktop/tests.txt)
- 本地非同步目录的 arm64 应用包逻辑大小 2,998,942 B，磁盘占用 2,936 KiB。应用启动前后通过严格临时签名校验。工作区实验包曾因 File Provider 添加 FinderInfo 而无法通过严格校验，交付包已放到本机 Application Support。 [应用包清单](docs/evidence/desktop/bundle.txt)
- 此轮完成桌面编辑第一条可运行路径。Windows 界面、连续分页、精确浮动图环绕、PDF、更多富文本编辑以及外部草稿审阅与合并仍待实现。M0/M1 完整门槛保持开放。

## 2026-12-05 · M0 可恢复保存

- 新增 `canword apply`、`status` 和 `recover`。补丁针对已提交的 revision，交给 Rust 核心验证整批 UTF-16 文本操作，并在提交前做严格的 DOCX 回写验证。连续两次 CLI 编辑可以跨进程读取并进一步导出。晚到的外部工作草稿保留，旧基准版本和正在进行的写入报告冲突。 [协议决策](adr/0004-recoverable-edits.md)
- 在 macOS arm64 / Rust 1.96.0 实际启动子进程写入，分别在快照写入过半、快照落盘、日志落盘、工作文件移出、提交指针发布及工作文件发布六处终止进程。提交前恢复旧版本并可重试，提交后恢复新版本。覆盖同时打开的写入方、发布前后的外部草稿、无效 UTF-16 边界整批拒绝及早期示例的 revision 0。32 项 Rust 测试、Clippy、Release 构建及 Windows x64 目标交叉类型检查通过。测试驱动仅由子进程调用。 [测试日志](docs/evidence/recoverable-edits/tests.txt)
- 使用 `tools/word_smoke.sh` 对图文样例执行事务修改、重开、恢复和 DOCX 输出。Word 16.115.3 读到新正文，找到一张仍可调整尺寸的浮动图片与一张表格。图文样例的 5 个非主部件逐字节一致。五份 DOCX 各有 0 项 Open XML SDK 校验错误。 [Word 日志](docs/evidence/recoverable-edits/word-macos.txt)
- macOS Release 核心探针仍为 368,992 B。CLI 为 1,792,528 B，较上一轮增加 132,544 B。Cargo.lock 无变化。 [资源报告](docs/evidence/recoverable-edits/resources.json)
- A02/A03、T23 的纯文本事务、并发冲突和这些进程中断窗口已有证据。完整门槛继续开放，含结构编辑、外部草稿合并、历史资源治理、真实磁盘满、断电和 Windows 原生恢复。 [任务清单](TASKS.md)

## 2026-12-05 · M0 Markdown 序列化

- 在格式模块增加顶层无损字节索引，覆盖前置元数据、块 ID、正文块、空白和解析器未返回为正文块的源区间。引用定义、注释、代码围栏和未知指令保留。原有 `Document::source()` 提供原始字节。
- 新增 `canword format <原稿> --out <新文件>`。确定性规则覆盖 CRLF、选定单行标题、分页指令和块间连续空行。重解析后同时核对 Can 模型和 CommonMark 事件。如果改写改变解析，保留原结构并报告。单独的传入文本和 YAML 映射形式保留不同解析路径，两个 CommonMark 分隔线样例已通过。
- macOS arm64、Rust 1.96.0，25 项 Rust 测试通过，含 8 项新增格式化和 CLI 用例。规范样例格式化前后生成的 DOCX SHA-256 相同。Release 构建、Clippy 和 Windows x64 交叉检查通过。 [测试日志](docs/evidence/markdown-format/tests.txt)
- 用 `tools/commonmark_check.py` 的 `--format-cli` 跑 652 个 CommonMark 0.31.2 样例，全部二次格式化逐字节一致，24 个有改写。样本哈希和复现命令见日志与下文。 [语料日志](docs/evidence/markdown-format/commonmark-corpus.txt)
- macOS Word 回归通过，四份样例的 Open XML SDK 校验各为 0 项错误。局部修改只触及目标 XML 文本，14 个非主部件逐字节一致。 [Word 日志](docs/evidence/markdown-format/word-macos.txt)
- 独立核心 Release 探针仍为 368,992 B。CLI 为 1,659,984 B，较上一轮增加 16,544 B。Cargo.lock 无变化，平台依赖清单沿用上一轮。 [资源报告](docs/evidence/markdown-format/resources.json)
- T03 指定规则已验证。完整子节点 CST、无源码 AST 序列化、完整 Can/GFM 语料及其他 M0/M1 验收项继续记录在 [TASKS.md](TASKS.md)。

```sh
python3 tools/commonmark_check.py target/commonmark-0.31.2.json \
  target/commonmark-normalize-0.31.2.py --format-cli target/debug/canword
```

## 2026-12-05 · M0/M1 Rust 转换切片

沿用原工程目录、DOCX 示例、v0.3 规范与 Python 对照程序。原包曾在 Linux 上依赖 Python 验证。这一轮首先在 macOS 上编译原始 Rust 核心，原有 2 项 Rust 测试通过。随后实现 Rust 格式和 OOXML 适配器、版本化文档核心、磁盘项目协议和 `canword`。在根目录创建本地 Git 仓库。原工程包未带 Git 历史，本次提交是首个工作区快照。

### 环境及构建

- Apple Silicon Mac17,3，24 GiB，macOS 26.3.1 (a)，构建 25D771280a，Rust 与 Cargo 1.96.0。Word 16.115.3；.NET SDK 10.0.404，Open XML SDK 3.5.1。Python 对照程序使用 CPython 3.12.13。测试 SDK 安装在忽略跟踪的 target/ 内。首次运行 .NET 时生成了本地 ASP.NET 开发证书。
- `cargo build --workspace --locked`、`cargo test --workspace --locked`、`cargo fmt --all -- --check`、`cargo clippy --workspace --locked --all-targets -- -D warnings` 均通过。Rust 共 17 项，Python 原有 11 项通过。 [测试日志](docs/evidence/tests.txt)
- `cargo check --workspace --all-targets --locked --target x86_64-pc-windows-msvc` 通过。Windows 原生链接、运行、安装及 Word 实测待验证。仓库已配置 macOS 和 Windows CI，远端运行未执行。
- `cargo build --workspace --release --locked` 生成 arm64 Mach-O。独立核心探针 **368,992 B**，空探针 **302,592 B**，相差 **66,400 B**。CLI **1,643,440 B**。量的是单个 stripped release 文件，不代表桌面安装和运行内存。 [资源清单](docs/evidence/resources.json)

### 转换及 Word 证据

- 使用 `sh tools/word_smoke.sh <新目录>`。从规范 Markdown 示例产出 DOCX，导入时恢复表格、文字、分页、内置样式和资产引用，直接导出字节一致。原 PNG 哈希不变。浮动图的 XML 宽 **2,592,000 EMU**、间距 **108,000 EMU**，对应 72 mm、3 mm。Word 打开后提供一个表格对象，脚本通过 Word 调整浮动图宽，关闭时放弃这个尺寸改动。
- 对小型测试件在 Word 中改写正文并保存，再经 Can.word 导入、无修改复制、局部修改与导出。局部改动仅替换一个文本片段，其余主 XML 字节和 **14 个**非主部件逐字节相同。补丁结果经 Word 打开、改写并保存，Can.word 二次导入确认 Word 改动。
- 四份 DOCX 在独立的 `OpenXmlValidator(FileFormatVersions.Microsoft365)` 中均为 **0 项结构错误**。Word 自动化使用 `repair=false`，测到真实对象和正文内容。没有测量版面像素、连续编辑与完整兼容。证据包含固定样例和 Word 写出的文件 SHA-256。 [Word 与 Open XML 原始日志](docs/evidence/word-macos.txt)
- 已验证 OPC/ZIP 路径、大小、声明关系、XML DTD、未知对象、源映射和素材篡改阻断。测试覆盖同时发布同一目标时只允许一个出口、无提交标记拒绝，以及受限文件写入中断。 [写入中断日志](docs/evidence/interrupted-write.txt)
- 运行 [CommonMark 0.31.2](https://spec.commonmark.org/0.31.2/) 官方 JSON 语料，针对锁定的 Markdown 依赖启用测试专用 HTML renderer。原始 HTML 匹配 630/652，经上游归一化匹配 631/652，将文本双引号和等价 HTML 实体统一后匹配 652/652。项目级测试另外检查 Can 指令、源字节范围、GFM 表格/删除线和严格阻断。 [CommonMark 日志](docs/evidence/commonmark.txt)

### 性能及依赖

- `target/release/can-document-core --bench`，每档 20 批，每批 100 个 UTF-16 小范围编辑和快照，覆盖 10、1,000、10,000 块。中位每操作约 **0.86 / 1.16 / 1.41 µs**。短小合成文本，包含事务、历史和快照；UI、长期内存、文件 I/O 和排版另测。 [原始计时](docs/evidence/core-benchmark.json)
- `python3 tools/conversion_benchmark.py`，1,000 段文本、20 次 release CLI 子进程，包含启动和 I/O。导入、无修改回写、单段回写的中位数为 **39.95 / 16.98 / 17.40 ms**，对应 p95 **47.90 / 19.85 / 18.65 ms**。样本与产物哈希同原始数据记录。这组文本样例尚未达到 P06 指定富文档语料。 [转换基准](docs/evidence/conversion-benchmark.json)
- `tools/resource_report.py` 验证 crate 依赖方向并生成 macOS 和 Windows 目标的 Cargo SBOM。RustSec `cargo-audit --deny warnings` 扫描 Cargo.lock 退出码 0，NuGet 对开发验证器报告当前源未发现已知漏洞。依赖锁、证据及范围见 [ADR 0002](adr/0002-dependencies.md)。

### 阶段验收

下表结果按明确范围描述。完整原始条件由 [GATES](docs/spec-v0.3/GATES.md) 与 [T01–T24](docs/spec-v0.3/reference-v0.1/TESTS.md) 定义。

| 门槛 | 结果与剩余范围 |
| --- | --- |
| A01、S01 | pass（macOS arm64 核心）。单一 Unicode 分段依赖和实际 release 体积；Windows 原生资源报告待测。 |
| A02、A03 | 小范围事务、历史、旧快照以及变更重放实测通过。完整门槛 not-run；持久使用者、监听和结构编辑尚待接入。 |
| A04 | headless CLI 转换路径通过。PDF、可选模块与完整生命周期的阶段验证 not-run。 |
| S02 | 已生成锁定 SBOM、核对依赖方向、记录许可证声明并扫描漏洞。逐依赖运行成本及商业分发许可审查待做。 |
| T01–T04 | 已测 CommonMark 依赖、指定 GFM、CJK、范围、错误和扩展语法样例。完整 Can 命令、样式/节、序列化规范覆盖 not-run。 |
| T05、T08 | pass（记录中的两份包和 45% PNG 样例）。直接回写的 SHA-256 一致；精确校验宽高及间距。 |
| T06、T07、T09、T20 | 样例的原包局部编辑、Markdown 新建往返、Word 打开和可操作对象通过。完整门槛 not-run；真实语料广度、复杂 run、其余媒体、Windows 和全部关系闭包待测。 |
| T22、T23 | 有明确拒绝/中断/并发目标覆盖证据。完整门槛 not-run；fuzz、真实磁盘满、互斥与保存恢复尚待测试。 |
| T10–T19、T21、T24；A05–A08；S03–S10；P01–P10 | 对应阶段的完整测试尚未执行。Windows 原生及 Word 阻塞于当前只有 macOS 环境。 |

M0/M1 保持开放。工程现有代码、后续范围和技术边界见 [TASKS](TASKS.md)、[功能矩阵](docs/FEATURE-MATRIX.md) 与 [OPC 决策](adr/0003-opc-preservation.md)。
