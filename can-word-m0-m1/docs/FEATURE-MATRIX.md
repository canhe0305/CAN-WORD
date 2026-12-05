# Office 功能矩阵

P 保留 · I 导入 · E 可视编辑 · X 导出 · V 视觉验证 · A Agent 可操作。
`tested` 仅指本行限定的实测；`experimental` 表示局部或未覆盖专门语料；`unsupported` 表示该能力当前不可用。整包逐字节保存适用于通过 OPC 校验的原始 DOCX。

| 功能与当前范围 | P | I | E | X | V | A | 证据或后续 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 单一纯文本正文节点修改 | tested | tested | tested | tested | unsupported | tested | Mac 窗口编辑，保存后导出并在 Word 打开 |
| 标题、粗斜与删除线 | tested | tested | experimental | tested | unsupported | experimental | 当前 Mac 编辑只覆盖可回写的纯文本块 |
| 命名样式、查找替换、撤销、剪贴板、文件管理 | experimental | experimental | unsupported | experimental | unsupported | experimental | 内置段落样式和核心历史 |
| 单层连续条目及 HTTP(S)/mailto 链接 | tested | tested | unsupported | tested | unsupported | experimental | 列表和关系 XML |
| 显式分页与单节纸张/边距 | tested | tested | unsupported | tested | unsupported | experimental | 页断点与 page 元数据 |
| 多节、分栏、页眉页脚、页码、打印 | experimental | unsupported | unsupported | experimental | unsupported | unsupported | 部件保留；复杂节、故事和打印待实现 |
| 基本行内 PNG、单一锚点矩形环绕 PNG | tested | tested | unsupported | tested | unsupported | experimental | 资源字节、图片尺寸；Word 对象实测 |
| 裁切/旋转、其他环绕、图形、文本框、图表 | experimental | unsupported | unsupported | experimental | unsupported | unsupported | 原包保留和专门映射 |
| GFM/固定表格、基础横向跨列 | tested | tested | unsupported | tested | unsupported | experimental | 结构、Word 表格对象 |
| 纵向合并、复杂网格、跨页表格 | experimental | unsupported | unsupported | experimental | unsupported | unsupported | 原包保留及布局 |
| 学术出版、公式、引用、脚尾注、目录 | experimental | unsupported | unsupported | experimental | unsupported | unsupported | 原包保留及映射 |
| 批注、修订、比较、合并与限制编辑 | experimental | unsupported | unsupported | experimental | unsupported | unsupported | 原包保留；跟踪与保护阻断局部修改 |
| CJK、RTL、竖排、读屏、键盘及 IME | experimental | experimental | unsupported | experimental | unsupported | experimental | CJK 文本实测，排版与 UI 待验 |
| 邮件合并、模板、表单、内容控件、域、嵌入对象 | experimental | unsupported | unsupported | experimental | unsupported | unsupported | 兼容数据保留待专门测试 |
| VBA、ActiveX、IRM、签名及加密 | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | 签名、宏、ActiveX 和加密当前阻断；长期策略待定 |
| 协作、分享、拼写、语言、朗读与插件 | unsupported | unsupported | unsupported | unsupported | unsupported | unsupported | 以离线基础功能为前提 |
