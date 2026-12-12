# Can.word 任务清单![[film-production-pipeline.skill]]

[白皮书](docs/spec-v0.3/WHITEPAPER.md) 和 [GATES](docs/spec-v0.3/GATES.md) 定义最终范围及通过条件。当前没有关闭 M0 或 M1 阶段验收。

## M0 · 文档核心与格式

- [x] macOS arm64 构建、自动测试、独立 release 核心探针、依赖方向检查和平台过滤 SBOM。
- [x] 单写者事务、过期拒绝、原子校验、共享索引快照、UTF-16 字素范围、有界撤销和重放。
- [x] 保源 Markdown、块字节范围、显式 ID、受限 YAML、部分 GFM 和扩展指令、严格 CLI 骨架。
- [x] 顶层无损字节索引、显式 `canword format`、CRLF 与指定改写规则、格式化重解析校验和 652 例格式化幂等性。
- [ ] 扩充 T01–T04 的项目级 Can/GFM 语料，完善未知字段诊断、子节点 CST 和从纯 AST 生成 Markdown。
- [x] 持久化纯文本 revision，提供 `apply`、`status`、`recover`。验证外部草稿冲突、Can.word 写入锁、提交前后进程终止与重试。
- [ ] 扩展结构操作、事件版本和 dirty ranges；完成 `diff`、外部草稿纳入事务、文件监听及三方合并。
- [ ] 验证大文本块缓冲、按字节预算的历史、同步开销及 Rust/C++ 对照。
- [ ] 验证真实磁盘满、断电、符号链接替换竞态、损坏指针、共享盘和 Windows 原生保存；补齐历史、备份容量治理及撤销持久化。

## M1 · 双向 DOCX

- [x] Rust CLI 执行新建、导入、检查、校验、严格回写。支持原包直接复制、单一 XML 文本局部补丁和未知数据保留。
- [x] 通过中英文正文、内置样式、单层列表、显式分页、简单表格、行内 PNG 与矩形环绕 PNG 的受支持语料。
- [x] macOS Word 打开、编辑与重存小型样例，二次导入。Open XML SDK 独立结构校验。
- [ ] 扩大 Word 原生语料与 OOXML 映射，包括复杂 run、多个 story、Strict、更多样式/列表/表格/图片、状态与逐项损失诊断。
- [ ] 完成 OPC URI、兼容标记和范围依赖闭包的边界验证；增加 fuzz、外部资源与异常包语料。
- [ ] 在 Windows x64 原生运行 CI 和 Word。当前证据为 macOS 构建、Word 实测及 Windows 交叉类型检查。
- [ ] 补 T06/T07/T09/T20–T23 的完整语料、视觉/编辑性验证与故障注入。M1 完成后再按 GATES 关闭验收。

## M2–M5+

- [x] macOS 原生桌面原型，接入导入、已提交快照查看、纯文本编辑、版本化保存/恢复和 DOCX 导出；已在真实窗口保存并经 Word 复核。

- [ ] 比较候选 shaping 引擎，实现受版本控制的分页、图文环绕、文字坐标和增量/冷排版等价，验证 PDF 的文字和坐标。
- [ ] 在 macOS/Windows 验证 CJK、RTL、中文 IME、可访问性、交互预算、安装大小、缓存和进程生命周期。
- [ ] 按 [功能矩阵](docs/FEATURE-MATRIX.md) 扩充 Word 长期范围，维护测试、许可和资源证据。
