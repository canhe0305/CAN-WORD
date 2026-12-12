# Can.word 开发记录

## 2026-12-12 · Bundle ID 迁移为 `app.can.word`

- **变更范围**：仅修改 [Info.plist](apps/desktop/Info.plist)（`CFBundleIdentifier` 与 `CFBundleURLName`）及 [build_desktop.sh](tools/build_desktop.sh)（`codesign --identifier`），未改动任何界面代码。
- **验证**：`sh tools/build_desktop.sh --debug` 构建通过，`codesign --verify --deep --strict` 校验通过，`codesign -dvv` 确认 `Identifier=app.can.word`。
- **待用户确认后执行**：退出 `/Applications` 中的旧版并删除后，再安装新版并执行 `lsregister -f` 重新登记 `.docx` 关联。

## 2026-12-12 · 接入 CAN 系列：`canword text`、`canword mcp` 与 `~/.can/apps` 注册

- **`canword text <docx|md|项目目录> [--json]`（[text.rs](crates/cli/src/text.rs)）**：只读提取纯文本。默认直接输出文本，便于 `canword text a.docx | cantranslate translate --to en`；加 `--json` 输出含 `text`、`sourceHash`、`blocks`、`chars` 的报告。块之间空一行，表格单元格以制表符分隔，列表每项一行；图片、不透明与不支持的对象跳过。失败时文本模式写 stderr、退出码 1。这是唯一默认不输出 JSON 的命令。
- **`canword mcp`（[mcp.rs](crates/cli/src/mcp.rs)）**：MCP stdio（JSON-RPC 2.0，`2024-11-05`），无新增依赖。工具 `word_extract_text`、`word_outline`、`word_stats`、`word_inspect`、`word_import_docx`、`word_export`，名称遵循 CAN 系列「能力 ID 的 `.` 换成 `_`」规则。失败返回 `isError: true` 与 `structuredContent { code, message, retryable }`：路径不存在或参数错误为 `INVALID_REQUEST`，输出已存在（`PublishError`）或 revision 冲突为 `CONFLICT`，其他为 `INTERNAL_ERROR`。写入类工具只创建新路径。
- **CAN 系列注册（[CanSuiteRegistration.swift](apps/desktop/Sources/CanWord/CanSuiteRegistration.swift)）**：桌面端 `applicationDidFinishLaunching` 在后台写 `~/.can/apps/can-word.json`（`CAN_SUITE_HOME` 可覆盖 `~/.can`），格式与 CAN-TRANSLATION `can-protocol` 的 `AppManifest` 一致。只有在主程序旁找到 `canword` CLI 时才填写 `cli` 与 6 项能力；默认 `.app` 不含 CLI（保持体积），此时只登记已安装。
- **实测（macOS 26.3.1 arm64，rustc 1.96.0）**：`cargo test --offline -p can-cli` 通过（单元 8 项、`revisions` 4 项、`roundtrip` 11 项，另 1 项原本忽略）；`cargo clippy --offline -p can-cli --all-targets` 无告警；`canword text examples/example.docx` 输出 5 块 58 字；对导入项目目录同样可读；不存在路径退出码 1。MCP 以真实 stdio 会话验证 `initialize`、通知不回应、`word_extract_text` 成功，以及导出到已存在的 `examples/example.docx` 返回 `CONFLICT`。注册代码单独编译执行，验证无 CLI 时 `capabilities` 为空、有 CLI 时写入 6 项；`swift build -c debug` 通过。
- **未测**：未启动桌面 App 实机写入注册文件；未与本地模型实际跑通 `canword text | cantranslate translate`（已确认 `cantranslate translate` 省略文本时读取 stdin）；Windows 未测。Bundle ID 仍为 `org.canword.desktop`（CAN 系列约定为 `app.can.word`，更改会影响偏好与签名标识，暂不改）。

## 2026-12-06 · 补齐 macOS 文件关联协议、冷启动队列、非 iCloud 签名安装与 `/Applications` 登记

- **补齐文件类型关联与自定义协议（[Info.plist](apps/desktop/Info.plist)）**：
  - 将 `.docx`（`org.openxmlformats.wordprocessingml.document`）的 `CFBundleDocumentTypes` 升级为 `CFBundleTypeRole=Editor`、`LSHandlerRank=Default`，补齐 `CFBundleTypeExtensions`、`CFBundleTypeMIMETypes` 与 `UTImportedTypeDeclarations`；不给 `.docx` 绑定 `NSDocumentClass`，确保 Finder 双击与 `open -a` 全部交由异步 HUD + 两阶段分页管线打开。
  - 为 Markdown/纯文本补齐 `md / markdown / txt` 扩展名，新增 `LSApplicationCategoryType` 与 `canword://` URL Scheme（支持 `canword://open?path=...`）。
- **根治冷启动双击 `.docx` 丢文件与多选竞态（[App.swift](apps/desktop/Sources/CanWord/App.swift)）**：
  - 将 `Workspace` 改为全局 `Workspace.shared`，消除冷启动 `odoc` 事件早于 `WorkspaceView.onAppear` 导致文件滞留不打开的竞态；同时接入 `.onOpenURL` 与去重 FIFO `openQueue`，支持多选 `.docx`/`.md` 顺序打开不丢单。
- **隔离 iCloud 扩展属性污染与一键安装脚本（[build_desktop.sh](tools/build_desktop.sh)、[install_desktop.sh](tools/install_desktop.sh)）**：
  - 改为在 `/tmp` 中打包、清 `xattr -cr`、执行 `codesign --force --deep --sign "${CANWORD_SIGNING_IDENTITY:--}" --identifier org.canword.desktop` 并通过 `codesign --verify --deep --strict` 校验，再安装至非 iCloud 同步目录 `/Applications/Can.word.app` 并执行 `lsregister -f` 刷新系统登记。
- **实机验证**：`/Applications/Can.word.app` 通过 `codesign --verify --deep --strict --verbose=2`（`valid on disk`、`satisfies its Designated Requirement`、`Identifier=org.canword.desktop`、`Info.plist entries=16`）；冷启动 `open -a "/Applications/Can.word.app" examples/example.docx` 实测直接拉起 `1240×851` 文档窗。

## 2026-12-06 · 完整还原全部多页签功能区并根治窗口坍缩与冷启动失窗缺陷

- **完整还原被误删的全部编辑功能组件**：从历史快照无损恢复 [DrawingOverlayView.swift](apps/desktop/Sources/CanWord/DrawingOverlayView.swift)、[ExportPanel.swift](apps/desktop/Sources/CanWord/ExportPanel.swift)、[PluginManager.swift](apps/desktop/Sources/CanWord/PluginManager.swift)、完整 10 页签 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift)（文件 / 开始 / 插入 / 绘图 / 布局 / 引用 / 协作 / 保护 / 视图 / 插件）以及 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 中的全部对应处理逻辑与标尺（同时保留 `⌘R` 显隐标尺）。
- **定位并根治两处导致“打不开 / 窗口消失”的 AppKit 隐蔽缺陷**：
  1. `NSBox()` 默认零尺寸（`width <= height`）配合 `boxType = .separator` 在 macOS AutoLayout 下会被识别为 `width == 1` 的竖向分隔线，挂到窗口全宽约束后将整个文档窗口压扁为 `1×853` 不可见细条；现已将 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift) 与 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 底部分隔线全部改为显式 `1pt` 高度 `NSView`，并加设 `contentMinSize` 与 `setContentSize(1240×840)`。
  2. 移除会触发 macOS 窗口状态持久化“零窗口冷启动”的 `hideWelcomeWindowIfIdle()`，并在 [App.swift](apps/desktop/Sources/CanWord/App.swift) 补齐 `applicationShouldOpenUntitledFile -> false`、`applicationDidFinishLaunching` 与 `applicationShouldHandleReopen` 兜底显窗，设置文档窗 `isRestorable = false`。
- **完整保留全部底层与排版修复**：
  - `CanWordLayoutManager` 直接 CoreGraphics 绘制满宽段落底纹与四边框（根治 `NSTextBlock` 跨页高度漂移、页尾截断与重影）；
  - 两阶段瞬时分页（首屏 8 页秒开，剩余页后台 8 页/16ms 低功耗续排 + 大纲/PDF 按需补全）与 [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 正则前置快检；
  - 跨页键盘无缝导航（`deleteBackward` / 上下左右方向键自动交接 `firstResponder`）；
  - Rust 侧过滤页脚动态域缓存页码数字（消除 `11 · 第 6 页`）与全链路 `<w:ind w:hanging>` 悬挂缩进（`cargo test` 44/44 通过）。
- **实机窗体校验与体积**：`swift build -c release` 零告警；`Can.word.app` 整包 **`3.0 MB`**（主 Mach-O **`2.7 MB`**）；实测常规冷启动稳定弹出单一 `740×686` 欢迎窗，打开 `example.docx` 稳定弹出 `1240×853` 完整文档窗。

## 2026-12-06 · 深度架构瘦身：两阶段秒开分页、彻底清除 OnlyOffice 死代码、悬挂缩进与页脚字段过滤

- **彻底清除残余 OnlyOffice 死代码与组件**：删除 `DrawingOverlayView.swift`、`ExportPanel.swift`、`PluginManager.swift`（200+ 页画布不再每页挂载隐藏绘图层），精简 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift) 协议并从 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 删去 650+ 行无入口桩方法；同时修正行距菜单（`1.0 / 1.15 / 1.38 / 1.5 / 2.0`）与页边距菜单的下标错位 bug。
- **两阶段瞬时分页 + 正则逐项快检（[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)、[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift)）**：
  - 打开长 `.docx` 时第一阶段仅预排前 8 页即刻弹窗可编辑，剩余页面在后台按 8 页/16ms 低功耗节拍静默续排；点击任意深页目录大纲或导出 PDF 时自动按需补齐目标页容器（`ensurePagesThrough` / `finishAllPaginationSynchronously`），兼顾瞬时开窗与完整跳转。
  - `RichMarkdownCodec.parseInline` 为 6 条正则（图片、链接、粗体、斜体、删除线、行内代码）全部加上轻量字节/子串前置守卫，跳过绝大多数仅含 `<span>` 的 Word 导入段落。
- **修复页脚残留 Word 缓存页码（如 `11 · 第 6 页`）与补齐悬挂缩进（[import_rich.rs](crates/ooxml/src/import_rich.rs)、[crates/format/src/lib.rs](crates/format/src/lib.rs)、[generate.rs](crates/ooxml/src/generate.rs)、[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift)）**：
  - `extract_hf_text` 过滤 `<w:fldSimple>`、复杂 `fldChar begin..end` 动态域（`PAGE` / `NUMPAGES`）及纯数字页码残片，新增单测 `suppresses_cached_page_number_footer_and_preserves_hanging_indent`。
  - 全链路贯通 `<w:ind w:hanging>` / `hang=<twips>` 双向导入、排版与导出，长编号段落换行精准对齐正文起点。
- **跨页键盘无缝导航与 CAN 极简界面打磨（[WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift)、[App.swift](apps/desktop/Sources/CanWord/App.swift)）**：
  - 为 `OnlyOfficeTextView` 增加跨页 `deleteBackward` / `moveLeft` / `moveRight` / `moveUp` / `moveDown` 光标自动交接。
  - 默认隐藏灰框标尺（`⌘R` 或页面菜单一键显隐），取消顶部蓝色转换常驻横幅改为状态栏 4.5 秒静默轻提示，打开文档后自动收起背后空白欢迎窗。
- **验证与体积**：`cargo clippy --workspace --all-targets --offline -- -D warnings` 零告警，`cargo test --workspace --offline` 44/44 全部通过；`swift build -c release` 零告警；精简签名包 [Can.word.app](target/desktop/Can.word.app) 仅 **`2.9 MB`**（主 Mach-O 仅 **`2.5 MB`**）。

## 2026-12-06 · 剥离 OnlyOffice 10 页签冗余、以 `CanWordLayoutManager` 根治跨页截断与重影、修复字号回归

- **彻底移除 TextKit 1 `NSTextBlock` 多页高度漂移元凶（[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift)、[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)）**：
  - 此前段落底边框与整行底纹借助 `NSTextBlock` 绘制，在 TextKit 1 多 `NSTextContainer` 分页下会破坏后续段落行高计算，导致带底边框段落之后出现页尾拦腰截断与跨页回车重影。现改用自定义 `.canWordParagraphBox` 属性，并由子类 `CanWordLayoutManager.drawBackground(forGlyphRange:at:)` 直接以 CoreGraphics 绘制满宽段落底纹与精确四边框线，完全不干扰 `NSLayoutManager` 分页度量。
  - 在 `handleTextEdited(caretLocation:)` 中对当前页及前后相邻页（`pageIdx-1...pageIdx+1`）同步执行 `ensureLayout(for:)` 后强制重绘，并自动跨页移交 `firstResponder`，彻底根治跨页回车重影与“按两次空格才刷新”。
- **修复字号突变回归（[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift)）**：
  - 拦截私有系统字体家族名（以 `"."` 开头如 `.AppleSystemUIFont`）避免误传入 `NSFontDescriptor`；`applyCSS` 恢复逐子区间枚举 `.font` 以保留嵌套/既有字号与字族，同时继续命中 O(1) `fontCache`。
- **大刀阔斧剥离 OnlyOffice 10 页签功能区（[OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift)、[WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift)）**：
  - 砍掉 600 余行 OnlyOffice 多页签与冗余功能（绘图墨迹、插件、修订、批注、脱敏、书签、题注等），收敛为与 CAN PDF 审美一致的单一 **`42pt` 极简白昼格式条**（样式 / 字体字号 / B I U S / 字色底色 / 对齐行距列表 / 表格图片分页纸张），标题栏取消 10 页签切换条并置入一键 `查找` 按钮。

## 2026-12-06 · 对齐 CAN PDF 极简白昼启动页、全局纯白外观锁定与低功耗视口裁剪加速

- **修复跨页换行重影、页尾半行截断与跨页光标失步（[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)、[WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift)）**：
  - 将每页 `NSTextContainer` 高度收束为 `contentHeight - 14pt`，配合 `OnlyOfficeTextView` `6pt` 顶底 `textContainerInset` 与外扩 `12pt` 绘制框，彻底根除页尾大字与带底边框段落被拦腰切半的问题，使边界行完整顺排至下一页。
  - 在 `handleTextEdited(caretLocation:)` 中对所有可见页即时刷屏（`redrawVisiblePages()`），根治回车将末行推至下一页后上一页层缓存残留重影的问题，并在光标跨页时自动将 `firstResponder` 移交至新页，消除“按两次空格才刷新/跳两格”的异常；同时修正列表回车延续条件，光标在序号前按回车不再误插下一编号。
- **极简 CAN 家族欢迎页（[WorkspaceView.swift](apps/desktop/Sources/CanWord/WorkspaceView.swift)、[App.swift](apps/desktop/Sources/CanWord/App.swift)）**：隐藏默认空工具栏，采用与 CAN PDF 一致的暖灰白无框画布（`#EEEEEA`）、左上角 `CAN WORD` 字标、居中“打开文档，开始写作。”主标题、深炭灰主按钮（`打开文件 ⌘ O`）配浅白次按钮（`新建文档 ⌘ N`）、底部“文档在本机处理”提示，并支持全窗口拖放 `.docx`/`.md`/`.txt` 直接打开。
- **全局统一白天模式（白底黑字默认）**：在 [App.swift](apps/desktop/Sources/CanWord/App.swift)、[ThemeSurfaceView.swift](apps/desktop/Sources/CanWord/ThemeSurfaceView.swift)、[WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 与 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift) 中全局锁定 `.aqua` 浅色外观（纯白 A4 纸 + 纯黑墨色 + 暖浅灰画布与功能区），暂时移除暗黑/白天切换开关。
- **开窗提速与长文档极低功耗优化**：
  - [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift)：新增 O(1) `fontCache` 与 `colorCache`，并将 `applyCSS` 中 `font-family` + `font-size` 合并为单次查表、异步分片步长提至 `240` 行，大幅缩短百页 `.docx` 构建耗时。
  - [A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)：新增基于滚动视口的 `updateVisiblePages()` 裁剪（仅保持视口及前后缓冲约 5–6 页处于活跃绘制态，其余页自动 `isHidden = true`，PDF 导出与大纲跳转时按需显隐），取消 220 张纸卡的 CoreAnimation 高斯模糊阴影改为 `1pt` 锐利边线，关闭全部后台语法/数据/链接检测定时器，预分页步长提至 `16` 页/片。
  - [IntegratedSidebarView.swift](apps/desktop/Sources/CanWord/IntegratedSidebarView.swift)：移除 `.activeAlways` 后台鼠标追踪，改为 `.activeInKeyWindow` 消除后台唤醒。

## 2026-12-06 · 终版 macOS 应用图标（`AppIcon.icns`）与 `Can.word.app` 正式封包

- **根除多页共享 `NSTextStorage` 字色被整篇覆写为纯黑的 AppKit 隐蔽缺陷（[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)）**：此前每当多页文档执行 `reconcilePages` / `reconcilePagesAsync` 创建第 2..N 页 `A4PageCardView` 时，构造函数在将新 `NSTextView` 挂入共享 `NSTextStorage` 后调用了 `tv.textColor = RichMarkdownCodec.paperTextColor`。AppKit 的 `NSTextView.setTextColor:` 会直接重写整段共享 `NSTextStorage`（第 0 到末尾所有字符）的 `.foregroundColor`，从而把全篇白字（黑底白字、深红底白字）及所有彩色文字全部洗成黑色。现已移除该行，仅保留 `typingAttributes`，彻底恢复全篇真实字色。
- **修复翻页顶部大字号黑底标题削顶裁切（[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift)、[import_rich.rs](crates/ooxml/src/import_rich.rs)、[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)）**：取消固定行高对 `maximumLineHeight` 的刚性上限（改为 `0` 不截顶）；在 Rust 导入侧检测大字号标题（`max_run_pt * 1.25 > exact_pt`）时自动解除过紧的继承固定行高并采用 `1.22×`（`line=292`）；为每页 `OnlyOfficeTextView` 增加 `3pt` 顶底 `textContainerInset` 安全余量，彻底消除页首大字形上沿被水平切掉的现象。
- **消除长文档 CPU/GPU 发烫根因（[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)、[DrawingOverlayView.swift](apps/desktop/Sources/CanWord/DrawingOverlayView.swift)、[WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift)）**：
  - 为 `A4PaginatedDocumentView` 引入 `textVersion` / `reconciledVersion` 版本戳与 `isReconciling` 防重入锁，彻底切断 `NSLayoutManagerDelegate.didCompleteLayoutFor` → `reconcilePages()` → `numberOfGlyphs`/`glyphRange(for: lastPage)` 在滚动、缩放与光标闪烁时触发全篇重排的 CPU 死循环。
  - 无水印、无墨迹且处于选择模式时自动隐藏全部 `DrawingOverlayView`（省去 220 页透明全页 GPU 纹理层），将纸张阴影半径由 `10pt` 收敛至 `4pt`，`layoutPages` 仅在 `frame` 实际变化时更新；侧栏收起态跳过 `pageSummaries()` 与大纲扫描，仅在展开侧栏时按需生成。
- **用户品牌终版图标（[AppIcon.png](apps/desktop/Resources/AppIcon.png)、[AppIcon.icns](apps/desktop/Resources/AppIcon.icns)）**：以用户提供的原版米白底蓝绿红 `C` 标牌原图按 macOS 标准 `824×824` 连续曲率圆角方底 + 柔和投影 + 细描边渲染 16px–1024px 全套 10 帧 Retina 图标并封包为 `AppIcon.icns`（`387 KB`，经 `file` 与 `sips` 实测 `1024×1024` 有效）。
- **正式应用包接入**：在 [Info.plist](apps/desktop/Info.plist) 登记 `CFBundleIconFile = AppIcon`，重新装配并签名单二进制正式包 `target/desktop/Can.word.app`（同步更新 `CanWord-LivePreview-Test.app`）。

## 2026-12-06 · 段落盒模型、合并/底色表格、文本框/公式解析、东亚网格与无损模板回写

- **段落级底纹与四边精确边框盒模型（全链路双向打通）**：
  - 扩展 [crates/format/src/lib.rs](crates/format/src/lib.rs)（`BlockStyle.pbg_rgb`、`ParagraphBorders`）、[crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs) 与 [crates/ooxml/src/generate.rs](crates/ooxml/src/generate.rs)，将段落整行底纹（`<w:pPr><w:shd>` → `pbg=RRGGBB`）与行内文字底纹（`<w:rPr><w:shd>`/`<w:highlight>`）彻底解耦，并解析/回写上下左右四边精确线宽与色值（`<w:pBdr>` → `bdr=t:...,b:...,l:...,r:...`，取代原有伪横线 `---`）。
  - 在 [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 中通过原生 `NSTextBlock`（`100%` 宽）按真实几何边界绘制整行段落底纹与四边精确色线，并完整序列化回 `<!-- can:p ... -->`。
- **结构化合并/着色/比例列宽表格（双向无损）**：
  - 在 `crates/format`、`import_rich.rs`、`generate.rs` 与 `RichMarkdownCodec.swift` 联合实现 `<!-- can:tbl cols=...;bdr=...;cells=... -->` 协议，完整支持 `<w:tblGrid>` 比例列宽、`<w:tblBorders>` 边框色、`<w:gridSpan>` 横向合并、`<w:vMerge>` 纵向跨行合并及 `<w:tcPr><w:shd>` 单元格独立底色，在 AppKit 中映射为真实 `NSTextTableBlock(rowSpan:columnSpan:)` 并在导出时按原结构回写。
- **浮动文本框、OMML 数学公式、页脚、首页不同与东亚网格**：
  - [crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs) 新增解析 `<w:txbxContent>`（在 `<mc:AlternateContent>` 中优先取 `mc:Choice` 去重 `mc:Fallback`）、`<m:oMath>` 公式（分数/上下标/根号）、`word/footer*.xml`、`<w:titlePg/>` 首页不同标志与 `<w:docGrid w:linePitch>` 东亚行网格，并将深底反白升级为基于 WCAG 2.1 相对亮度对比度（`< 2.5:1`）的数学判据。
  - [RustEngineFFI.swift](apps/desktop/Sources/CanWord/RustEngineFFI.swift)、[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift) 与 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 贯通 `footerText`、`differentFirstPage`（封面第 1 页自动隐藏运行页眉/页脚）与 `docGridLinePitchPt`。
- **原位模板保真回写（`generate_with_template`）**：
  - [crates/ooxml/src/generate.rs](crates/ooxml/src/generate.rs)、[crates/engine-ffi/src/lib.rs](crates/engine-ffi/src/lib.rs) 与 [Backend.swift](apps/desktop/Sources/CanWord/Backend.swift) 在导出由 Word 打开的文档时自动携带 `.can/original.docx` 模板，原位保留原文档的 `word/theme/theme1.xml`、`word/styles.xml`、`word/settings.xml`、`word/fontTable.xml`、`word/header1.xml`、`word/footer1.xml`、`<w:titlePg/>` 与 `<w:docGrid>`，同时写入最新正文、段落盒与合并表格。
- **验证**：`cargo fmt --all`、`cargo clippy --workspace --all-targets --offline -- -D warnings`、`cargo test --workspace --offline`（43 项全部通过，含新增 `imports_paragraph_box_borders_merged_tables_textboxes_omml_and_section_grid` 与 `template_preserving_roundtrip_retains_pbg_pbdr_and_merged_table` 双向回写验证，1 项 `crash_worker` 按设计 ignored）；`swift build -c release` 零警告通过，单二进制签名包实测 `2.6M`。

## 2026-12-06 · 完整 OOXML 色彩求值引擎（`theme1.xml` + HSL 明度运算 + `w14:textFill`）与白纸 sRGB 外观锁定

- **完整 OOXML 主题与底纹色彩管线（[crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs)）**：
  - 新增 `ThemeColors` 解析 `word/theme/theme*.xml` 中的 `<a:clrScheme>` 全部 12 槽位（`dk1`/`lt1`/`dk2`/`lt2`/`accent1`–`accent6`/`hlink`/`folHlink`，涵盖 `<a:srgbClr>` 与 `<a:sysClr lastClr>`）及 `word/settings.xml` 中的 `<w:clrSchemeMapping>`，无主题文件时回退至标准 Office 主题色板。
  - 按 ECMA-376 规范实现 sRGB ↔ HSL 变换，精确求值 `w:themeTint`、`w:themeShade`、`w:themeFillTint`、`w:themeFillShade` 与 `<w14:textFill>` 的 `lumMod`/`lumOff`/`tint`/`shade`；支持 `<w:shd w:val="pct5".."pct95">` 按比例混色、`<w:shd w:val="nil"/>` 与 `<w:highlight w:val="none"/>` 显式清除继承底纹、Word 精确 `lightGray` (`#C0C0C0`) 高亮色值，以及 `highlight > rPr/shd > pPr/shd` 三层优先级。
  - 区分 run 级显式设色与 `Normal` 样式继承墨色，并在 Rust 导入层与 Swift [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) `applyCSS` 实行双层深底反白兜底：凡暗色文字（亮度 `< 110` / `< 0.43`，含显式 `#0F1115`/`#000000`）落于纯黑或深红底纹之上，一律自动反白为 `#FFFFFF`，同时将带底纹标题块的默认行高收紧至 `1.10×`（`line=264`）并拉齐封面纯黑贯通横线。
- **AppKit 白纸 `.aqua` 外观锁定与严格 sRGB 渲染（[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)、[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift)）**：
  - 将每张 `A4PageCardView` 及其 `OnlyOfficeTextView` 显式锁定为 `NSAppearance(named: .aqua)` 与纯 sRGB 白底/纯黑墨色（`#000000`），彻底隔绝外层 `.darkAqua` 暗黑外壳对纸面色彩与字形抗锯齿的干扰。
  - 移除引用、超链接与行内代码上的动态系统语义色（`.secondaryLabelColor` / `.linkColor` / `.quaternaryLabelColor`），改用固定 sRGB 色值（含 Word 标准链接蓝 `#0563C1`）；在标题序列化中补齐 `background-color` 与 `underline` 回写，支持 `#RGB` 与 `rgb()` CSS 解析，并为合成加粗同步绑定 `.strokeColor`。
- **验证**：`cargo fmt --all`、`cargo clippy --workspace --all-targets --offline -- -D warnings`、`cargo test --workspace --offline`（41 项全部通过，含新增 `resolves_theme_colors_hsl_tint_shade_pct_shading_w14_textfill_and_inherited_dark_ink` 单测，1 项 `crash_worker` 按设计 ignored）；`swift build -c release` 零警告通过，单二进制签名包实测 `2.5M`。

## 2026-12-06 · 封面与正文 1:1 对照精修（黑底/深红底色、反白字色、段底横线、分节分页与紧凑段距）

- **对照真实 Word 与 Can.word 实拍截图，一次性根治 6 处核心排版偏差**：
  1. **黑底/深红底块与满不透明度还原**：[crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs) 新增 `word_highlight_hex("black" | "white")` 与 `parse_shading_hex`（同时支持 `<w:shd w:fill="...">`、`<w:shd w:val="solid" w:color="..."/>` 与主题深色填充），并在 [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 将显式 `background-color` 由 `alpha: 0.45` 恢复为 `alpha: 1.0` 满不透明度，使 `#000000` 与 `#7B1113` 完整还原为 Word 的纯黑/深红实心色块。
  2. **深色底自动反白字色与去换行符底色外溢**：[crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs) 依据亮度阈值（`< 110`）对 `auto`/未显式设色的深底文字自动输出 `#FFFFFF`（同步支持 `themeColor="background1"|"light1"`）；[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 拼接 `\n` 时剥离 `.backgroundColor`，彻底消除底纹色块向右页边距拉通外溢的缺陷。
  3. **封面底边框横线与段内 `<w:sectPr>` 分节分页**：[crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs) 解析 `<w:pPr><w:pBdr><w:bottom/>` 输出居中实线横杠（`---`），解析 `<w:pPr><w:sectPr>` 触发显式 `::pagebreak` 分页，并压制居中段落误继承的首行缩进、将蓄意空行上限由 2 放宽至 6，确保封面与次页节首严格分界。
  4. **消除段间幽灵双空行与页数膨胀**：[crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs) 改用单 `\n` 连接块级段落（不再在每段之间插入多余空行），同时在 [Backend.swift](apps/desktop/Sources/CanWord/Backend.swift) 导出前自动归一化为 CommonMark 双换行，实现“打开零幽灵空行 + 导出独立段落无损”；[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift) 分页上限由 200/250 页提升至 2000 页。
  5. **字符样式 `<w:rStyle>` 与中文粗黑字体还原**：[crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs) 新增 `StyleSheet::resolve_char_style` 与 `<w:bCs>` 粗体兜底；[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 补齐方正大黑/粗黑/黑体族映射及无粗体字重时的合成加粗回退。
- **验证**：`cargo fmt --all`、`cargo clippy --workspace --all-targets --offline -- -D warnings`、`cargo test --workspace --offline`（40 项全部通过，含新增 `preserves_cover_black_and_crimson_blocks_borders_sectpr_and_compact_paragraphs` 单测，1 项 `crash_worker` 按设计 ignored）；`swift build -c release` 零警告通过，单二进制签名包实测 `2.5M`。

## 2026-12-06 · Word 1:1 级联样式排版还原与零卡顿后台进度条载入

- **Word 完整四层样式级联解析器（[crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs)）**：完整解析 `word/styles.xml` 的 `<w:docDefaults>` → 默认正文样式 → 递归 `<w:basedOn>` 继承链 → 段落 `<w:pPr>` / `<w:rPr>`，不再丢弃文档真实字体与字号；新增支持 `firstLineChars`（中文首行缩进两字符自动按有效字号换算 twips）、`firstLine` / `left` / `right` 缩进、固定行距（`w:lineRule="exact"` → `linept`）、蓄意空行保留、页眉文本提取（`word/header*.xml`）、学术脚注提取（`word/footnotes.xml` → `[^n]`）及原版纸张尺寸与页边距回传。
- **缩进与固定行距双向持久化**：扩展 [crates/format/src/lib.rs](crates/format/src/lib.rs) 与 [crates/ooxml/src/generate.rs](crates/ooxml/src/generate.rs) 支持 `first`、`left`、`right`、`linept`，并按 ECMA-376 顺序（`pStyle` → `spacing` → `ind` → `jc`）回写标准 `<w:ind>` 与 `<w:spacing w:lineRule="exact"/>`。
- **macOS 中文字体 1:1 映射与标题真实字号保护（[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift)）**：新增 O(1) 缓存的 Office 字体别名映射（`宋体`/`SimSun` → `Songti SC`、`黑体`/`SimHei` → `Heiti SC`、`楷体`/`KaiTi` → `Kaiti SC`、`仿宋` → `STFangsong`、`华文中宋` → `STZhongsong`、`微软雅黑`/`等线` → `PingFang SC`、`Times New Roman` 等）；通过 `.canWordHeadingLevel` 自定义属性解耦标题大纲识别与固定字号，使 Word 标题完整保留其真实字体与字号而不被覆盖。
- **零卡顿异步进度条与先排完再开窗（[ConversionProgressPanel.swift](apps/desktop/Sources/CanWord/ConversionProgressPanel.swift)、[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)、[WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift)）**：打开或导出 `.docx` 时立即弹出原生毛玻璃实时进度 HUD，依次在后台执行 Rust 样式与媒体解析（0%–28%）、分片异步构建富文本树（28%–74%，每 32 行让出 RunLoop 零阻塞）及批量预分页（76%–98%，`reconcilePagesAsync` 每 4 页让出主线程），全部排版就绪后再一次性呈现文档窗口，彻底消除开窗后的假死与抖动。
- **实机截图复核修复两处高隐蔽缺陷**：
  1. **修复 `parseHeading` 误截 `<span ` 导致整段变巨型源码标题**：[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 原 `for ch in line where ch == "#"` 扫描整行 `#`（未在非 `#` 处 `break`），当一段正文含 5 个 `color:#0F1115` 色值时，误将索引 5 处 `<span ` 后的空格判为五级标题，切掉 `<span ` 并露出 `style="color:#0F1115..."</span>`。改为仅统计行首连续 `#` 彻底根除。
  2. **统一 72pt 印刷坐标系与 96dpi 显示倍率（彻底解决字号偏小与每行字数偏多）**：此前 A4 纸卡按 96dpi（`794 × 1123`）建系而字号/缩进/行距按 72pt（`10.5pt`/`12pt`），导致正文视觉仅剩 Word 原尺寸的 75%（每行挤进 54 字）。现将 [A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift) 纸张基准统一为标准 72pt（`595.28 × 841.89 pt`），并在 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 以 `1.3333×`（`96/72`）作为 100% 视图倍率渲染，使字号大小、每行汉字数、首行两字缩进、行距与 PDF 输出全部与 Word 严格 1:1 对齐；同时补充方正系列（`书宋`/`标宋`/`楷体`）字体映射与 `word/theme/theme1.xml` 主题字体解析、相邻同样式 `<w:r>` 切片合并。
- **验证**：`cargo fmt --all`、`cargo clippy --workspace --all-targets --offline -- -D warnings`、`cargo test --workspace --offline`（39 项通过，含新增中文专著级样式继承/宋体/黑体/首行缩进两字符/22pt 固定行距/脚注单测，1 项 `crash_worker` 按设计 ignored）；`swift build -c release` 零警告通过，单二进制签名包实测 `2.5M`。

## 2026-12-06 · 真实 Word (.docx) 全保真无损导入引擎与全入口拦截修复

- **根因定位**：
  1. 桌面端多处“打开”入口（Ribbon、侧栏、文档切换器）原直接调用 `NSDocumentController.shared.openDocument(nil)`，绕过 `.docx` 转码管线，导致二进制 ZIP 内容误走纯文本路径或报错。
  2. Rust `can_engine_import_docx` 原调用为 M0 严格回写设计的 `Package::project()`，对真实 Word / WPS / Pages 文档常见的 `<w:rFonts>`、`<w:sz>`、`<w:color>`、`<w:highlight>`、`<w:proofErr>`、`<w:bookmarkStart>` 及中文样式名会全部降级为 `::opaque[p-xxxxxx]` 占位符，叠加未剥离的 YAML 头直接呈现在画布上。
- **全保真 Rust `.docx` 导入器**：新增 [crates/ooxml/src/import_rich.rs](crates/ooxml/src/import_rich.rs)（`Package::import_to_can_markdown()`，保持严格 M0 `Package::project()` 与 37 项原有测试不受影响），完整解析 `word/styles.xml`（中英文标题与引用映射）、`word/numbering.xml`（有序/无序列表）、段落对齐与行段距（输出 `<!-- can:p ... -->`）、加粗/斜体/下划线/删除线/上下标/RGB 字色/底色高亮/字体族/字号、超链接、`<w:tbl>` 转 GFM 表格、DrawingML/VML 图片（PNG/JPG/GIF/WebP）按原始宽度比例提取至 `assets/`，以及显式分页符与页面横纵向。
- **全路径安全兜底与前端解析增强**：[WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 统一 `ribbonOpenDocument()`、新增 `openDOCXInNewWindow(_:)` 并在 `read(from:ofType:)` 内对 `PK\x03\x04` / `.docx` 兜底实时转码（线程安全 `OSAllocatedUnfairLock`）；[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 自动跳过 YAML frontmatter 与遗留 `::opaque` 标记；[Info.plist](apps/desktop/Info.plist) 将 `.docx` 直接绑定至 `CanWordWritingDocument`。
- **验证**：`cargo fmt --all`、`cargo clippy --workspace --all-targets --offline -- -D warnings`、`cargo test --workspace --offline`（38 项全部通过，含新增 `imports_real_example_docx_with_headings_styles_and_pagebreak` 与富样式往返断言，1 项 `crash_worker` 按设计 ignored）；`swift build -c release` 零警告通过，单二进制签名包实测 `2.4M`。

## 2026-12-06 · 顶部融合标题栏、一体化丝滑原生侧栏与多文档切换重构

- **融合紧凑标题栏（消除空隙与多层堆叠）**：在 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 与 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift) 启用 `unifiedCompact` + `titleVisibility = .hidden` + `toolbar.displayMode = .iconOnly`，将原先占据独立一行的 10 个功能区页签（`文件 / 开始 / 插入 / 绘图 / 布局 / 引用 / 协作 / 保护 / 视图 / 插件`）原生嵌合至标题栏中央，彻底填平标题栏空白并消除“导出”按钮的双重文字标签；功能区高度由 `102pt` 收紧为 `66pt` 双排工具条，默认 `1240pt` 宽度下“查找替换”亦可完整呈现。
- **一体化原生毛玻璃侧栏（替代悬浮弹窗抽屉）**：新增 [IntegratedSidebarView.swift](apps/desktop/Sources/CanWord/IntegratedSidebarView.swift) 并移除 `HoverOutlineDrawer.swift`。侧栏采用 `NSVisualEffectView(.sidebar)` 材质，与标尺及 A4 画布共置同一布局流，展开/收起通过 `0.24s` 贝塞尔缓动动画（`0.22, 1.0, 0.36, 1.0`）同步平滑推动标尺与纸面（零跳变、零文字挤压）；支持顶部 `◧` 按钮 / `⌘\` 固定常驻、侧栏头图钉锁驻，以及收起态左缘 `8pt` 140ms 悬停意图轻滑呼出。
- **三视图侧栏与即时多文档切换**：侧栏内建 **`文件 / 大纲 / 页面`** 三页签（`文件` 列示所有已打开文档与最近文件，`大纲` 实时映射 H1–H3 标题跳转，`页面` 在 [A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift) 中生成每页 A4 缩略卡与首行摘要）；禁用系统二次灰色窗口标签栏，在标题栏左上角配置文档切换胶囊（`DocumentSwitcherPopover`，[RibbonPopovers.swift](apps/desktop/Sources/CanWord/RibbonPopovers.swift)）与 `+` 快速新建，并在 [App.swift](apps/desktop/Sources/CanWord/App.swift) 绑定 `⌘\`、`⌘⇧[`、`⌘⇧]` 快捷键。
- **验证**：离屏全窗快照复核收起与侧栏展开双态布局对齐；`swift build -c release` 零警告通过，单二进制签名包实测 `2.5M`。

## 2026-12-06 · 体积减半（5.4 MB → 2.4 MB）、段落 OOXML 持久化、Popover 视觉升级与零开销空闲统计

- **单二进制极致瘦身（5.4 MB → 2.4 MB，缩减 55.6%）**：
  - 在 [crates/engine-ffi/src/lib.rs](crates/engine-ffi/src/lib.rs) 新增进程内 `can_engine_import_docx`（通过 `can-ooxml` 直接解码 `.docx` 并写入 `document.md`、`assets/*`、`.can/original.docx` 及 SHA-256 校验），并在 [Backend.swift](apps/desktop/Sources/CanWord/Backend.swift) 与 [RustEngineFFI.swift](apps/desktop/Sources/CanWord/RustEngineFFI.swift) 全面切换至进程内 FFI。
  - 在 [Cargo.toml](Cargo.toml) 启用 `opt-level = "z"`、`panic = "abort"`、`lto = true`，在 [Package.swift](apps/desktop/Package.swift) 加入 `-Xlinker -dead_strip`，移除 `.app` 中冗余的重复二进制 `canword-engine` 并执行 `strip -x`，整包从 `5.4 MB` 降至 **`2.4 MB`**。
- **段落对齐与行段距 OOXML 持久化**：
  - 在 [crates/format/src/lib.rs](crates/format/src/lib.rs) 增加 `TextAlign`、`BlockStyle` 与 `<!-- can:p align=...;line=...;before=...;after=... -->` 注释解析；在 [crates/ooxml/src/generate.rs](crates/ooxml/src/generate.rs) 按 ECMA-376 顺序输出 `<w:pPr>`（`pStyle` → `spacing` → `jc`）；[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 完成双向编解码。实测导出的 `word/document.xml` 包含全部 11 项段落与行内富样式标签。
- **高级原生 Popover 控件与零开销静态纸张阴影**：
  - 新增 [RibbonPopovers.swift](apps/desktop/Sources/CanWord/RibbonPopovers.swift)：8×8 悬停维度网格插表弹窗（`TableGridPopover`）、10 列主题色块+清除+独立 RGB 面板弹窗（`ColorPalettePopover` + `ColorSwatchRibbonButton`）、右上角导出按钮直锚三格式卡片弹窗（`ExportPopover`），彻底取代系统模态 `NSAlert` 与串色 `NSColorWell`。
  - 在 [A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift) 为 A4 纸卡配置随尺寸更新的静态 `CALayer.shadowPath`，零实时模糊开销呈现立体纸张悬浮感。
- **表格键盘流与零分配空闲统计**：
  - [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 支持表格内 `Tab` / `Shift+Tab` 切格与末格自动追加新行，新增“插入列”与“删除行”；按键路径仅执行 O(1) 字符/页数更新，移除 250ms 全文序列化，将 Rust FFI 分析延后至 2.0s 空闲触发。
- **macOS 14+/26 视图裁切与标尺越界绘制根因修复**：`HorizontalRulerView` 与 `VerticalRulerView`（[OnlyOfficeRulerView.swift](apps/desktop/Sources/CanWord/OnlyOfficeRulerView.swift)）原在 `draw(_ dirtyRect:)` 中调用 `dirtyRect.fill()`；在 macOS 14+ 默认 `clipsToBounds = false` 下，`dirtyRect` 扩展为整窗区域，导致实色 `rulerBg` 向上覆写整个顶部功能区与水平标尺。已为两处标尺显式启用 `clipsToBounds = true` 并将填充收束至 `bounds.fill()`；同步在 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 调整 `root` / `workspace` 视图层级顺序、补齐标尺交汇角块并禁用 `NSScrollView` 自动边缘内边距，修正 `ColorSwatchRibbonButton` 翻转坐标系底条位置与“段落底纹” SF Symbol（`rectangle.inset.filled`）。通过离屏整窗快照实图复核顶部 10 个页签、双排功能区、水平/垂直厘米标尺与 A4 白纸全部清晰呈现。
- **验证**：`cargo fmt --all`、`cargo clippy --workspace --all-targets --offline -- -D warnings`、`cargo test --workspace --offline`（37 项通过，1 项 `crash_worker` 按设计 ignored）、`swift build -c release`、`--writing-smoke` 与 `--typing-bench` 全部通过。

## 2026-12-06 · UI 规整化重构：单入口导出面板、左缘悬停导航、表格列宽修复与全功能去重

- **表格列宽与边框修复**：在 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 与 [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 中为 `NSTextTable` 显式设置 `100%` 表格宽度与均分列宽（`100% / cols`）、`8pt` 单元格内边距、可见浅灰边框（`#B8BDC7`）及表头底纹，并修复 `ribbonAppendTableRow` 定位至当前表尾追加整行。
- **全应用功能唯一化与移除 AI 工具**：在 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift) 删除 `AI 工具` 页签及各处重复按钮，将图片宽度滑块、图文环绕与表格追加行统一收归顶部功能区，删除常驻左右图标栏与 `RightInspectorView.swift`。
- **统一右上角导出面板**：新增 [ExportPanel.swift](apps/desktop/Sources/CanWord/ExportPanel.swift)，右上角仅保留单一“导出”入口，弹出统一格式选择面板（Word `.docx` / 多页 A4 `.pdf` / 原生 `.md`）。
- **左侧边缘自动悬停导航抽屉**：新增 [HoverOutlineDrawer.swift](apps/desktop/Sources/CanWord/HoverOutlineDrawer.swift)，取消常驻左侧栏；鼠标移至窗口左缘自动滑出浮动导航大纲，移开或点击标题跳转后自动隐藏，释放完整画布宽度。
- `swift build -c release` 零警告通过并签名打包。

## 2026-12-06 · 主题层修复、图片剪贴、缩放出多页并排、双排功能区与 0ms 悬停预览

- 修复 AppKit `CGColor` 提前冻结导致的暗黑模式下白底白字问题，新增 [ThemeSurfaceView.swift](apps/desktop/Sources/CanWord/ThemeSurfaceView.swift) 统一在 `updateLayer()` 中按 `effectiveAppearance` 绘制深浅双主题表面与样式卡片。
- 修复五项实机体验问题：
  1. **图片剪贴与粘贴**：[WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 中 `OnlyOfficeTextView` 重写 `copy`/`cut`/`paste` 并引入 `org.canword.image-attachment` 剪贴板类型，支持文档内图片剪切、复制、跨页粘贴及外部截图粘贴。
  2. **Zoom-out 多页智能排版**：[A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift) 缩小视口后按可见逻辑宽度自动居中重排为 2 列 / 多列 A4 并排视图。
  3. **文字底色与字色独立解耦**：[OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift) 为 `底色` 与 `字色` 独立标注并互斥 `deactivate()` 另一色块，底色自动半透明（`alpha=0.38`）防止遮字。
  4. **全选项卡双排布局**：`插入 / 绘图 / 布局 / 引用 / 协作 / 保护 / 视图与审阅 / AI 工具` 全部统一为与“开始”一致的双排分组布局，同时修正 [RightInspectorView.swift](apps/desktop/Sources/CanWord/RightInspectorView.swift) 右侧裁切。
  5. **行距与段距 0ms Word 式实时悬停预览**：通过 `NSMenuDelegate.menu(_:willHighlight:)` 在鼠标划过行距/段距选项时同步即时渲染 A4 纸面效果，未点击取消时在 `menuDidClose` 自动还原原段距。
- `swift build -c release` 零警告通过并重新签名打包。

## 2026-12-06 · Rust 进程内 FFI、A4 多页真分页引擎与右侧属性面板

- **Rust 分页引擎与进程内 C-FFI**：
  - 新增 [crates/layout](crates/layout/src/lib.rs)（纯 Rust 实现标准 A4 `210mm × 297mm` 默认页面计算、显式 `::pagebreak` 分页与浮动图排斥区宽度收窄）。
  - 新增 [crates/engine-ffi](crates/engine-ffi/src/lib.rs) 静态库 `libcan_engine_ffi.a` 与 C 头文件 `can_engine.h`，通过 [Package.swift](apps/desktop/Package.swift) 与 [RustEngineFFI.swift](apps/desktop/Sources/CanWord/RustEngineFFI.swift) 静态直连进桌面进程；DOCX 导出与文档分析直接走 Rust FFI 进程内调用，消除子进程 fork/exec 开销。
  - 扩展 [crates/format/src/lib.rs](crates/format/src/lib.rs) 与 [crates/ooxml/src/generate.rs](crates/ooxml/src/generate.rs)，打通字体族（`<w:rFonts>`）、背景高亮（`<w:shd>`）、上/下标（`<w:vertAlign>`）、RGB 颜色、字号、下划线与 `::pagebreak` 分页符的严格 OOXML 输出。
- **真正的多页 A4 分页画布与 1:1 交互升级**：
  - 新增 [A4PaginatedCanvas.swift](apps/desktop/Sources/CanWord/A4PaginatedCanvas.swift)，采用共享 `NSTextStorage` + 多 `NSTextContainer` 架构：内容超出 A4 纸张（`794 × 1123 pt`）或插入分页符（`\u{000C}`）时自动生成独立 A4 页卡（带页间桌面间隙、页眉、自动 `第 i 页 / 共 N 页` 页脚、逐页水印与墨迹层），并支持逐页 1:1 矢量多页 PDF 导出。
  - 新增 [RightInspectorView.swift](apps/desktop/Sources/CanWord/RightInspectorView.swift)（右侧属性面板，实时展示 Rust FFI 耗时 `µs`、A4 页数、图片尺寸滑块、基于 `NSTextContainer.exclusionPaths` 的图文左/右环绕与表格追加行），并将 [OnlyOfficeRulerView.swift](apps/desktop/Sources/CanWord/OnlyOfficeRulerView.swift) 升级为可拖拽页边距标尺。
- **验证结果**：`cargo test --workspace --offline` 36 项通过（含 `can-layout` 与 `can-engine-ffi` 新测试，1 项子进程驱动 `crash_worker` 按设计 ignored）；Debug/Release `swift build` 静态链接 `libcan_engine_ffi.a` 零警告通过；`--writing-smoke` 通过；`--typing-bench` 实测 1,000 段 `p50=0.916ms / p95=0.958ms`、10,000 段 `p50=8.855ms / p95=8.939ms`（debug 构建）；DOCX XML 实测包含全部 7 项富样式与分页标签。

## 2026-12-06 · 纯黑/纯白主题锁定、白纸黑字修复、星期插入与自检除虫

- **消除日夜混杂与白纸白字 bug**：在 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 与 [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 显式锁定纯白 A4 纸张（`#FFFFFF`）配深墨正文（`paperTextColor`），窗口外壳默认纯黑（`.darkAqua`，对齐 OnlyOffice 暗黑外观），并在“视图与审阅”页签提供**全黑 / 全白主题**一键切换（[OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift)）。
- **修复自检发现的三处隐性 bug**：
  1. 修复 `RichMarkdownCodec.parseInline` 中 `**粗体**` / `*斜体*` 会把 `<span style="font-size:...">` 设定的字号重置回 `baseFont` 的覆盖 bug（改为逐段保留既有 `.font` 字号再叠加粗/斜体）。
  2. 为 `ribbonInsertDateTime` 补上中文星期（`yyyy年MM月dd日 EEEE HH:mm`）。
  3. 监听 `NSScrollView.didEndLiveMagnifyNotification`，确保触控板双指捏合缩放同步刷新纸张宽度、标尺与状态栏百分比。
- `swift build -c release` 与 `cargo test --workspace --locked`（34 项通过，1 项子进程驱动 `crash_worker` 按设计 ignored）全部通过。

## 2026-12-05 · 协作、保护、AI 工具页签与 Word 转 Markdown 打开提示

- 在 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift) 与 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 补齐最后三个功能区页签：**协作**（修订模式标记与一键接受修订、批注定位与清除）、**保护**（只读锁定、选区脱敏 `████`、宏/外链安全检查）与 **AI 工具**（摘要/润色/翻译/语法检查，复用 `PluginManager` 本地 JSON-IPC 插件接口）。
- 在 [App.swift](apps/desktop/Sources/CanWord/App.swift) 与 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 接入打开 `.docx` 后的顶部可关闭提示横幅，明确告知用户 Word 文档已转换为 Can.word 原生 Markdown 工作区打开并保留原 `.docx`。
- `swift build -c release` 与 Release `canword-engine` 打包签名完成；`cargo test --workspace --locked` 34 项全部通过（1 项子进程驱动 `crash_worker` 按设计 ignored）。

## 2026-12-05 · 绘图墨迹层、插入/布局/引用补全与插件/CLI 接口化

- **绘图页签与纸面墨迹层**：新增 [DrawingOverlayView.swift](apps/desktop/Sources/CanWord/DrawingOverlayView.swift)，叠加在 A4 纸面上方，支持选择/打字切换、绿笔/红笔/半透明荧光笔/自定义颜色画笔、橡皮擦、清空墨迹及对角线页面水印渲染。
- **插入 / 布局 / 引用功能补全**：在 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift) 与 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 补齐空白页、批注高亮、页眉设置、页码、文本框、公式、特殊符号表（$\Omega$）、厘米级左右缩进与段前段后距数值框、水印、自动目录更新、脚注、书签与图/表题注。
- **CLI 化与插件接口**：在 [crates/cli/src/main.rs](crates/cli/src/main.rs) 新增 `outline`、`stats` 与 `plugins` JSON 子命令；桌面端新增 [PluginManager.swift](apps/desktop/Sources/CanWord/PluginManager.swift) 与 `插件` 页签，通过 `stdin`/`stdout` JSON-IPC 协议发现并运行外部插件（自动生成示例插件 `word-clean.json`）。
- **验证与构建**：`cargo fmt --all -- --check`、`cargo clippy --workspace --locked --all-targets -- -D warnings`、`cargo test --workspace --locked`（34 项通过，1 项子进程驱动 `crash_worker` 按设计 ignored）、`swift build -c release` 与 CLI `outline` / `stats` 实测全部通过。

## 2026-12-05 · Release 加速与 RGB/字号/下划线全链路打通

- 打通桌面端到 Rust 引擎的富样式双向链路：
  - [crates/format/src/lib.rs](crates/format/src/lib.rs) 扩展 `Marks`（`underline`、`color_rgb`、`size_half_pt`），并解析 `<span style="...">` 与 `<u>` 行内样式。
  - [crates/ooxml/src/generate.rs](crates/ooxml/src/generate.rs) 生成对应的 `<w:u w:val="single"/>`、`<w:color w:val="RRGGBB"/>`、`<w:sz>` 与 `<w:szCs>`。
  - [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 双向编解码上述 CSS 样式，并对无特殊标记的纯文本行增加 O(1) 快速路径，跳过正则开销。
- 切换桌面端为 `swift build -c release` 全优化构建并与 Release `canword-engine` 打包；`cargo test --workspace --locked` 34 项全部通过；CLI 实测 `<span style="color:#E02424;font-size:18pt;text-decoration:underline">重点</span>` 成功生成对应 DOCX XML 属性。

## 2026-12-05 · 全量系统字体、可编辑字号、RGB 拾色器与光标状态同步

- 升级 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift)、[RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 与 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift)：
  - **全量字体列表**：从 `NSFontManager.shared.availableFontFamilies` 动态加载本机全部中英文字体，并通过 `NSFontDescriptor` 按家族名解析。
  - **可输入字号框**：将字号下拉改为可编辑 `NSComboBox`（预设 8–72 pt 并支持直接键入任意数值回车生效）。
  - **自定义 RGB 拾色器**：字体颜色与背景高亮均接入原生 `NSColorWell`（`minimal` 样式），点击直接唤起 macOS RGB / HSB / Hex / 吸管拾色面板实时着色。
  - **光标双向同步**：`textViewDidChangeSelection` 实时将当前选区的字体、字号、粗体/斜体/下划线/删除线、字体色与高亮色反向同步回顶部 Ribbon 控件。
- `swift build` 零警告通过；`--writing-smoke` 通过；`--typing-bench` 实测 1,000 段 `p50=0.197ms / p95=0.211ms`、10,000 段 `p50=0.197ms / p95=0.230ms`（debug 构建）。

## 2026-12-05 · OnlyOffice 双排功能区、样式画廊、标尺与左右侧栏

- 参照 OnlyOffice 桌面版结构重构 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift)：顶栏扩展为 6 个选项卡（`文件` / `开始` / `插入` / `布局` / `引用` / `视图与审阅`），“开始”页签改为剪贴板、字体（含大小写转换 `Aa`）、段落（含编辑标记 `¶` 与段落底纹）双排分组，并加入横向样式画廊卡片（`正文`、`无间距`、`标题 1–3`、`引用`）。
- 新增 [OnlyOfficeRulerView.swift](apps/desktop/Sources/CanWord/OnlyOfficeRulerView.swift)，在纸张画布上方与左侧绘制厘米刻度标尺及页边距三角标记，随纸张尺寸、横纵向与页边距实时联动。
- 在 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 增加左右两侧快捷图标栏（左：查找、导航、字数；右：编辑标记、表格、图片、导出 PDF）。
- `swift build` 零警告通过；`--writing-smoke` 通过；`--typing-bench` 实测 1,000 段 `p50=1.36ms / p95=1.44ms`、10,000 段 `p50=12.51ms / p95=12.90ms`（debug 构建）。

## 2026-12-05 · OnlyOffice 批量重构、高速解码与 DOCX 统一入口

- 优化 [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift)：新增 `CGImageSource` 缩略图快速解码（`decodeFastImage`，上限 1600px）、`MarkdownImageAttachment` 比例缩放持久化（`{width=xx%}`）、GFM 表格双向解析与生成，以及预编译正则。
- 扩展 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift) 与 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift)：增加中文字号（初号–小四）、段落段距、图片比例缩放（25%–100%）、自动目录插入、纸张横纵向切换、专注写作模式与原生矢量 PDF 导出；状态栏统计改为 `DispatchWorkItem` 防抖与 `NSString.length` O(1) 计数，消除按键路径全量扫描。
- 统一 [App.swift](apps/desktop/Sources/CanWord/App.swift) 的 `.docx` 打开流程：导入 Word 项目后直接打开至 OnlyOffice 所见即所得画布并挂载 `assets/` 路径。
- `swift build` 零警告通过；`--writing-smoke` 通过；`--typing-bench` 实测 1,000 段 `p50=1.47ms / p95=2.24ms`、10,000 段 `p50=15.34ms / p95=21.86ms`（debug 构建）。

## 2026-12-05 · OnlyOffice 功能区扩展与表格/超链接链路

- 拆分出独立的 [OnlyOfficeRibbon.swift](apps/desktop/Sources/CanWord/OnlyOfficeRibbon.swift)，将顶部功能区扩展为四个选项卡：**开始**（剪贴板剪切/复制/粘贴、格式刷、样式、字体/字号/`A↑`/`A↓`、**B/I/U/S**、上标/下标、8 色字体色板、5 色高亮、清除格式、列表、增加/减少缩进、对齐、行距、查找替换）、**插入**（图片、3×3 与自定义行列表格、超链接弹窗、引用块、代码块、分割线、分页符、日期时间）、**布局**（A4/Letter/A5/B5 纸张、4 档页边距、4 档缩放、纯白/暖黄/豆沙绿护眼底色）与**视图与审阅**（导航栏开关、字数统计弹窗、拼写检查开关、导出 DOCX）。
- 在 [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 补齐 `.link` 超链接与 `NSTextTable` 表格到 GFM Markdown 表格的双向映射，支持直接导出为 Word 表格。
- `swift build --package-path apps/desktop` 零警告通过；`--writing-smoke` 通过；`--typing-bench` 实测 1,000 段 `p50=1.33ms / p95=1.36ms`、10,000 段 `p50=12.44ms / p95=12.71ms`（debug 构建）。

## 2026-12-05 · OnlyOffice 风格所见即所得桌面编辑器

- 应交互体验反馈，将 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 与 [RichMarkdownCodec.swift](apps/desktop/Sources/CanWord/RichMarkdownCodec.swift) 重构为 OnlyOffice 风格的所见即所得（WYSIWYG）富文本与 A4 纸张画布，移除光标行暴露 Markdown 源码的机制，并清理废弃的 `MarkdownLiveStyler.swift`。
- 顶部新增选项卡式功能区（`开始` / `插入` / `布局`）：支持撤销/重做、样式预设（正文/标题 1–3/引用）、字体与字号调整（含 A↑/A↓）、粗体/斜体/下划线/删除线、文字颜色与高亮、清除格式、无序/有序/待办列表、左/中/右/两端对齐、行距调整、插入图片（含拖拽与剪贴板粘贴自动转 PNG 打包）、插入原生 3×3 可编辑表格（`NSTextTable`）、分割线、纸张尺寸（A4/Letter）、页边距与缩放。
- `swift build --package-path apps/desktop` 编译零警告通过；`--writing-smoke` 通过；`--typing-bench` 实测 1,000 段 `p50=1.35ms / p95=1.39ms / p99=1.40ms`，10,000 段（680 KB）`p50=12.41ms / p95=12.76ms / p99=13.14ms`（同步 `NSTextView.insertText` 调用，debug 构建）。

## 2026-12-05 · Obsidian 式实时预览连续写作流

- 新增 [MarkdownLiveStyler.swift](apps/desktop/Sources/CanWord/MarkdownLiveStyler.swift)，基于 TextKit 2 `NSTextStorage` 属性化渲染实现增量实时预览：不改写底层字符，仅按编辑与光标所在行动态渲染标题字号、加粗/斜体/行内代码/删除线/链接、引用缩进与列表挂起缩进；光标所在行显示原始语法标记，非激活行折叠语法符号；中文输入法组合态（`hasMarkedText`）下跳过样式重写。
- 升级 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift) 与 [Backend.swift](apps/desktop/Sources/CanWord/Backend.swift)：接入 `LiveMarkdownTextView`（纯文本粘贴、列表/引用智能回车续行与空项退出、`⌘B`/`⌘I`/`⌘E` 快捷包裹）、可折叠实时大纲侧栏与防抖段字统计；导出 DOCX 改为调用 `Backend.exportMarkdown` 生成对应 Word 样式。
- `swift build --package-path apps/desktop` 编译零警告通过；debug 包 `--writing-smoke` 通过；`--typing-bench` 实测 1,000 段 `p50=1.47ms / p95=1.99ms / p99=2.65ms`，10,000 段（680 KB）`p50=13.14ms / p95=13.71ms / p99=14.23ms`（同步 `NSTextView.insertText` 调用，debug 构建）。

## 2026-12-05 · 连续写作窗口与纯文本导出

- 在 `crates/format` 新增 `Document::from_plain_text`，`crates/ooxml` 支持 `\t` 到 `<w:tab/>` 的生成，`crates/cli` 新增 `canword new --plain-text`，保留空行、制表符与字面 Markdown 符号。
- 桌面端新增基于 `NSDocument` 与 TextKit 2 `NSTextView` 的 [WritingDocument.swift](apps/desktop/Sources/CanWord/WritingDocument.swift)，支持连续文本新建、打开、保存与字面 DOCX 导出，并接入调试命令 `--typing-bench` 与 `--writing-smoke`。
- 已有冒烟与输入延迟数据见 [writing-workflow/native-writing.txt](docs/evidence/writing-workflow/native-writing.txt)（1,000 段 `p50=0.2495ms`、10,000 段 `p50=0.242542ms`，debug 构建同步 `insertText` 调用）。本轮接手后已复核：`cargo test --workspace --locked`（34 项通过，1 项子进程驱动 `crash_worker` 按设计 ignored）、`cargo fmt --all -- --check`、`cargo clippy --workspace --locked --all-targets -- -D warnings` 及 `swift build --package-path apps/desktop` 均通过；尚未重新运行 `--writing-smoke` 与 Word 实机复核。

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
