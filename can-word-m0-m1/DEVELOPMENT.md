# Can.word 开发记录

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
