# Can.word 技术白皮书 v0.3

**Markdown 原生办公系统：最小核心、双向转换、增量排版与可控资源消耗**

2026-12-05 | 工程实施稿 | 面向 Cortex / 开发 Agent

状态：架构决策与实施要求，尚未实现和实测。本文完整继承 v0.2 的产品范围、转换、排版、性能、安全及验收要求，并新增最小核心、按需功能与资源预算。本文是 v0.1 格式规范的上位工程约束；保留 v0.1 的语法与映射草案，技术栈、里程碑及测试要求以本文为准。架构版本 v0.3 不意味着文档格式版本自动升级；现阶段仍为 can-format 0.1。本文及 GATES.md 优先于历史实施文件，旧版完整保存在 archive-v0.2/ 供追溯。MUST/必须表示硬性要求，SHOULD/应表示默认实施要求，MAY/可表示可选方案。

## 1. 产品定义与第一性原理

Can.word 是以 Markdown 为原生工作格式的完整桌面文字处理软件。用户看到并操作正常的 Word 式分页页面；Agent 可以直接读写文本及排版属性。DOCX 是主要交换格式，PDF 是固定版面输出。长期目标以 Microsoft Word Windows/macOS 桌面版功能为基准，不以 Markdown 编辑器的现有能力限制产品范围。首期支持 Windows x64、macOS arm64；其他平台后续验证。核心离线可用，不需要账户、云端接口或 AI 才能编辑文件。

办公软件最基本的工作是把有语义、有格式、有引用关系的内容持久化，允许局部修改，将其排版为可交互的页面，并与其他软件可靠交换。速度来自减少不必要的工作，而非减少能力。页面是计算结果，不是正文数据源。Markdown 是主工作格式，但标准 Markdown 的表达能力不足以覆盖 DOCX；扩展语法与兼容资产共同构成完整工作文档。

八条底线：

1. 数据完整性：不得静默删除文字、媒体、样式、批注、修订、隐藏对象及未知 OOXML 结构。
2. 双向转换：新建和导入两条路径均可反复编辑和导出，差异可解释、可测试。
3. 实时响应：键入与光标移动不依赖全文件解析、全页重排或文件导出；滚动只绘制所需区域。
4. 单一权威：持久化时扩展 Markdown 及其资源/兼容数据为唯一工作文档；运行时同一版本的内存模型为唯一编辑状态。AST、页面及 PDF 均为派生结果，不可分别编辑造成冲突。
5. 可恢复性：任何写入、合并、保存失败均不破坏上次已提交版本和导入原件；提供撤销、恢复及可审阅的冲突。
6. 自主性：文档可由普通文本工具读取，文件与接口公开；组件可替换，商业授权可追踪。AI 可禁用；不得把用户文档默认上传服务器。

7. 最小核心：核心仅持有维持文档一致性与事务所必需的机制；其他能力通过有版本、可替换的接口接入。最小化不以削弱基本编辑或兼容性为代价。
8. 资源可控：安装体积、依赖、常驻内存、后台服务、缓存和更新残留必须可测、可解释、可回收；不得通过将必要依赖移出安装包来掩盖真实占用。

非目标（首期而非永久取消）：企业权限体系、实时多用户 CRDT、完整 VBA/ActiveX 执行、任意 CSS 运行、云账户、内置模型分发、旧 .doc 二进制写入。不能执行的内容要保留或拒绝，不能伪装成完整支持。

## 2. 技术调研及选型决策

以下为公开项目文档及源码的架构调研，不是运行基准结果。引用的许可证为项目公开许可概况；每一项采用前核对锁定版本及依赖、字体和样例许可。

| 项目/语言 | 已有机制 | Can.word 取舍 |
|---|---|---|
| LibreOffice Writer / C++ [R1] | 独立文档及页面 frame 体系，源码含 idle formatter 状态 | 参考页面失效传播、表格、锚点、导入过滤；作为对照程序，不直接 fork 整个套件 |
| ONLYOFFICE / C++、JS [R2] | 格式转换 core 与 JS word 编辑逻辑分离 | 参考分层、编辑器渲染；AGPL core 不默认进入闭源发行物 |
| Typst / Rust [R3] | 语法、求值、布局、导出分离，comemo 跟踪依赖进行增量计算 | 学习增量布局、缓存、固定页面；不把 Typst 当作 DOCX 双向引擎 |
| Xi Editor / Rust [R4] | rope、delta、快照、增量断行与异步编辑 | 参考可持久文本缓冲与版本化增量；不整体采用旧编辑器 |
| Parley / Rust [R5] | 样式化段落、shaping、断行、双向文字、对齐 | 首选文字布局实验；不等于完整 Word 排版 |
| cosmic-text / Rust [R6] | 字体回退、shaping、文本缓冲及排版 | 与 Parley 同数据比较；只选择一个主要文字布局栈 |
| pulldown-cmark / Rust [R7] | CommonMark 事件、源字节范围 | 首选解析基础；通过受约束扩展语法及源码保留层支持 Can 指令 |
| Open XML SDK / C# [R8] | OOXML 类型和包操作、结构验证 | 独立开发测试验证器与参考实现；不要求最终产品依赖 .NET |
| Tauri 2 / Rust + WebView [R9] | 本地 Rust 核心与系统 WebView 通过消息交互 | 首选桌面壳实验；需与 native 原型对比 IPC、输入法及滚动 |
| W3C CSS Paged Media / Fragmentation / Shapes [R10] | 页面约束、分页与几何排斥区域 | 算法参考，不采用浏览器默认布局作为 Word 兼容标准 |
| EwokOS / C [R13] | 小型内核及用户空间服务，通过 IPC 协作 | 借鉴最小机制、服务边界与故障隔离，不直接引入 OS 内核或照搬全进程 IPC |
| Chromium LayoutNG / C++ [R14] | 内容分割、续排断点与布局约束 | 借鉴分页状态、断点及缓存验证；不内置 Chromium 作为必要依赖 |
| Docen / Parchment（上一轮候选） | Markdown/DOCX 与源数据保留方向 | 不在本轮直接锁定；如需复用，重新核实仓库、许可、版本和实际测试 |

### 2.1 为什么核心选择 Rust，而非全面 C++ 重写

两者都能生成高效原生机器码；性能仍取决于数据结构、缓存、算法和实现。Rust 的优势是安全的所有权和并发边界，以及面向不可信 ZIP/XML/图片输入时降低内存安全风险；并不保证无逻辑错误、无资源耗尽或更快。C++ 具有成熟排版、字体、渲染组件及生态，但新写的核心需要更严格的生命周期与线程安全审查。

默认采用 Rust 实现文档模型、事务、格式转换、排版协调、缓存、文件安全和 CLI。C/C++ 仅用于经过基准验证且许可证适合的成熟组件，例如字体 shaping 或渲染；通过小型 C ABI 封装，不跨边界共享所有权，不允许异常跨越 FFI；所有 unsafe 标注安全不变量及审计测试。UI 默认尝试 Tauri + TypeScript；原生 Rust 界面作为对照。禁止把整篇文档通过 IPC 在每个按键来回传输，也不允许 JS 与 Rust 同时维护可修改的正文副本。若实验表明系统 WebView 无法满足中文输入法、辅助功能或延迟门槛，改用原生壳而非改变核心模型。

### 2.2 选择规则与候选库

优先成熟的 MIT/Apache/BSD 组件。Rust 候选：pulldown-cmark（基础语法）、rope 数据结构（Ropey 或自行封装成熟实现）、quick-xml/zip（OOXML 低层）、Parley 或 cosmic-text（段落排版）、Unicode 分段与双向文字组件、成熟 PDF 生成器及渲染后端。候选不是已确认满足全部要求的依赖；Cortex 必须检查 API、活跃度、依赖许可、漏洞与基准后记录 ADR。PDF 库须支持文本映射、嵌字和矢量输出，否则拒绝作为正式后端。可对照 .NET Open XML SDK 的验证结果。不得因为 Rust 库标称 OOXML 支持就假定保留全部节点。

商业发行前：生成 SBOM，固定 Cargo.lock 与前端锁文件，保留 NOTICE；GPL/AGPL/MPL 等允许商业活动但附带各自义务，不能通过 AI 翻写规避。未批准的强 copyleft 代码不能进入拟闭源核心；参考公开标准与行为测试，独立实现并记录来源。许可证最终策略由产品所有者决定。

## 3. 系统架构与代码边界：微内核思想的应用

EwokOS 的公开架构将调度、虚拟内存、IPC 等基本机制与用户态服务分开 [R13]。Can.word 借鉴其最小化原则，而非将办公软件变成操作系统。小核心不等于每个模块都是独立进程，也不等于总安装体积自然变小。单进程模块隔离、线程调度和进程安全边界应分别选择；只有实测收益和威胁模型能够决定边界。

```text
   Page UI / Source UI / CLI / Agent / file watcher
                       │  typed commands + revision
                       ▼
               Rust minimal Document Core
       document state · node index · transaction · revision
       undo/redo · snapshot · invariant checks · event dispatch
                       │  read-only snapshot / change set
      ┌────────────────┼───────────────────┐
      ▼                ▼                   ▼
  Format + Storage   Layout + Text       OOXML Adapter
  Markdown / log     pagination          import / export
  recovery / assets  display list        opaque preservation
      │                │                   │
  project directory  renderer / PDF      DOCX + diagnostics
                       │
      Optional capability modules: proofing / AI / references /
      advanced import / mail merge / plugins / language packs
```

### 3.1 最小核心的责任与禁止事项

核心是运行时唯一文档状态的所有者，负责稳定 ID、节点与文本索引、语义不变量、事务提交、版本、撤销/重做、快照和增量通知。持久化及恢复由 storage 模块实现，核心只负责确定提交边界、确认可恢复状态及事务顺序。样式、锚点、范围、对象关系等结构必须由模型保存，核心验证引用完整性，但不承担图片布局、文件格式翻译或具体办公功能的策略。

核心不得依赖 UI、WebView、GPU、字体 shaping、ZIP/XML 解析、PDF、AI、网络、OCR、拼写词典、第三方插件或安装器。不得为了简化核心将语义不变量下放给多个互相竞争的编辑器。解析、导入和复杂功能产生候选变更；只有核心事务可修改正式状态。能力模块不能直接写其他模块的私有缓存、任意磁盘路径或原始正文。核心不开网络端口、不自行启动系统常驻守护程序。

### 3.2 模块布局与执行边界

```text
crates/
  can-protocol/   # 窄接口：操作、事件、诊断、版本及能力声明
  can-model/      # 最小文档核心；数据、索引、事务、快照
  can-format/     # Markdown CST/AST、最小源码写回
  can-storage/    # 原子提交、恢复、文件监听、三方合并、资源
  can-ooxml/      # OPC、源映射、兼容数据、双向转换
  can-text/       # 字体 shaping、断行、文字坐标
  can-layout/     # 页面、栏、环绕、脚注、增量排版
  can-render/     # display list、可替换屏幕后端
  can-pdf/        # PDF 输出，复用相同 layout snapshot
  can-cli/        # headless CLI；不依赖 UI
  can-runtime/    # 组合根、任务队列、模块生命周期、能力路由
  can-worker/     # 可选隔离工作进程、资源限额及 IPC
apps/desktop/     # UI，调用核心；不持有独立可写正文
modules/          # 可选语言、AI、扩展适配器（有需求再实现）
tools/            # OOXML 验证、体积检查、基准工具
fixtures/ tests/ benches/ docs/ adr/
```

建议的依赖方向：protocol/model 不依赖高层模块；format、storage、ooxml、text、layout、render、pdf 通过数据契约或窄 trait 组合；runtime 是组合根；桌面和 CLI 分别依赖 runtime。禁止循环依赖与在核心引入可选功能。布局及 PDF 可依赖 text/layout 的公开接口，不要求所有 crate 相互完全独立。实际 crate 数量按边界调整，避免创建大量空壳或过早拆分。

| 执行方式 | 模块/操作 | 原则 |
|---|---|---|
| 同进程直接调用 | 键入、光标、编辑事务、节点索引、热路径缓存查询 | 避免序列化、复制全文和跨进程往返 |
| 有界后台线程/任务队列 | Markdown 分析、排版、字体测量、图片解码、索引、自动保存 | 快照只读；可取消、合并重复任务；交互任务优先 |
| 按需隔离进程 | 高风险外部格式解析、第三方原生插件、AI 推理等 | 启动成本与故障隔离实测；默认最小权限，限制文件、网络、内存、CPU；进程分离本身并非沙箱 |

基本编辑、Markdown、DOCX 导入导出、正常分页、基础 PDF 输出、打印和安全保存须随标准安装提供且离线可用；按需加载不是要求首次办公联网下载。可选的本地模型、额外语言包和第三方插件可独立安装。初版采用编译时组合与任务惰性初始化，不为插件化强制拆成大量 dylib/DLL 或微服务；只有确实节省资源或提高隔离性才使用动态加载/独立分发。对可选功能卸载后，原文档可打开并保留其数据；如缺失精确渲染能力，明确提示并阻止不可靠的严格导出。

### 3.3 通信协议与并发

核心保持单写者。模块使用只读版本快照、增量 ChangeSet、稳定节点 ID 和版本化任务请求。应用内优先借用不可变对象或 Arc/COW 快照；跨进程只传必要数据、资源句柄或有界二进制块，不在每个按键上传整个 Markdown/AST/页面。资源句柄须具有生命周期、范围和访问权限；不能信任插件提交的路径或任意内存地址。外部 Agent 可以使用 CLI/API 或直接修改文件，写入仍经过事务验证。

```json
{
  "protocol": "0.1",
  "requestId": "edit-142",
  "documentId": "doc-1",
  "baseRevision": 107,
  "operation": {"type":"text.replace","nodeId":"p-028","range":[12,18],"rangeUnit":"utf16","text":"artistic practice"}
}
```

版本、范围和 ID 必须核验。事件包含 revision、changedIds、dirtyRanges、diagnostics、sequence；可合并排版失效事件，但不可丢弃已提交事务或撤销历史。慢订阅者使用有界队列；若出现缺口，重取必要快照并重新订阅，不阻塞用户输入。布局结果携带 revision 和环境 fingerprint；过期结果丢弃，UI 不得混合不同版本的坐标进行编辑。后台工作基于快照并允许取消、超时、失败及重试；用户输入不等待 AI、DOCX 导出或索引。保存与 UI 的故障域有明确边界；隔离 worker 崩溃不能损坏已提交文档。核心进程本身崩溃仍需日志恢复，不能声称同进程模块有进程级隔离。

### 3.4 能力生命周期与安全

每个模块登记 id、版本、协议兼容范围、功能、依赖、运行模式、权限、初始化条件、卸载行为与资源预算。内建模块允许静态注册；可选模块执行 discover → verify → initialize on demand → run → idle → release；取消、退出、失败重启都必须有测试。默认不枚举全磁盘、不全量加载词库、不启动模型、不创建大量空闲线程。AI 禁用时基本编辑、保存和导出必须通过离线测试。进程间通信采用本地受限端点，不在局域网暴露服务；外部扩展默认不具备网络和文档写权限。二进制、插件和更新须有可验证来源、签名/哈希、版本兼容检查及失败回滚。扩展协议与文档格式版本独立演进；未知指令不得被旧版本静默删除。

### 3.5 技术决策验证

Cortex 在 M0 先验证核心依赖图、独立 headless 构建、模块启动顺序、内存快照及队列；在 M2/M3 测量直接调用、后台队列和进程 IPC 的 p50/p95/p99、实际复制字节数、启动及内存成本。微基准至少包括 128B/4KiB/1MiB 负载和批量修改，再用真实文档验证端到端性能。不能仅以微基准替代输入延迟。若某独立进程没有足够安全/资源收益且阻塞热路径，应重新评估边界；不因追求小核心而移除正确性约束。

## 4. Markdown 原生格式与数据契约

沿用附录 reference-v0.1/SPECIFICATION.md 的 CommonMark 0.31.2、GFM 选定扩展、YAML 与 remark-directive 风格指令。Can 扩展的 Rust 解析器应输出带范围的 CST（保留注释、空白、未知指令）和语义 AST，不能把纯 HTML 作为权威数据。规范新增约束：源码最小修改与确定性规范化为两种不同的写出模式；UI 编辑使用前者，用户主动格式化才使用后者。无修改的源文件原则上字节不变。普通 Markdown 不要求额外文件，不要求 ID；复杂布局、批注或引用必须持久化稳定 ID。段落、run、图片、表格单元格、节及各 story 均有明确作用域。

工作目录：document.md（正文及可编辑样式）、assets/（媒体）、.can/manifest.json（版本、资源与提交记录）、.can/source-map.json（来源定位）、.can/original.docx（原始不可变快照）、.can/objects/（未知对象及依赖）、.can/review.json（无法安全表示在源文本中的审阅状态）。复杂文档的工作格式为整个目录/包；单独拷贝 .md 不等于完整文档。禁止用 sidecar 保存另一份独立正文。可选打包形式 .canword，ZIP 内相同目录结构，解包后可直接供 Agent 使用。

```markdown
---
can-format: "0.1"
page:
  size: A4
  margin: ["25mm", "25mm", "25mm", "25mm"]
---

# 研究计划

<!-- can:id=p-001 -->
本段说明研究背景。

::image[装置现场]{id="fig-001" src="assets/work.png" width="45%" anchor="p-001" align="right" wrap="square" gap="3mm"}

::pagebreak

## 方法
```

内部类型：DocumentSnapshot{revision, text, syntax, nodes, styles, objects, sections, compatibility}；NodeId 为不随页码/字符位置变化的标识；OriginRef 记录 part、XML 节点定位与原属性；TextRange 内部用 UTF-8 字节范围，API 明示 UTF-16 code units 与 revision（兼容 v0.1），映射双向可验证。用户删除、移动光标遵守 grapheme cluster；CJK、emoji、RTL 与组合字形分别测试。长度统一用整数 EMU，高精度计算后按目标字段单位量化；1mm=36000 EMU，1pt=12700 EMU=20 twips；字体大小、行距及百分比按其 OOXML 专用单位处理。

### 4.1 事务接口

```text
apply(base_revision, [ReplaceText(node_id, range, text),
                      SetAttrs(node_id, attrs),
                      InsertNode(parent_id, index, node),
                      MoveNode(node_id, parent_id, index), DeleteNode(node_id)])
  -> {revision, change_set, changed_ids, diagnostics, conflicts}
```

事务整体提交或整体回滚。文本缓冲、模型与源映射共同推进；所有范围基于指定版本。事务须包含反向操作或共享快照以便撤销。不可在 UI 与 Agent 同时改写源文件时采用最后写入者获胜。源文件外部编辑按基线/本地/外部三方合并；不确定的锚点关系需提示。源文件输入非法时保留外部草稿及最后有效模型，明确显示未提交状态；不能自动用旧版本覆盖用户写入。

## 5. 双向转换引擎

核心区别：格式转换是结构映射，而不是 DOCX→HTML→Markdown→DOCX 的反复重建。DOCX 的 OPC 关系图与 XML 元素的顺序、命名空间、兼容标记必须有明确处理。

### 5.1 导入和新建导出

导入：安全解包 → 关系图 → 样式/主题/编号/settings → 所有正文 story（主文档、页眉页脚、脚注尾注、文本框等）→ 可编辑语义 → Markdown + 资产 + 来源映射 + 未识别对象。对 Strict/Transitional 及兼容标记识别；未知对象保存其部件、依赖关系与原始顺序。禁止自动执行宏、ActiveX、脚本或获取外链。新建 Markdown 导出直接生成合法 OPC、WordprocessingML、DrawingML、OMML 及各引用；不依赖原始 DOCX 模板存在。

### 5.2 导入文档的增量回写

以不可变原包作为基线。每次提交建立语义 diff；导出只重写脏 XML 节点及必要的依赖部件，其余部件未压缩字节不变。未改段落保留原始 XML；改段落对 run 范围精确修改，保持未受影响的直接格式、书签、超链接、批注范围和修订。不能只按可见文本重建整个段落。对跨节点的范围标记、编号、关系 ID、字段结果及 AlternateContent 建立依赖图；改变已知对象时仍保留无冲突的未知属性。删除含未知数据的对象必须确认。若支持不到位，strict 模式阻止导出，不偷偷扁平化对象。原包无修改时直接复制，SHA-256 一致。

原始数据保留不能保证所有修改都可无损进行：例如修改数字签名文件将使签名失效，合并含未知字段的段落可能需要用户选择。未知对象的“保留”与“可编辑/正确渲染”必须分开标注。

### 5.3 具体映射与双向不变量

| 结构 | Markdown 表达 | OOXML 目标 | 不变量 |
|---|---|---|---|
| 普通段落/行内文字 | 文本、标记、span 属性 | w:p / w:r / w:rPr | 字符及有效样式不变 |
| 样式和列表 | YAML、style 引用、列表 | styles.xml / numbering.xml | 继承链及重启行为 |
| 图片 | 标准图或 image 指令 | wp:inline / wp:anchor + media | 原图哈希、尺寸、锚点、裁切 |
| 表格 | GFM 或 table/row/cell 指令 | w:tbl / gridSpan / vMerge | 网格覆盖和可编辑文字 |
| 节/分页 | section、pagebreak | w:sectPr / w:br | 节边界和页配置；自动分页不固化 |
| 页眉脚/脚注 | header/footer/note | 各 part、reference | story 与关系正确 |
| 批注/修订 | 稳定范围 + review 数据 | comments / w:ins / w:del | 不自动接受、丢弃 |
| 公式 | LaTeX 子集/opaque | OMML | 语义可逆子集；其余保留 |
| 域/内容控件 | field/结构化对象 | w:fldChar / w:sdt | 不用显示缓存取代域 |
| 其他 OOXML | opaque ref | 原子树及依赖 | 无声损失为零 |

具体字段见附录 OOXML-MAPPING.md。新建往返 compare(normalize(import(export(doc))), normalize(doc))；允许字段规定的单位量化，不能以统一误差替代。对源文件编辑，校验变更范围之外的内容、资产与语义属性，以及关系闭包。对自有动态百分比等无法裸 DOCX 无损表达的特性，可在项目元数据中保留；可选嵌入 custom XML 经真实 Word 保存测试后再采用，不能假定 Word 永远保留它。裸 DOCX 重导入若丢失动态行为须报告。

导出模式 strict（默认，阻断未授权损失）、compatible（显式批准可编辑降级）、visual（显式批准局部视觉固化，标记不可编辑）。PDF 不参与可编辑往返。每次导出输出 machine-readable report：feature、nodeId、origin、severity、action、lossType、message；按内容/结构/视觉/编辑性分类。任何阻断错误返回非零 CLI 状态。

## 6. 排版计算：网页算法为参考，Office 结构为约束

不采用 HTML contenteditable 全文作为布局，也不将 CSS Grid 任意能力开放给主格式。所有公开排版属性先定义 DOCX 对应结构、动态特性保留方式和降级策略。CSS Paged Media、Fragmentation、Shapes、Page Floats 提供参考；Word 的字体度量、节、表格和浮动对象兼容选项必须单独建模。

### 6.1 文本和图片

文本：样式解析、字体匹配、script/language 切分、bidi、字形 shaping、断行、行内对象基线、对齐与 hit-test。文字坐标必须能映射至源码范围，支持光标、选择、IME、复制及无障碍。段落布局缓存 key 包含文本、有效样式、字体环境、语言、栏宽、排斥区与兼容设置。不能只缓存字符串宽度。

图片有永久 ID，原始资产不可破坏，裁切/旋转是属性。行内图参与行盒；浮动图相对页、栏、段落等参照定位，仍绑定 story 内段落。四周环绕使用矩形排斥区，紧密/穿越型使用多边形轮廓；后者不能等同于图片透明区域。衬于文字下/浮于文字上用 none 环绕及 behindDoc 层级表达。支持禁止重叠、固定位置、随段落移动、尺寸与 DPI、alt、图注、图层顺序。

例：A4 210×297mm，左右 25mm，正文宽160mm。45% 图宽72mm，图文间距3mm；右浮图的文字宽85mm。导出图宽2592000 EMU，间距108000 EMU。实际行布局：求图片轮廓与行的垂直带相交的排斥区间，从栏宽减去，按 wrap-side 选择可用区间，重新断行；考虑旋转、跨页、锚点与相邻对象相互影响。图尺寸或位置改变应只使依赖页失效，移动到下一页时回溯原页。用户拖动时用即时预览，提交最终事务后异步精确排版。

多图布局参考 CSS Grid，但首期用固定表格及独立可编辑图像表达。禁止以整页截图替代真实 DOCX。复杂组合可能需要 DrawingML 或局部降级，必须明示。

### 6.2 分页算法及缓存正确性

页面输入为统一 DocumentSnapshot 和 LayoutEnvironment（字体哈希、纸张、兼容设置、排版算法版本）；输出 PageLayout{page_id, revision, columns, lines, glyphs, objects, source_ranges, outgoing_state}。自动页码与页边界是派生信息。显式分页、分节、脚注、跨页表格、标题与下文同页、孤行控制、重复表头、行不可分割、图锚点和页依赖字段共同决定分页。页面依赖包括此前的编号状态、未放置浮动对象、续表、脚注与节状态。

```text
on_commit(delta, revision):
  dirty = dependency_graph.invalidate(delta)
  start = earliest_affected_page(dirty)  # 允许向前回溯
  schedule_cancelable_layout(snapshot(revision), start)

layout(snapshot, start):
  state = previous_verified_boundary(start)
  while content_remaining(state):
    page, state = place_page(state, styles, fonts)
    resolve_floats_and_note_reservations_with_bounded_iteration(page)
    verify_constraints_or_emit_deterministic_diagnostic(page)
    publish_page_if_current_revision(page)
    if equal_boundary_state_and_valid_suffix_dependencies(state):
      reuse_suffix(); break
  update_page_dependent_fields_with_bounded_iteration()
```

缓存恢复条件必须比较边界状态与后续依赖版本，不能仅比较页高、段落数或页码。通过全量冷排版作为 oracle 验证增量结果等价。全局样式、字体、页边距或目录变更可能使全篇失效；这是合理成本，但不得阻塞键入。浮动图/脚注循环须有迭代预算、确定性降级及诊断，不可无限循环。Word 兼容视觉差异需要以真实 Word 渲染核验，不能承诺跨平台逐像素相等。

### 6.3 渲染与界面

Rust 输出统一 display list（字形及坐标、矢量、图片、裁切、语义映射）；屏幕和 PDF 使用同一冻结布局快照。UI 只订阅视口及缓冲页、选区及修改事件；支持 GPU 加速但软件回退可用。分层绘制正文、选择区、光标、批注与拖动预览，光标闪烁不触发正文重排。使用页面虚拟化和按需图片解码；屏幕缩略图与原始图片分离。PDF 保持可选择/搜索文本，嵌字授权合规，避免整页位图。屏幕渲染与 PDF 同一布局不表示 Word 导出在另一字体环境下绝对相同。

优先实现真实输入、中文 IME 预编辑、undo/redo、选择、滚动、复制粘贴、快捷键、基础读屏语义。Canvas/WGPU 不自带这些能力；若选择 Canvas，必须实现辅助 DOM 或平台 accessibility 适配与系统 IME 桥接。UI 不允许做成仅显示分页预览的假编辑器。

## 7. 性能工程与流畅使用的验收标准

不要用“Rust 更快”“原生级流畅”等形容词作为验收。所有延迟指标均为拟议工程预算，不是实测结果。先在真实硬件建立基线，再通过 ADR 修订无法合理达到的阈值；不得为通过测试删减正确性功能。基准固定 release 构建、OS/字体/依赖版本、电源状态、刷新率和样本哈希。至少测试 Windows x64（16GB、普通集成显卡）与 Apple Silicon macOS（16GB）；另测试低内存 8GB 设备作为压力组。记录机器实际配置，而非伪造型号。统计 p50/p95/p99、峰值和稳态 RSS、CPU、重排页数、缓存命中率；UI 端指标包含实际输入到屏幕呈现，不只测 core 函数耗时。

### 7.1 性能预算

| 指标 | 目标（拟议） | 测试方法 |
|---|---|---|
| 键入到可见文字/光标更新 | p95 ≤ 50ms；p99 ≤ 100ms | 10、100、300 页样本，中英文和 IME；测呈现时间而非 IPC 返回 |
| 滚动/拖动图像 | 60Hz 环境 p95 帧间隔 ≤ 20ms，p99 ≤ 33.3ms | 复杂页面连续滚动与拖拽 30s；记录长帧 |
| 普通段落局部编辑 | 可视区精确布局 p95 ≤ 100ms | 中间页与末页，各 100 次；与全量布局结果比较 |
| 空白启动 | p95 ≤ 1.5s（热）、3s（冷） | 10 次以上独立启动，记录初始化过程 |
| 10 页普通 DOCX 首个可编辑页面 | p95 ≤ 1.5s | 含本地图片，字体已安装；校验完整导入继续进行 |
| 100 页/20MB DOCX 首屏 | p95 ≤ 3s | 分离首屏与全文完成时间；未校验区域不可误标为可安全编辑 |
| 100 页/20MB 普通文档完整导入/导出 | 各 p95 ≤ 5s（不含 Word 外部验证） | 本地 SSD，严格转换，资产完整 |
| 外部小型 Markdown 修改 | p95 ≤ 300ms 至可见变更 | 从写入结束起测，含 watcher debounce；冲突需可见 |
| 100 页常规文档稳态整应用内存 | ≤ 500MiB 初始预算 | 包含 WebView 子进程，区分压缩文件与解码资产 |
| 空闲、关闭文档 | 低空闲 CPU；关闭后回收文档及缓存 | 重复打开关闭 20 次；记录 RSS 曲线，无持续增长趋势 |

以上阈值不适用于任意文件大小或全部复杂场景。对于 300–1000 页、超大媒体、全局样式修改、目录更新等重任务，要求 UI 保持可操作，显示真实进度、可取消，最终布局正确。任务完成延迟单独报告；不得将旧页面假装为新版本的准确结果。正式发布前确定并冻结 SLO 与环境。

### 7.2 降低计算复杂度的具体策略

文本缓冲使用 rope/piece-table 类结构，避免每次编辑复制全文。解析首期允许后台全量重建作为正确性基线，但不能阻塞交互；随后根据源范围、引用定义、列表/围栏/容器语境和安全同步点执行局部解析。Markdown 具有跨块依赖，必须允许扩大失效范围；不能断言所有输入只影响一行。缓存按版本与依赖管理，采用预算化 LRU，图像解码尺寸按视口与缩放决定。文档模型采用局部变更或 copy-on-write 快照，不在每键深拷贝全部节点。UI IPC 传递小型操作/增量渲染信息，图像采用本地安全资源句柄或二进制通道。避免对整页重复 JSON 序列化。排版按阅读顺序处理依赖，独立对象测量与资源解码可并行，不能无视跨页依赖盲目并行。

Rust vs C++ vs WebView 评估：比较相同算法、数据集、正确性条件和 release 编译；先用 profiling 确定解析、字体、图像、分页、IPC、绘制或分配开销中的实际热点；再比较候选组件。不同项目的启动时间和功能覆盖不可直接等同于语言速度。没有证据不切换语言，不为性能预先重写稳定库。

### 7.3 基准语料

B01：10 页中文与英文普通文字；B02：100 页论文，脚注、引文、公式、图表；B03：100 页复杂表格及分节；B04：30 页图文作品集，20MB 压缩资产；B05：300 页报告；B06：1000 页纯文本压力文档；B07：大量高分辨率图片和混合方向文字；B08：含审阅、字段、未知 OOXML 的 Word 原生文档。生成器固定 seed；真实样本合法授权，保存来源和版本，不上传私人文档。每个语料执行首次打开、连续输入、删除、选择、滚动、图片拖动、全文样式修改、保存、导出、外部写入、撤销、关闭。对比 Word/LibreOffice 时记录可比行为及不同功能覆盖，不把参考工具当作性能保证。

## 7.4 软件体积、依赖、磁盘资源与后台服务治理

本节与第 7 节性能预算共同作为硬性工程门槛。所有数字均为 v0.3 初始设计预算，尚未测得；基准先行，超出目标必须提出 ADR、数据和解决方案，经批准才能改变预算。不能通过移出安装包、关闭安全检查或删减基本功能来通过验收。

### 7.4.1 计量口径和预算

| 指标 | 初始目标 | 计量方式 |
|---|---:|---|
| 独立最小核心编译产物 | ≤10 MiB | 以可复现的 release stripped 核心探针产物及无核心空壳差值辅助测量；静态链接贡献另记，不能将 rlib 大小等同于最终程序 |
| 单架构标准安装占用 | ≤100 MiB | 所有必要程序文件、引擎、资源和辅助进程展开后合计；不含用户文档与用户自选模型 |
| 安装下载包 | 初始 ≤60 MiB | 分别统计 DMG/ZIP/MSI/NSIS 的实际下载字节；非压缩安装占用替代指标 |
| 必需外部运行时 | 单列实际新增磁盘占用 | 预装系统 WebView 单列为共享前提；若需另装运行时，计入实际净新增总量，100 MiB 目标不能借此绕过 |
| 基础运行缓存 | 默认软限 256 MiB，硬限 512 MiB | 可再生缩略图、排版、字体缓存等；预先检查分配与淘汰，临时空间另计 |
| 常规编辑稳态内存 | 100 页 ≤500 MiB | 包含辅助进程和 WebView；共享页按平台可用指标区分，报告 RSS 与可归属占用 |
| 关闭文档后的回收 | 20 次循环无持续增长 | 比较暖机基线、稳态和峰值；缓存须在预算内，内存分配器保留空间不直接判为泄漏 |
| 空白应用空闲 CPU | 初始平均 ≤1% 单逻辑核等效 | 暖机后无输入、无活动任务时采样 60 秒，记录平台与测量单位 |
| 不必要常驻后台服务 | 0 | 退出应用后无无任务辅助进程；显式授权的后台任务例外且可关闭 |
| 重复可共享模型资源 | 0 份重复内容（可选资源） | 按内容哈希核对；未来跨产品可共享，不要求 Can.word 依赖 Can.core 常驻服务 |
| 反复升级残留 | 无无界累积 | 保留当前版本和至多一个受控回滚版本；连续升级与失败恢复测试 |

同时报告逻辑字节与实际占用块；macOS APFS 压缩/克隆、Windows 稀疏文件及共享运行时可能导致不同计量结果，需注明。用户文档、原始 DOCX 兼容快照、资产、审阅记录、自动恢复日志属于数据完整性所需资产，不得当作可清除缓存；应单独统计并提供明确的归档/清理规则。不可删除用户未确认的历史。大文档导入、导出和更新需要临时空间，预检可用容量并显示实际峰值，不以删减原数据解决空间不足。

### 7.4.2 安装、资源与缓存分离

macOS 应用包发布后保持不可变：禁止将日志、文档、缓存、模型下载、索引和运行中生成的文件写入 `.app/Contents`。签名更新采用平台支持的替换/安装流程，而非修改已签名包内部的可执行文件和资源 [R17]。数据默认存放平台标准目录；macOS `~/Library/Application Support/Can.word/`（设置、持久状态及可选资源）、`~/Library/Caches/Can.word/`（可再生缓存）、系统日志/临时目录；Windows 使用对应的用户本地 AppData 等平台目录，路径使用系统 API 解析，遵守沙箱。用户选定的文档项目仍保存在用户工作目录，Agent 可直接访问授权路径。

资源分为必要内建资源、用户安装的可选资源、用户文档资源和可再生缓存；分别登记来源、版本、哈希、用途、大小与引用计数。可选资源经用户授权下载，校验签名或可信清单，原子安装，支持查看/卸载；如有共享引用，不能误删其他文档/模块所需资源。压缩图片原件不能因去重改变内容，缩略图按资产哈希+尺寸+渲染版本缓存，默认 LRU 或等价策略；后台任务读取有界缓存、对低磁盘空间做退避，禁止每次打开文件创建永久副本。提供“存储使用情况”界面及 CLI，分别显示应用、必要运行时、可选模块、缓存、临时文件、恢复数据与用户文档；仅可清除可再生资源。首期只实现 Can.word 的资源登记与治理，预留未来共享内容存储接口，不提前开发其他 Can 产品。

### 7.4.3 构建与依赖审计

每项新依赖必须记录理由、版本、来源、许可证、传递依赖、启用 feature、二进制/安装增量、启动/内存影响、替代方案及安全风险。优先使用已有组件的窄能力，避免同时引入两套主字体 shaping、PDF 或渲染栈而无基准依据。开发工具、测试 fixture、源代码、node_modules、Python 虚拟环境、编译器、Cargo target、调试符号、重复架构和无用语言资源不得打入生产包。禁止通过 `include_dir` 等方式无意把工程根目录嵌入产物。macOS arm64 与 Windows x64 独立打包；Universal 包如有需求另列，不作为默认体积基准。

以真实 release 构建比较 opt-level 2/3/s/z、LTO、代码生成单元和 strip 的体积与运行时间；Cargo 支持这些配置 [R15]，Tauri 官方也提供体积优化建议 [R16]。保留外部调试符号供崩溃诊断。不得为节省字节盲目选择 panic=abort、取消溢出检查或更改安全行为。先 profile 后决定，保持可复现和独立架构构建。

CI 在每次主分支合并/正式发布前运行：依赖图与 feature 检查、SBOM 及许可证/漏洞审计、release bundle 文件清单（路径/字节/哈希/架构/模块归属）、核心大小探针、冷/热启动、安装占用差异。建议工具：`cargo tree -e features`、`cargo tree -d`、`cargo metadata --locked`、适用于平台的 cargo-bloat/llvm-size/otool 或 PE 分析器；前端输出 bundle 分析。构建目录、应用安装目录与用户数据目录分别测量。体积报告以实际构建为准，缺少平台构建标记未测。

与上一已批准 release 比较：单项新依赖或文件导致 ≥1 MiB 增量须说明；总体安装增长超过 5% 或 5 MiB 中较小者，须经过审查；超出绝对预算阻断发布。首轮无历史基线时建立基线，不伪造增量。记录每个模块的初始/启用/停用/卸载成本；不可将所有可选模块预加载后称为按需。构建依赖和运行时依赖分离；同一依赖若多版本并存，评估统一版本风险，不能强制合并破坏兼容性。macOS 包应在签名前完成 stripping 等构建操作，签名后不得原地修改。

### 7.4.4 macOS 体积增长复现测试

此前用户观察到 Can.pdf/CamPDF 体积持续增长，尚未提供安装目录或测量日志，原因未知；本规范不假定该软件采用 Electron 或存在特定泄漏。Can.word 必须主动防止同类问题。测试对干净安装记录 `.app` 展开体积与文件哈希清单，然后分别运行：首次启动/空闲、重复打开同一文件、打开不同文件、反复导入导出、使用可选能力、清除缓存、连续升级与失败回滚。每一步测量应用包、Application Support、Caches、临时目录与进程树。正常使用后 `.app` 内容哈希应保持不变；缓存受预算约束；必需恢复数据与用户文件单独记录；退出后无非必要进程。升级后旧构建不得层层叠加，且失败时可恢复旧版与文档。可用 `du -sk`、`find` 和 SHA-256 清单等只读检查建立基线，禁止对未知目录执行自动删除。测试同样在 Windows 进行。

## 8. 文件持久化、安全和 Agent 工作流

文档内存事务与磁盘提交区分。保存使用写临时文件、校验、同步及同卷原子替换；多文件项目不能假定多个 rename 构成原子事务。采用提交日志/版本清单最后发布的协议，新增资产先落盘，提交指针绑定清单与哈希；恢复时识别半完成事务，保留可恢复草稿；Windows 锁文件和共享盘异常应单独处理。工作文件 document.md 对 Agent 可见，外部变更不属于已提交快照，校验后进入事务；冲突留副本。不可覆盖未经确认的外部写入。磁盘满、进程终止、资源损坏、云同步竞态均要故障注入。导入原件默认不覆盖。

CLI 合同（首期必做）：

```sh
canword import input.docx --out project/
canword validate project/ --json
canword inspect project/ --json
canword export project/ --format docx --mode strict --out output.docx
canword export project/ --format pdf --out output.pdf
canword diff project/ --base REV --json
canword apply project/ --base REV --patch changes.json --json
canword bench --suite core --out results.json
```

具体参数可由 ADR 细化，但必须保持稳定、可脚本化、非交互、明确退出码。JSON 诊断包含版本、文件范围和修复建议；日志输出 stderr，结构化结果 stdout；不得将正文、API Key 或秘密默认写入遥测。Agent 写入普通 Markdown 无需 API，复杂操作优先使用事务接口。MCP 是后续接口适配层而非必需依赖。Agent 不拥有自动执行嵌入内容和覆盖任意文件的权限；所有外链、网络访问、写入范围由本地权限控制。

文件威胁模型包括 ZIP bomb、路径穿越、外部实体、循环关系、超大 XML 深度、图片解压耗尽、恶意字体、HTML 脚本、宏、远程资源、符号链接逃逸、插件权限与不受信任的文档提示词。默认禁止外部实体及自动网络请求；限额、取消、隔离及明确诊断。加密、DRM、数字签名、保护及宏文件分别检测，不静默移除限制，不自动执行。安全测试不只覆盖崩溃，也检查是否写出工作目录、联网或损坏原件。

## 9. 完整 Office 功能矩阵与交付策略

每项功能必须分别标记 P（保留）、I（导入）、E（可视编辑）、X（导出）、V（视觉验证）、A（Agent 可操作）。状态为 unsupported/experimental/tested；不能因保留 XML 就标记可编辑。逐项参考 Word 桌面功能，建立 fixtures 和测试 ID。阶段目标不等于取消剩余功能。

| 功能域 | 最终范围 | 优先阶段 |
|---|---|---|
| 文本、样式、查找替换、撤销、剪贴板、文件管理 | 完整基本办公操作、命名样式、快捷键、恢复 | M0–M3 |
| 页面、节、栏、页眉脚、页码、打印 | 纸张/方向/边距/装订线、奇偶页、首页 | M1–M4 |
| 图片、图文环绕、图形、文本框、图表 | 7 类常用环绕、裁切旋转、浮动、组合、绘图 | M1–M5 |
| 表格 | 合并拆分、嵌套、跨页、重复表头、自动尺寸 | M1–M4 |
| 学术出版 | 脚尾注、数学、题注、目录、索引、文献及交叉引用 | M4–M5 |
| 审阅 | 批注、修订、比较、合并、限制编辑 | M4–M5 |
| 国际化、无障碍 | CJK、RTL、竖排、复杂脚本、读屏、键盘导航 | M2–M5 |
| 邮件合并、模板、表单、内容控件、域、宏、嵌入对象 | 完整用例及逐项兼容策略，专有接口另行评估 | M5+ |
| 协作、分享、语言、朗读、插件 | 本地独立功能优先，网络服务可选 | M5+ |

VBA、ActiveX、OLE、IRM 等专有或平台绑定功能必须制定兼容和安全方案；无法合法或技术上完整支持时明确标记，不预先承诺无差异替代。旧 .doc、ODT、HTML、EPUB 可通过明确适配器扩展，但 DOCX 与 Markdown 为首要工程目标。

## 10. 验收、里程碑和阻断规则

所有阶段共用测试体系（新增最小核心与资源验收的详细执行规则见 GATES.md）：单元测试、属性测试、fuzz、往返语义测试、源部件哈希及依赖图测试、增量与冷排版对照、视觉 golden、人工 Word 验证、故障注入、性能基准。对字体、OS、Word 版本和测试输入进行版本化。没有 Word 桌面实测只能标记“结构验证通过，Word 视觉/编辑性待验证”。Open XML SDK 验证不等于 Word 能打开或排版正确。Office 的页数差异逐项分类，不掩盖在平均分内。

硬性门槛：无修改的原 DOCX 往返哈希一致；局部修改之外的受保护数据零未授权损失；所有支持范围内的 fixture 通过；输出 Word 打开不要求修复（需实测）；增量结果与冷排版语义一致；PDF 与本软件同一 PageLayout 页数一致，坐标误差目标 ≤0.5pt（不含抗锯齿，非 Word 像素一致承诺）；损失须报告；未授权文件覆盖为零；崩溃恢复通过。每阶段不能用总体通过率抵消严重缺陷。

| 里程碑 | 实施工作 | 进入下一阶段的门槛 |
|---|---|---|
| M0 / 技术验证 | 最小 Rust workspace、核心依赖边界、格式解析/CST、模型/事务、CLI 骨架、依赖及体积 ADR | CommonMark/GFM 选定测试、扩展语法、稳定序列化、非法输入及恢复测试通过；无 UI 依赖；核心大小基线与架构检查通过 |
| M1 / 转换核心 | OPC/OOXML，正文/样式/列表/显式分页/基础图表格，原包回写及诊断 | 新建往返与原包局部改动测试；Open XML 验证；Word 实机待办有证据，不可声称完全兼容 |
| M2 / 排版 | Parley/cosmic-text 比较，页面、图像环绕、文本坐标、增量布局、PDF | 冷/增量等价、图像定位、页边界、CJK/RTL、输出一致性及性能基准；测量后台任务、增量通信和取消开销 |
| M3 / 日常编辑 | 桌面原型、中文 IME、选择、滚动、拖图、撤销、外部同步、保存恢复 | 真实交互 E2E、性能预算、冲突处理、Win/Mac 测试；安装、缓存、进程生命周期及签名包不变测试；不存在假编辑器 |
| M4 / 深度兼容 | 复杂表格、节、页眉脚、编号、脚注、公式、修订批注 | 各领域 P/I/E/X/V/A 独立验证，实际 Word 测试及复杂样本 |
| M5+ / 完整办公 | 完成功能矩阵、无障碍、安全、安装更新、插件、商业许可证审查 | 发布前冻结功能范围与 SLO，明确尚不支持项；不能无证据宣称完整替代 Word |

M1 的 Word 实机验证如果暂时无法运行，可继续不依赖该结论的技术实验，但必须记录阻断项；不能宣告 M1 验收通过或面向用户发布。Cortex 不得自动跨过实质风险门槛。对前一版 TESTS.md 的 T01–T24 全部保留，在此基础新增 P01–P10：输入延迟、滚动、局部布局、全局重排不阻塞、首屏、内存、关闭回收、取消任务、外部编辑延迟、增量与全量对照。另增恢复故障注入和并发保存冲突测试。v0.3 新增架构测试 A01–A08、资源测试 S01–S10 与独立兼容性门槛，定义见 GATES.md；不得覆盖或删除 v0.1 的同名原始测试编号，报告使用命名空间。

## 11. 对 Cortex 的执行要求

首先检查当前仓库（若已有代码先读，不删除历史）；读取本白皮书及 reference-v0.1。创建 ADR，明确采用 Rust 的原因、最小核心边界、线程/进程策略及可替换接口；锁定候选库和许可证。先建立依赖方向检查和大小报告脚本，测量最小核心基线；不为未来其他产品提前建设服务平台。首先实现 M0 + M1 的最小可运行转换切片：普通 Markdown、扩展图片、样式、简单表格、显式分页；DOCX → Markdown → DOCX；原件直接复制与局部文字修改。用合成样本及合法 Word 原生 fixture，运行实际命令、测试与验证。不要先创建大量 UI 或空壳模块，也不要一次性交付所有 Office 功能。若时间允许，建立 M2 独立文字/分页基准，而非提前承诺生产引擎。

每次迭代必须交付：可构建代码、可重复运行命令、测试日志、失败清单、性能原始数据（有实测才填写）、功能矩阵、ADR、体积与资源报告、模块依赖及进程生命周期证据和下一步阻断项。没有测试的能力不能标记完成；禁止伪造截图、测试数据、Word 运行结果、许可证结论或将 TODO 当实现。遇到关键模型矛盾时先修规范和映射，不用临时转换脚本遮盖核心问题。所有改变格式规范的决定单独记录兼容版本和迁移方式。

## 12. 参考资料（公开架构与标准）

[R1] LibreOffice Writer 布局根节点源码（含 idle format 标志）：https://cgit.freedesktop.org/libreoffice/core/tree/sw/source/core/inc/rootfrm.hxx?id=49c2b9808df8a6b197dec666dfc0cda6321a4306

[R2] ONLYOFFICE DocumentServer 架构与组件：https://github.com/ONLYOFFICE/DocumentServer ; core 许可：https://github.com/ONLYOFFICE/core ; SDKJS：https://github.com/ONLYOFFICE/sdkjs

[R3] Typst 编译器架构：https://github.com/typst/typst/blob/main/docs/dev/architecture.md ; comemo：https://github.com/typst/comemo

[R4] Xi Editor Rust 核心：https://github.com/xi-editor/xi-editor ; 增量计算案例：https://github.com/xi-editor/xi-editor/blob/master/docs/docs/rope_science_11.md

[R5] Parley：https://github.com/linebender/parley ; API：https://docs.rs/parley/latest/parley/ ; 许可：https://github.com/linebender/parley/blob/main/Cargo.toml

[R6] cosmic-text：https://docs.rs/cosmic-text/latest/cosmic_text/

[R7] pulldown-cmark：https://github.com/pulldown-cmark/pulldown-cmark

[R8] Microsoft Open XML SDK：https://github.com/dotnet/Open-XML-SDK ; 验证器：https://github.com/dotnet/Open-XML-SDK/blob/main/src/DocumentFormat.OpenXml.Framework/Validation/OpenXmlValidator.cs

[R9] Tauri 2 架构：https://v2.tauri.app/concept/architecture/

[R10] W3C CSS Page：https://www.w3.org/TR/css-page-3/ ; Fragmentation：https://www.w3.org/TR/css-break-3/ ; Shapes：https://www.w3.org/TR/css-shapes-1/ ; Page Floats：https://www.w3.org/TR/css-page-floats-3/

[R11] CommonMark：https://spec.commonmark.org/0.31.2/ ; GFM：https://github.github.io/gfm/ ; remark-directive：https://github.com/remarkjs/remark-directive

[R12] ECMA-376：https://ecma-international.org/publications-and-standards/standards/ecma-376/ ; WordprocessingML：https://learn.microsoft.com/en-us/office/open-xml/word/structure-of-a-wordprocessingml-document

[R13] EwokOS 公开源码及架构说明：https://github.com/MisaZhu/ewokos （本轮参考其最小内核和用户态服务机制，未运行该系统，不引入其代码或性能结论）。

[R14] Chromium RenderingNG fragmentation：https://developer.chrome.com/docs/chromium/renderingng-fragmentation

[R15] Cargo build profiles：https://doc.rust-lang.org/cargo/reference/profiles.html

[R16] Tauri App Size：https://v2.tauri.app/concept/size/

[R17] Apple macOS Code Signing：https://developer.apple.com/library/archive/technotes/tn2206/ ; Updating Mac Software：https://developer.apple.com/documentation/security/updating-mac-software

**结论：** Can.word 的长期技术资产是可验证的 Markdown 办公格式、可靠的 DOCX 双向转换器，以及维持文档一致性的最小高性能核心。完整办公能力通过可替换模块逐步实现，功能数量不能成为性能衰退、依赖重复和体积无界增长的理由。先证明正确性，再证明日常操作流畅与资源可控，最后扩展至完整办公范围。
