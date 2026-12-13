---
title: "扩展语法对照"
tags:
  - markdown
  - regression
---

# 扩展语法对照

## EXT-04 文档元数据

本段上方的 YAML 位于文档开头。

## EXT-05 正文目录

[toc]

## EXT-06 提示块

> [!NOTE]
> 记录正常过程，包含 **重要文字**。

> [!WARNING]
> 请检查输入文件。

## EXT-07 扩展行内样式

==高亮词== · H~2~O · X^2^ · <u>下划线</u> · :smile:

## EXT-08 文档关系图

```mermaid
classDiagram
    class Notebook
    class Page
    Notebook --> Page : contains
```

## EXT-09 无效图表的恢复

```mermaid
flowchart LR
    Start[未闭合标签
```

此段位于无效图表之后，仍应显示和编辑。

## CM-06 引用式图片

![引用式青绿色图标][icon]

[icon]: assets/sample%20image.png "引用式 PNG"

## CM-07 HTML 实体和行内代码

正文中的 &copy; 与 &#x1F642;。

作为代码保留字面量：`&copy;` 和 ``a`b``。

## CM-09 列表分段

- 第一项的第一段。

  第一项的第二段。

  1. 嵌套的第一项
  2. 嵌套的第二项

- 第二项。

## CM-10 引用链接边界

[完整引用][guide] · [guide][] · [guide] · [缺失引用][missing]

[guide]: https://example.com/guide "参考"

## GFM-05 无效表头和超出列数

| 少一列 | 表头 |
| --- |
| 正文 | 内容 |

| 合法 A | 合法 B |
| --- | --- |
| 第一列 | 第二列 | 此列超出 |
| 缺列 |

## GFM-06 裸网址的标点边界

括号内 (https://example.com/path)，句点前 www.example.com. 联系 test@example.com。
