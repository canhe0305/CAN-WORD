# Can.word 工程约束

本目录是现有 Can.word 工程的开发入口。先读 [v0.3 白皮书](docs/spec-v0.3/WHITEPAPER.md)、[GATES](docs/spec-v0.3/GATES.md)、[Cortex](docs/spec-v0.3/CORTEX.md) 和 [v0.1 格式、OOXML 映射及测试](docs/spec-v0.3/reference-v0.1/README.md)。v0.3 是架构与阶段验收的当前约束，工作格式仍为 can-format 0.1。v0.2 归档用于追溯。开始前查看 DEVELOPMENT.md、TASKS.md、adr/ 和用户已有改动。

- 借鉴 EwokOS 最小机制与故障隔离思想。Rust 文档核心只持有一致性所需的状态、索引、版本、事务、快照和历史。格式、存储、OOXML、布局、UI、PDF、AI 和网络位于独立边界。单写者、只读快照，计算使用有版本的变更集。按需初始化，有界任务与历史，按实测决定线程或进程边界。
- Markdown 与其资源/兼容文件是持久化权威。运行中使用同一权威模型。保留未修改源码、DOCX 原包和未知对象及其关系。严格导出遇到会丢失、冲突或含义待定的数据时明确阻断。无修改 DOCX 回写必须字节一致，局部改动只触及获准范围。
- 长期目标保留 Microsoft Word 桌面版功能范围，按 P/I/E/X/V/A 分别验证。目标平台 macOS arm64 和 Windows x64。基础编辑、保存、DOCX、分页、PDF 与打印离线可用。数字签名、宏、外部资源和未知文档数据按白皮书处理。
- 排版借鉴 CSS 分页、分割与 Shapes 约束，独立实现 Word 所需的锚点、浮动、环绕与续排。布局与 PDF 复用版本化快照。局部结果须与冷计算对照。保留中文 IME、CJK、RTL 与无障碍要求。
- 记录锁文件、许可证、feature、可达依赖、安装体积、内存、缓存与进程成本。默认关闭不需要的依赖 feature。基线与预算见 GATES。文档、兼容资源和恢复数据属于用户数据。
- 验证正常 CLI 入口、历史输入、失败和并发路径。新建输出不得覆盖原件或外部稿。保留 Python 原型作为独立行为对照，生产运行时使用 Rust。实测命令、环境、输入哈希、结果、未测项写入 DEVELOPMENT.md。未通过的 Word、SDK、Windows、故障恢复及性能门槛保留在 TASKS.md。格式或架构权衡记录 ADR。
