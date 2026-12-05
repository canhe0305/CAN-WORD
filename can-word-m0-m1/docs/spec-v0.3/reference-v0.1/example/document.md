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

# Can.word 双向转换测试

<!-- can:id=p-001 -->
这是一段用于测试图片锚点的正文。Agent 在前面增加文字时，图片应保持与本段的关联。右侧浮动图片占据正文宽度的百分之四十五，图文间距为三毫米。

::image[合成图片测试资源]{id="fig-001" src="assets/work.png" width="45%" anchor="p-001" align="right" wrap="square" gap="3mm"}

<!-- can:id=p-002 -->
这段文字用于检查环绕布局以及后续段落的重新分页。**粗体**、*斜体*和[链接](https://spec.commonmark.org/)应正确转换成可编辑的 Word 对象。

:::::table{id="t-001" columns="40%,60%" layout="fixed"}
::::row
:::cell{colspan="2"}
**测试表格**
:::
::::
::::row
:::cell
对象
:::
:::cell
图片、文字与表格
:::
::::
:::::

::pagebreak

## 第二页

这里是显式分页后的内容。
