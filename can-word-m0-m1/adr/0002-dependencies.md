# 0002 · 依赖和体积边界

日期 2026-12-05

以 Cargo.lock 固定版本。Rust 核心仅直接使用 `unicode-segmentation` 执行字素验证。格式、OOXML 和 CLI 的依赖方向与允许清单由 `tools/resource_report.py` 检查。

| 直接依赖（锁定版本） | 用途与启用方式 | Cargo 声明许可证 |
| --- | --- | --- |
| unicode-segmentation 1.13.3 | 核心 UTF-16 与扩展字素边界 | MIT OR Apache-2.0 |
| pulldown-cmark 0.13.6 | 有范围的 CommonMark 事件；关闭 HTML 输出和 getopt 等默认 feature | MIT |
| yaml-rust2 0.13.2 | 前置元数据；关闭额外编码，业务层禁用标签和别名 | MIT OR Apache-2.0 |
| roxmltree 0.21.2 | XML 命名空间、原文范围；默认位置支持与节点限额 | MIT OR Apache-2.0 |
| zip 9.9.0 | OPC ZIP；启用纯 Rust Deflate 路径，关闭默认可选压缩和密码套件 | MIT |
| serde 1.0.229、serde_json 1.0.154 | 清单、来源映射、诊断 JSON | MIT OR Apache-2.0 |
| sha2 0.11.3 | SHA-256；关闭默认 feature | MIT OR Apache-2.0 |
| tempfile 3.27.0 | 同卷临时写入和 no-clobber 发布 | MIT OR Apache-2.0 |

[macOS SBOM](../docs/evidence/sbom-aarch64-apple-darwin.cdx.json) 和 [Windows 目标 SBOM](../docs/evidence/sbom-x86_64-pc-windows-msvc.cdx.json) 记录 Cargo 元数据中的 feature、来源、许可证、lock 校验值和包含构建工具的依赖图。[RustSec 日志](../docs/evidence/rust-audit.txt) 对此次锁文件扫描。[资源报告](../docs/evidence/resources.json) 记录实际 Mach-O 文件、空探针差值、哈希和动态库。单依赖的体积、启动及内存增量仍需专门对照。商业发行前补齐依赖 NOTICE、最终许可证与分发审核。

Python oracle 和 Open XML SDK 是独立测试工具。Open XML SDK 的 NuGet 锁文件与 Rust 工作区分开，.NET 和 Python 都不随 Rust 产物分发。原型的限额与阻断行为优先于扩展可接受文档范围。
