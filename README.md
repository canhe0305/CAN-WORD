<p align="center">
  <img src="can-word-m0-m1/apps/desktop/Resources/AppIcon.png" width="96" height="96" alt="CAN WORD Logo" />
</p>

<h1 align="center">CAN WORD</h1>

<p align="center">
  离线优先的原生文字处理与排版软件。以 Markdown 为底层权威模型，原生读写 Word（<code>.docx</code>）并导出矢量 PDF。
</p>

<p align="center">
  <strong>3.0 MB 应用包</strong> · <strong>1.5 MB 压缩分发</strong> · <strong>Swift/AppKit 原生界面</strong> · <strong>静态链接 Rust OOXML 引擎</strong> · <strong>零第三方动态库</strong>
</p>

---

## 这是什么

`CAN WORD` 解决一个很具体的问题：日常读写 `.docx` 和长篇文稿，不需要背着 1.5 GB 的办公套件或 300 MB 的套壳浏览器跑。

软件由两层解耦构成。底层是纯 Rust 编写的文档与 OOXML 引擎，负责解析和生成 `.docx`、保留原始样式模板、维护版本化修改记录；上层是直接面向 macOS 原生图形与文字栈（AppKit / TextKit / CoreGraphics / ImageIO）编写的所见即所得多页编辑器。所有文档解析、排版和导出全部在本机进程内完成，不联网，不传云端，不依赖后台守护进程。

## 为什么只有 3.0 MB

实测打包产物 `CAN WORD.app` 占磁盘 `3.0 MB`（`.zip` 归档 `1.5 MB`，`.dmg` 镜像 `1.9 MB`）：

| 组成部分 | 实测体积 | 说明 |
| :--- | ---: | :--- |
| `Contents/MacOS/CanWord` | `2.7 MB` | 经 `strip -x` 裁剪的 `arm64` 单架构 Mach-O（实际代码段 `__TEXT,__text` 为 `1.58 MB`），已静态链接 Swift 界面与整套 Rust 引擎 |
| `Contents/Resources/AppIcon.icns` | `380 KB` | 10 套 Retina 分辨率应用图标 |
| `Contents/Info.plist` | `3 KB` | 文档类型关联与 `canword://` 协议声明 |

它轻不是因为阉割了核心功能，而是因为卸掉了不属于文字处理本身的依赖：

- **不自带浏览器内核或跨平台 UI 运行时**：直接复用 macOS 系统内置的 CoreText 排字、CoreGraphics 绘图与 Quartz PDF 上下文，`otool -L` 查得零第三方 `.dylib`。
- **不捆绑字体与历史包袱**：通过字体映射表直接调用本机已安装中英文字体（宋体、黑体、楷体、仿宋、苹方、Times New Roman 等），不随包携带几十套字体、多语种词典、老式二进制 `.doc` 转换器或 VBA 宏引擎。
- **静态裁剪**：Rust 引擎仅使用轻量纯 Rust crate，静态链接进主二进制后自动剔除未用符号。

## 当前已实现的功能

### Word（`.docx`）高保真导入与模板回写
- **四层样式继承**：按 `docDefaults` → `Normal` → `basedOn` 样式链 → 段落/字符直接属性展开，避免导入后字号、缩进和字色丢层。
- **色彩与底纹**：解析 `theme1.xml` 12 槽主题色、`clrSchemeMapping`、ECMA-376 HSL `themeTint`/`themeShade`、`pct5`–`pct95` 底纹混合、`<w14:textFill>` 以及 `w:highlight`；深色底纹上出现不可读暗字（WCAG 对比度 `< 2.5:1`）时自动反白。
- **版式与结构**：支持整行段落底纹与四边框（`pBdr`）、首行缩进与悬挂缩进（`w:hanging`）、页边距与纸张尺寸、文档网格行距（`docGrid`）、首页不同页眉页脚（`titlePg`）、过滤页脚动态域缓存数字、比例列宽与跨行/跨列合并表格（`tblGrid` / `gridSpan` / `vMerge`）、浮动文本框（`txbxContent` 去重）及 OMML 数学公式提取。
- **原模板保真回写**：保留导入 `.docx` 的 `theme1.xml`、`styles.xml`、`settings.xml`、`fontTable.xml` 与页眉页脚部件，导出时在原模板骨架上重建正文。

### 原生多页所见即所得编辑器
- **自研段落框渲染**：通过 `CanWordLayoutManager` 直接以 CoreGraphics 绘制满宽段落底纹与四边框，避开 TextKit 1 `NSTextBlock` 在多页容器中导致的高度漂移与页尾半行截断。
- **两阶段瞬时分页与低功耗视口裁剪**：打开上百页 `.docx` 时先排前 8 页即刻弹窗可写，其余页面按 `8 页 / 16ms` 在后台低功耗续排；滚动时自动隐藏视口外页面并取消每页模糊阴影，控制长文档 CPU/GPU 功耗。
- **完整编辑工具区**：10 组功能区（文件 / 开始 / 插入 / 绘图 / 布局 / 引用 / 协作 / 保护 / 视图 / 插件）、标尺（`⌘R` 切换）、悬停即时行距预览、跨页方向键与退格键自动交接、可折叠目录大纲/页面缩略图/多文档侧栏，以及本地 JSON-IPC 插件扩展。
- **多格式导出**：一键导出标准 `.docx`、矢量分页 `.pdf` 或 `.md` 源码。

### macOS 系统集成
- 已在 `Info.plist` 注册 `.docx`（`Editor` / `Default`）、`.md`、`.markdown`、`.txt` 文档类型与 `canword://open?path=...` 协议。
- 支持冷启动双击文件、运行期双击与多选文件队列打开。

## 平台边界与局限

- **桌面端当前仅提供 macOS 14+（Apple Silicon `arm64`）原生版本**。底层 Rust 引擎（`crates/*`）本身跨平台，已在 GitHub Actions 的 `macos-15` 与 `windows-latest` 双平台跑通编译和测试；Windows 桌面端尚未构建（未来可在 Win32/DirectWrite 原生壳、Tauri WebView2 或纯 Rust 自绘三条路线中选择，底层引擎无需重写）。
- **不支持的旧特性**：不兼容 2003 之前的二进制 `.doc`、不执行 VBA 宏、不提供实时多人云端协同。
- **代码签名说明**：当前 Release 包使用本机 Ad-hoc 签名（已绑定 `Info.plist` 与 `org.canword.desktop`），未经付费 Apple Developer ID 公证。

## 安装与使用

### 方式一：从 GitHub Releases 下载
1. 在 Releases 页面下载 `CAN-WORD-0.0.1-macos-arm64.dmg`（或 `.zip`）。
2. 将 `CAN WORD.app` 拖入 `/Applications`。
3. 由于尚未接入 Apple 付费公证，首次从网络下载后请先清除隔离属性：

```sh
xattr -dr com.apple.quarantine "/Applications/CAN WORD.app"
```

如果把 `CAN WORD` 设为默认 `.docx` 编辑器，后续双击来自浏览器或聊天软件下载、带有隔离标记的单个 `.docx` 时，macOS Gatekeeper 可能拦截一次；可对该文件执行 `xattr -d com.apple.quarantine "<文件路径>"` 放行，或直接把文件拖入 `CAN WORD` 窗口打开。

### 方式二：从源码一键编译并安装

需要 macOS 14+（Apple Silicon）、Xcode 命令行工具与 Rust 工具链（`1.96.0`）：

```sh
sh can-word-m0-m1/tools/install_desktop.sh
```

脚本会在 `/tmp` 非同步目录中完成 Rust FFI 编译、Swift Release 编译、符号裁剪、Bundle 级严格签名校验（避免 `~/Documents` 等 iCloud 同步目录写入 `com.apple.FinderInfo` 破坏签名），再安装至 `/Applications/CAN WORD.app` 并执行 `lsregister -f` 刷新系统登记。如持有 Apple Developer ID 证书，设置环境变量即可正式签名：

```sh
CANWORD_SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
  sh can-word-m0-m1/tools/install_desktop.sh
```

## 命令行引擎与本地校验

Rust 工作区位于 [can-word-m0-m1/](can-word-m0-m1/)，提供独立的无头 CLI（`canword`），可用于脚本化转换、校验、大纲提取与版本化补丁提交：

```sh
cd can-word-m0-m1

# 格式、Lint、44 项单元与集成测试、Release 编译
cargo fmt --all -- --check
cargo clippy --workspace --locked --all-targets -- -D warnings
cargo test --workspace --locked
cargo build --release --workspace --locked

# 示例转换链路
target/release/canword import examples/example.docx --out /tmp/canword-proj
target/release/canword validate /tmp/canword-proj --json
target/release/canword export /tmp/canword-proj --format docx --mode strict --out /tmp/canword-out.docx
```

## 仓库结构

```text
.
├── .github/workflows/
│   ├── check.yml              # macOS + Windows Rust 工作区自动检验
│   └── release.yml            # v* 标签触发的 macOS DMG / ZIP / SHA256 构建发布
└── can-word-m0-m1/
    ├── apps/desktop/          # macOS Swift / AppKit 原生桌面应用与 C FFI 桥接
    ├── crates/
    │   ├── ooxml/             # DOCX / OOXML 富样式解析、模板保真生成与 OPC 校验
    │   ├── format/            # 源字节保真 Can Markdown 解析与规范化序列化
    │   ├── layout/            # A4/Letter 页面度量与分页估算
    │   ├── document-core/     # 事务化 UTF-16 编辑核心与崩溃可恢复快照
    │   ├── engine-ffi/        # 供桌面端静态链接的 C ABI 进程内引擎接口
    │   └── cli/               # 无头 CLI（new / import / export / format / apply / recover）
    ├── tools/
    │   ├── build_desktop.sh   # 独立打包与签名脚本
    │   └── install_desktop.sh # 编译、安装至 /Applications 并刷新 LaunchServices
    ├── DEVELOPMENT.md         # 完整迭代与实机验证记录
    └── TASKS.md               # 后续里程碑与验收清单
```

更多规格与阶段验收文档见 [can-word-m0-m1/README.md](can-word-m0-m1/README.md)、[can-word-m0-m1/DEVELOPMENT.md](can-word-m0-m1/DEVELOPMENT.md) 与 [can-word-m0-m1/docs/spec-v0.3/WHITEPAPER.md](can-word-m0-m1/docs/spec-v0.3/WHITEPAPER.md)。
