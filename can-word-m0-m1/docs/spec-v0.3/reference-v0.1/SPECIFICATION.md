# Can Markdown Specification v0.1

Can.word 开放办公文档格式与双向转换技术规范

日期：2026-12-05 | 状态：工程草案（未实现、未通过兼容性测试）

## 1. 目标与边界

Can.word 以 Markdown 为主工作格式，提供可直接编辑的 Word 式分页页面，并支持 DOCX 双向转换及 PDF 输出。Agent 可直接修改正文及排版属性；普通用户不必接触源码。长期功能范围以 Microsoft Word 桌面版主要功能为基线，v0.1 仅定义转换核心的实现范围，不声称已实现 Office 全功能。

文中的 MUST/必须、SHOULD/应、MAY/可表示本草案内的要求。规范不是既有行业标准。网页技术仅用于借鉴排版模型与算法；任何新增布局能力必须定义 DOCX 映射、降级或拒绝规则，不允许静默丢失。

## 2. 基线与语法

- 普通文本采用 CommonMark 0.31.2；启用 GFM 表格、删除线、任务列表及自动链接。脚注、数学公式和 YAML front matter 为独立扩展，不宣称属于 CommonMark。
- UTF-8，默认 LF。读入 CRLF 时不得改变语义；序列化应确定性输出。普通 Markdown 不需要 front matter 或扩展标记即可打开。
- 扩展采用 remark-directive 风格：`:name[label]{key="value"}` 行内指令；`::name[label]{key="value"}` 独立指令；`:::name{key="value"}` 容器，闭合使用相同数量的冒号。外层嵌套围栏须长于内层。属性在同一行，值用双引号；布尔值以字符串 `true` / `false` 表达并经类型校验。禁止重复属性名。
- YAML front matter 仅在首行 `---` 且有闭合 `---`、且内容为映射时解析。禁用自定义类型、任意对象构造与无界别名展开；不能解析时报告错误而不覆盖文件。
- `<!-- can:id=p-001 -->` 为显式块 ID，紧邻下一块（允许一个空行）。普通 Markdown 不强制写 ID，涉及锚点或批注时必须持久化。指令用 `id` 属性。未知指令/字段保留源文并报告，不执行其中代码。禁止自动执行 HTML、宏、外部链接或脚本。
- 标准图片语法 `![alt](assets/image.png)` 用于行内图片；需要高级属性时使用 `::image`。行内 `:image` 用于带尺寸的行内图。普通预览器可以显示标准正文；高级指令未必能正常显示，提供 `export --format plain-md` 降级输出。

### 2.1 核心示例

```markdown
---
can-format: "0.1"
page:
  size: A4
  margin: ["25mm", "25mm", "25mm", "25mm"]
styles:
  Normal:
    font-family: ["Arial", "Noto Sans CJK SC"]
    font-size: "11pt"
    line-height: 1.5
    space-after: "6pt"
  Heading1:
    font-size: "18pt"
    bold: true
    keep-with-next: true
---

# 研究计划

<!-- can:id=p-001 -->
本文讨论开源基础设施如何改变艺术实践的条件。

::image[装置现场]{id="fig-001" src="assets/work.png" width="45%" anchor="p-001" align="right" wrap="square" gap="3mm"}

::pagebreak

## 研究方法
```

## 3. 文件组织与权威来源

工作目录：

```
project/
  document.md         # 权威正文、样式和可编辑布局属性
  assets/             # 图像、媒体、附件
  .can/
    manifest.json     # 格式版本、资源清单、校验值、导入来源
    source-map.json   # ID 与源 OOXML 节点、部件及范围映射
    original.docx     # 导入时的不可变原始包（可选，新建无需此项）
    objects/          # 无法文本化的部件及关系依赖（可选）
    review.json       # 复杂审阅范围和历史（如有）
```

普通文档可仅有 `.md`；含复杂对象的文档需携带资源目录。可选 ZIP 打包扩展名 `.canword` 尚未正式注册。不能把派生 AST 或页面缓存当作第二份可修改的正文。源映射和缓存可重建，但原始 Office 兼容数据、资产和审阅数据不可任意删除。Markdown 明确属性优先于导入快照；未表达属性按保留规则继承原始数据。

## 4. 中间数据模型

解析生成带源码范围的 AST，再归一化为 DocumentModel。编辑器、排版器和导出器共享模型；每次提交须能序列化回 Markdown。模型节点含 `id`, `type`, `attrs`, `children`, `sourceRange`, 可选 `originRef`。根对象含 `formatVersion`, `documentId`, `revision`, `styles`, `sections`, `assets`, `annotations`, `compatibilityRefs`。节点类型包括 document、section、paragraph、heading、run、list、listItem、table、row、cell、image、math、break、field、note、opaque。

段落内文字按 Unicode grapheme cluster 安全操作，API 范围使用明确的 UTF-16 code unit 偏移（与 JS 编辑器一致），拒绝切断代理对和字素边界。映射到 OOXML 时再分解为各 run 的偏移。块 ID 不依赖行号、页码、文本内容或随机位置；移动时保持，复制时生成新的 ID。拆分保留首段 ID，后段生成 ID；合并保留首段 ID，显式重定位其他引用。删除锚定段落必须产生冲突诊断，不可擅自移到其他段落。

## 5. 类型、单位与样式

长度允许 `mm`, `cm`, `in`, `pt`，百分比仅用于规定了参照容器的属性（如图片宽度相对当前栏的可用宽度）。`px` 不作为持久格式默认单位。内部使用整数 EMU，计算保留高精度，写出时按目标单位四舍五入；保留导入的原始值避免无修改量化漂移。

1 in = 914400 EMU；1 mm = 36000 EMU；1 pt = 12700 EMU；1 pt = 20 twips。OOXML 字号通常为半磅单位，自动行距为 1/240 行单位，表格百分比通常为 1/50 百分点，不能统一按 EMU 写出。

样式优先级：文档默认值 → 命名样式继承链 → 节点直接属性。表格条件样式、主题字体、编号样式与 Office 兼容设置按 OOXML 规则单独解析，不简化为普通 CSS 继承。样式循环引用必须报错。缺失字体记录替代字体及影响，PDF 和预览共享字体资源。页边距顺序为上、右、下、左。

| 范围 | v0.1 属性 | 约束/默认 |
|---|---|---|
| page | size, width, height, margin, orientation | 默认 A4、25mm、portrait；custom 需 width/height |
| paragraph | style, align, indent-left/right/first, space-before/after, line-height, keep-with-next, keep-lines, widow-control | align: left/right/center/justify；行高数字为倍数，长度为固定值 |
| run | font-family, font-size, bold, italic, underline, color, strike, baseline | 色值 #RRGGBB；baseline normal/super/sub |
| section | id, columns, column-gap, break-before, page-profile | break-before: next-page/continuous/even-page/odd-page |
| image | id, src, width, height, anchor, align, wrap, gap, x, y, relative-x, relative-y, rotation, behind, allow-overlap, wrap-side, crop | 详见第 6 节 |
| table | id, width, columns, layout, repeat-header | layout: fixed/auto；v0.1 可编辑核心优先 fixed |
| cell | colspan, rowspan, align, valign, fill, padding | colspan/rowspan 为正整数，不可重叠 |

`page-profile` 引用 front matter 中 `page-profiles` 的命名页面配置。`:::section` 的属性描述该节开始位置；导出 OOXML 时应将前一节的 `sectPr` 写在前一节结束段落，末节写入 body 末尾，不能按 Markdown 开始标签机械插入。

行内局部样式示例：`:span[重要文字]{font-size="12pt" color="#000000"}`。段落样式通过 `:::paragraph{style="Quote"}` 容器包裹恰好一个普通段落。`::pagebreak` 与 `::columnbreak` 对应显式分页和分栏；自动分页不得写成显式分页。

## 6. 图片与图文布局（核心）

图片内容与布局独立：`src` 引用项目内资源，`alt` 由标签提供。原始图片文件保留，裁切、缩放不破坏源像素。路径禁止逃逸工作目录，远程资源须经用户授权下载并固定为本地资产。

### 6.1 布局属性

- `width` / `height`：默认按自然尺寸（DPI 缺失采用 96 dpi）且约束在可用宽度内；仅指定一边时按原始纵横比推导另一边。两边同时指定允许变形，UI 提供锁定比例开关。导入时优先保留原始 OOXML extent。
- `anchor`：段落 ID；独立指令缺省绑定前一正文段落，没有前一段时创建合法承载段落。浮动对象始终附着在某个 story 中的段落；固定位置仍有锚点。
- `wrap`：inline、square、tight、through、top-bottom、none。`none` 配合 `behind` 控制衬于文字下或浮于文字上；不能将 behind/front 当成 OOXML 独立环绕类型。`wrap-side` 为 both/left/right/largest（仅在适用环绕类型中使用）。
- `align`：left/center/right，属于水平定位；`x` 与 `align` 互斥。`relative-x`：column/page/margin/character；`relative-y`：paragraph/line/page/margin；`y` 为相对参照的距离。默认水平以 column，垂直以 paragraph 为参照。需区分文字内行图片与浮动锚点的语义。
- `gap`：环绕距离，单值或四边长度（上右下左）。`rotation` 为度，`crop` 为原图归一化四边裁切比例（上右下左），`allow-overlap` 默认为 false。复杂 OOXML 轮廓可用 `contour-ref` 引用闭合多边形数据，单位及坐标系必须记录。
- v0.1 原生编辑优先支持 inline、square、top-bottom、none；tight/through 原生保留和导出，精确轮廓编辑列入下一里程碑。

### 6.2 布局算法

页面宽度 W，左右边距 L、R，当前栏宽 C，图宽 I = C × p，图文距离 G。右侧矩形浮动图占用区间 [C−I−G, C]，相交行可用宽度为 C−I−G。例：A4，左右 25mm，正文 160mm，图宽 45% = 72mm，左侧环绕间距 3mm，可用文字宽 85mm。

通用算法：将浮动图实际包围盒或轮廓映射至页内坐标；按文字行的垂直区间求交；将排斥区间从栏宽中扣除，根据 wrap-side 选择可用区间；文字 shaping 与断行在剩余区间完成。tight/through 应处理轮廓凹部、透明区域与 Word 特定 wrap polygon 语义差异，不可简单用 CSS float 代替全部功能。

浏览器 CSS Shapes、Page Floats 与 Fragmentation 是技术参考，不是 DOCX 排版标准。多图网格在 v0.1 以固定表格布局表达，每格可含独立图片，保证 Word 可编辑；任意 CSS Grid/Flexbox 暂不进入工作格式。

### 6.3 OOXML 转换

inline → `w:drawing/wp:inline`；浮动 → `w:drawing/wp:anchor`，保存 positionH/V、extent、distT/B/L/R、relativeHeight、behindDoc、allowOverlap 等。图像引用通过 `a:blip` 的关系 ID 连接到 media part；裁切为 `a:srcRect`；旋转为 `a:xfrm@rot`（1/60000 度）。图片尺寸同时维护相关 DrawingML extent，保留非视觉属性及 alt text。百分比宽度导出时按当前参照宽度计算实际尺寸；Word 再打开时动态百分比行为未必保留。Can 原生百分比可通过项目元数据保留，不能承诺裸 DOCX 重导入后总能恢复。

## 7. 表格、节、页眉页脚与公式

普通表格使用 GFM。复杂表格采用以下容器；网格列数、跨行和跨列覆盖关系必须可验证。

```markdown
:::::table{id="t-001" columns="40%,60%" layout="fixed"}
::::row
:::cell{colspan="2"}
**研究方法**
:::
::::
::::row
:::cell
方法
:::
:::cell
图像实验
:::
::::
:::::
```

`columns` 为逗号分隔长度或百分比，混合时总宽不得超出表宽。跨行/跨列不可重叠，重复表头须为连续起始行；超大单元格按分页规则或诊断处理。

页眉/页脚使用 `:::header{variant="default" section="s-001"}` 或 `:::footer`，容器内为普通 Markdown。variant 支持 default/first/even，导入时必须保留链接到前节、首页与奇偶页配置。字段 `:field[1]{code="PAGE"}` 的标签为缓存显示值，导出为对应字段而非固定文本。目录、交叉引用、页码等动态字段不得由不可靠的预览值覆盖。脚注 `[^n]` / `[^n]: text`；数学 `$...$` 与 `$$...$$` 为本草案的显式 math 扩展（行内美元号冲突须有转义规则），LaTeX ↔ OMML 仅支持已测试子集，复杂公式保留原始 OMML。

## 8. 双向转换协议

### 8.1 DOCX → Markdown

1. 安全读取 OPC ZIP：限制解压体积、条目数量及路径，解析 content types、关系图、主文档、styles、numbering、settings、主题及所有 story parts；禁止 XML 外部实体和网络解析。
2. 建立不可变原包快照及源映射，处理 Strict/Transitional 命名空间和兼容标记；不可在保留流程中自动清除未知标记或 AlternativeContent。
3. 解析段落、runs、编号、图片、表格、节、审阅对象；将可表达信息写入 Markdown，不能表达的子树或部件记录为 opaque refs，连同依赖关系及原始顺序。
4. 提取资产并校验，生成稳定 ID。对于原始 w14:paraId 等可用标识只作来源参考，不假设所有文档都具有全局唯一 ID。
5. 输出 document.md、manifest 和诊断。任何导入失败不得覆盖来源 DOCX。

### 8.2 Markdown → DOCX

新文档：解析并校验 → 建立 OPC 部件和关系 → 将模型写入 WordprocessingML、DrawingML、OMML → 分配唯一 ID/关系 → 校验 ZIP、XML 及语义 → 临时文件原子替换目标。

导入文档：以原包为基线，计算 AST 语义差异；未修改的部件保留原始未压缩字节（ZIP 压缩元数据可变），仅更新受影响节点及依赖。已修改段落按 run diff 保留未变片段的直接样式与范围标记，不整体替换整段 XML。关系、编号、书签及批注 ID 冲突必须重分配并更新全部引用。遇到未知结构与修改范围重叠，阻止无提示保存，允许用户保留原对象、显式转换或取消。

无修改往返优先直接复制原文件。禁止承诺重新序列化后的 ZIP 字节完全相同。宏启用文档、数字签名、IRM、加密文档、受保护或外部依赖对象不得默默转换或运行；签名在修改后通常失效，必须报告。

### 8.3 导出策略与诊断

默认 `strict`：无法保证内容/结构保留时阻止导出；`compatible`：用户明确批准后允许可编辑降级；`visual`：允许局部栅格化但必须报告不可编辑对象。PDF 是固定视觉输出，不是双向编辑主格式。每次转换生成 JSON report，含 sourceHash, targetFormat, mode, nodeId, feature, severity, action, message, sourceLocation。级别 error/warning/info；示例 `LOSS-IMAGE-ANCHOR`, `UNSUPPORTED-OBJECT`, `FONT-SUBSTITUTED`, `RELATIONSHIP-BROKEN`, `SIGNATURE-INVALIDATED`。不允许用总体评分掩盖正文/资产丢失。

## 9. 分页排版引擎

布局输出为 PageLayout：页面、栏、行、字形、对象包围盒、源节点/偏移映射。输入为归一化文档及字体环境，输出独立缓存，不将自动分页写回 Markdown。使用字体 shaping、Unicode 断行、CJK 禁则、双向文字处理；参考 HarfBuzz、ICU 等成熟库（采用前审计许可证）。Word 的兼容选项、字体度量、编号和表格行为是 Office 模式关键输入，不能保证浏览器排版与 Word 像素级一致。

伪代码：

```
layout(document, previousLayout, changedRange):
  resolveStylesAndFonts()
  start = earliestAffectedPage(changedRange, anchors, notes, fields)
  while remainingContent:
    createPageAndColumns()
    measureAndPlaceBlocks()
    placeAnchoredFloatsAndReflowAffectedLines()
    reserveFootnotesAndReflowUntilStable()
    resolveBreakConstraintsAndTableFragments()
    finalizePage()
    if suffixStateEqualsPreviousLayout(): reuseVerifiedSuffix(); break
  updatePageDependentFields()
  repeatIfFieldWidthsChangedWithinIterationLimit()
  if nonConvergent: reportDiagnosticAndUseDeterministicFallback()
```

强制分页优先，保留标题与下一段同页、孤行控制、表格重复表头；浮动对象移动与脚注区域变化可能回溯影响前页，因此不能只从编辑页盲目向后布局。对超大对象或不可能同时满足的约束使用确定性降级，报告冲突，禁止无限循环。PDF 使用同一冻结的 PageLayout 产生文字、矢量及图片，而非整页截图；嵌入字体须尊重字体授权。

## 10. 人与 Agent 同步

编辑器的每个提交必须是事务：解析/校验 → 更新模型 → 最小化源码变更 → 更新文件版本与布局。外部文件修改由 watcher 捕获并 debounce，比较已提交基线、编辑器未保存修改、外部修改三者。无冲突自动合并；重叠文字或复杂对象冲突进入人工审阅。ID 被删除时仅在唯一可靠映射下恢复，否则提示；不能按相似文本自动绑定图片。写入使用原子替换及 revision/hash 检查。

建议 CLI 合同（尚未实现）：

```
canword import input.docx --out project/
canword validate project/
canword export project/ --format docx --mode strict --out output.docx
canword export project/ --format pdf --out output.pdf
canword diff project/ --base <revision>
canword apply project/ --base <revision> --patch changes.json
```

API 操作示例：replaceText(nodeId, range, text)、setAttributes(nodeId, attrs)、insertNode(parentId, index, node)、moveNode(nodeId, parentId, index)、deleteNode(nodeId)。操作批次须带 baseRevision，并返回修改后的 revision、ID 变更、冲突及诊断。接口不可自动运行宏、脚本或远程命令。读取、写入、导出和覆盖分别控制权限。

## 11. 技术选型与里程碑

建议原型：TypeScript + unified/remark（CommonMark/GFM/directive）；C# .NET Open XML SDK（MIT）作为独立转换验证器和 OOXML 实现候选；ProseMirror/Canvas 等为编辑层候选；分页原型对比 Paged.js、浏览器及成熟文档引擎。不得将多个候选引擎未经测试直接组合成最终架构。锁定版本，生成 SBOM、审计直接和传递依赖及字体许可证。Pandoc 可作为对照转换器而非无损转换权威。所有集成方式须单独评估商业发行义务。

- M0：语法解析器、AST 序列化、模型校验及诊断。
- M1：最小 DOCX 双向转换：正文、样式、分页、图片、固定表格；原包保留和局部修改。
- M2：分页和图片定位原型，行内/四周/上下/无环绕，PDF 一致输出。
- M3：外部 Agent 编辑、ID 映射、三方合并；复杂表格、节及页眉页脚。
- M4：脚注、公式、审阅、目录、编号、轮廓环绕等深度兼容。
- M5+：完整 Office 功能矩阵（邮件合并、内容控件、保护、无障碍、协作、宏兼容策略等）。

## 12. 验收

详见 TESTS.md 与 OOXML-MAPPING.md。区分内容、结构和视觉三类指标；任何未修改内容丢失都是阻断性缺陷。原型不以任意百分比代替明确的通过条件。Microsoft Word 桌面版必须进入最终验证环境；Open XML SDK 校验只验证结构约束，不能证明 Word 视觉正确。

## 13. 规范参考

- CommonMark 0.31.2: https://spec.commonmark.org/0.31.2/
- GFM: https://github.github.io/gfm/
- remark-directive: https://github.com/remarkjs/remark-directive
- Pandoc manual: https://pandoc.org/MANUAL.html
- ECMA-376: https://ecma-international.org/publications-and-standards/standards/ecma-376/
- Microsoft WordprocessingML: https://learn.microsoft.com/en-us/office/open-xml/word/structure-of-a-wordprocessingml-document
- Drawing anchor: https://learn.microsoft.com/en-us/dotnet/api/documentformat.openxml.drawing.wordprocessing.anchor?view=openxml-3.0.1
- Markup compatibility: https://learn.microsoft.com/en-us/office/open-xml/general/introduction-to-markup-compatibility
- Open XML SDK: https://github.com/dotnet/Open-XML-SDK
- W3C CSS Paged Media: https://www.w3.org/TR/css-page-3/
- CSS Fragmentation: https://www.w3.org/TR/css-break-3/
- CSS Shapes: https://www.w3.org/TR/css-shapes-1/
- CSS Page Floats: https://www.w3.org/TR/css-page-floats-3/
