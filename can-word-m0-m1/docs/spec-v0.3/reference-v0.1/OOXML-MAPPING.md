# Can Markdown v0.1 — OOXML 双向映射表

状态：工程草案。与 SPECIFICATION.md 配套。元素前缀 w、wp、a、m、r 分别表示 WordprocessingML、DrawingML wordprocessing、DrawingML、Office Math 和关系命名空间；应按命名空间 URI 解析，不依赖文件中的前缀拼写。

状态列：C = v0.1 核心目标（待实现测试）；P = 原始数据保留目标，部分转换或编辑延后；F = 后续完整功能。不是现有实现状态。所有 P 项与编辑范围冲突时必须诊断并阻止严格导出，不能仅保存无引用的孤立 XML。

| 功能 | Can Markdown 表达 | DOCX 结构 / 部件 | 导入与导出约束 | 状态 |
|---|---|---|---|---|
| 正文 | 普通段落 | w:p / w:r / w:t | 保留空格、run 属性、段落 ID 映射；xml:space 按需 | C |
| 标题 | # 至 ###### | w:pPr/w:pStyle、w:outlineLvl、styles.xml | 语义级别与原样式 ID 分离，7–9 级通过样式容器保留 | C |
| 粗斜删除线 | **、*、~~ | w:b、w:i、w:strike | 显式关闭值与继承值不能混淆 | C |
| 字体与字号 | :span[]{} / styles | w:rFonts、w:sz、w:szCs | 半磅单位，区分东亚、复杂文字字体 | C |
| 颜色、下划线 | :span[]{} | w:color、w:u、w:highlight | 保留主题色及 tint/shade、下划线类型；未映射属性保留 | C/P |
| 上标下标 | baseline | w:vertAlign | 不等同于手动字符缩放 | C |
| 段落属性 | :::paragraph / styles | w:pPr、w:jc、w:ind、w:spacing | 首行/悬挂缩进及行距规则分别处理 | C |
| 列表 | Markdown list | numbering.xml；w:numPr、w:numId、w:ilvl | 维护编号实例、起始值与多级定义，不能把编号写成纯文本 | C/P |
| 超链接 | [text](url) | w:hyperlink、r:id 或 w:anchor | 内部书签与外部 URI 分开；不自动访问 | C |
| 换行、制表 | hard break、待扩展 tab | w:br、w:tab | 区分软换行和段落；原始 tab 保留 | C/P |
| 分页 | ::pagebreak | w:br w:type=page | 也保留 w:pageBreakBefore；自动分页不导出为手动分页 | C |
| 分栏 | ::columnbreak | w:br w:type=column | 当前节列数校验 | C |
| 纸张与边距 | page | w:pgSz、w:pgMar | twips；横向、装订线等按原值保留 | C/P |
| 分节 | :::section | w:sectPr、w:type | OOXML 节结束位置与 Markdown 节起始位置转换 | C |
| 多栏 | section columns | w:cols / w:col | 非等宽栏和栏线原样保留 | C/P |
| 页眉页脚 | :::header / :::footer | header/footer part、w:headerReference、w:footerReference | 关系 ID、继承、首页与奇偶页规则 | C/P |
| 页码及字段 | :field[]{} | w:fldSimple 或 w:fldChar + w:instrText | 缓存结果与指令分离，复杂嵌套字段原样保留 | P |
| 行内图片 | ![]() / :image | w:drawing/wp:inline、a:blip、media part | 保留尺寸、alt、媒体类型、关系 | C |
| 浮动图片 | ::image | w:drawing/wp:anchor | 锚定段落；wp:positionH/V、wp:extent、相对位置 | C |
| 四周环绕 | wrap=square | wp:wrapSquare | wrapText 方向；distT/B/L/R | C |
| 紧密环绕 | wrap=tight | wp:wrapTight、wp:wrapPolygon | 保存轮廓坐标；精确编辑延后 | P |
| 穿越环绕 | wrap=through | wp:wrapThrough、wp:wrapPolygon | 不与 tight 混同 | P |
| 上下环绕 | wrap=top-bottom | wp:wrapTopAndBottom | 保留上下间距 | C |
| 前景背景 | wrap=none, behind | wp:wrapNone、wp:anchor@behindDoc | 保留相对层级 relativeHeight | C |
| 图片旋转裁切 | rotation、crop | a:xfrm@rot、a:srcRect | 单位转换；裁切不能破坏原图 | C/P |
| 基本表格 | GFM table | w:tbl、w:tr、w:tc | 识别 header 行；普通 GFM 无跨格能力 | C |
| 复杂表格 | :::table/row/cell | w:tblGrid、w:tblPr、w:tcPr | 保留固定/自动布局、单元格宽度及条件样式 | C/P |
| 合并单元格 | colspan/rowspan | w:gridSpan、w:vMerge | 垂直合并 continuation 必须完整生成；校验网格覆盖 | C |
| 跨页表格 | repeat-header、分页属性 | w:tblHeader、w:cantSplit | 不能仅靠页面截图保留视觉 | P |
| 脚注尾注 | [^id] / note | footnotes/endnotes.xml、w:footnoteReference 等 | 保留分隔符、编号、引用关系；尾注扩展后续 | P |
| 公式 | $...$ / $$...$$ | m:oMath、m:oMathPara | 仅已验证 LaTeX 子集转换；其余保留 OMML | P |
| 目录和交叉引用 | :field / bookmark | TOC/REF/PAGEREF 字段、书签 | 不删除域代码或覆盖缓存结果 | P |
| 批注 | review.json + ID/范围 | comments.xml、w:commentRangeStart/End、w:commentReference | 保存作者、时间、扩展部件；范围重定位需检测冲突 | P |
| 修订 | review.json + ID/范围 | w:ins、w:del、w:moveFrom/To、属性变更 | 明确显示状态与接受/拒绝；保留复杂嵌套 | P |
| 文本框及形状 | opaque 对象 | DrawingML/VML、AlternateContent | 原样保留树及依赖；编辑后需专用映射 | P |
| 图表、嵌入文件 | opaque 对象 | chart/embedding parts、关系 | 保留完整关系闭包，不运行 OLE | P |
| 内容控件 | opaque 对象 | w:sdt、customXml 关系 | 保护绑定及表单字段；后续原生编辑 | P |
| 邮件合并 | 尚未定义 | settings/mailMerge、字段、数据源 | 不自动连接外部数据源 | F |
| 数字签名、加密 | 不直接映射 | 签名部件、加密容器 | 不支持时拒绝；编辑导致签名失效需提示 | F |
| 宏与 ActiveX | 不执行 | DOCM/VBA、ActiveX parts | 独立兼容政策；不得伪装为无损 DOCX | F |

## 转换校验顺序

1. 检查 ZIP/OPC、Content Types、关系闭包与所有媒体资源。
2. 检查 XML 命名空间、结构及目标 Office 版本的 OpenXmlValidator 诊断。
3. 比较导入前后的归一化文档模型，允许明确的语义等价转换。
4. 比较未修改部件的 SHA-256 与未修改子树的结构、文本及关系语义。
5. 在指定 Word 桌面版本和字体环境打开，确认不触发修复；另行渲染并对照分页、对象位置与可编辑性。

规范依据：ECMA-376（https://ecma-international.org/publications-and-standards/standards/ecma-376/）、Microsoft Open XML SDK 文档（https://learn.microsoft.com/en-us/office/open-xml/）、W3C CSS 模块（见主规范）。此表不是 ECMA-376 的完整替代品，实施时须逐项核对对应规范和实际 Word 输出。
