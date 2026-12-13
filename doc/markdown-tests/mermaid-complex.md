# 复杂 Mermaid 测试用例集

2026-12-07 · 10 个用例 · 9 个有效图块、1 个故意错误的图块

用各应用的排版模式打开同一份样本。记录应用版本、Mermaid 版本、浅色或深色主题。MER-07 分别在宽窗口和窄窗口复测，MER-10 在副本上执行。Typora 可作为图表渲染对照，iTypora 0.4.4 的验收点是保留可编辑代码及周围正文。

## MER-01 多层流程图

检查三个阶段、内部审核子图、两条有文字的分支、返回修改的回路和送达记录的虚线。起点、判断和终点应可凭形状区分。中文与标点应完整显示。

```mermaid
flowchart TB
    accTitle: 文稿发布流程
    accDescr: 文稿通过审核后发布，退回的文稿重新进入审核。
    subgraph Intake["提交阶段"]
        direction LR
        Start([开始]) --> Draft["编辑草稿"]
        Draft --> Submit["提交文稿"]
    end
    subgraph Review["审核阶段"]
        subgraph Checks["并行检查"]
            direction LR
            Format["检查排版"]
            Links["检查链接"]
        end
        Submit --> Format
        Submit --> Links
        Format --> Decision{"两项检查均通过？"}
        Links --> Decision
    end
    subgraph Release["发布阶段"]
        direction LR
        Publish["发布到预览"] --> Done([完成])
    end
    Decision -->|通过| Publish
    Decision -->|退回| Fix["修改后重新提交"]
    Fix --> Submit
    Publish -.-> Log[("发布记录")]
    classDef decision fill:#fef3c7,stroke:#b45309,color:#4c1d0b
    class Decision decision
```

## MER-02 分支和并行时序图

检查五条生命线，重试循环内有命中和未命中两条分支。只有未命中分支访问解析器，两个并行分支分别写缓存和记录用时。末尾显示加载标签的可选分支。

```mermaid
sequenceDiagram
    autonumber
    actor Reader as 读者
    participant Editor as 编辑器
    participant Cache as 本地缓存
    participant Renderer as 解析器
    participant Metrics as 计时器
    Reader->>Editor: 打开测试文稿
    activate Editor
    Note over Editor,Cache: 按文稿修订号区分缓存
    loop 最多两次尝试
        Editor->>Cache: 查询图表
        alt 命中
            Cache-->>Editor: 返回已有图表
        else 未命中
            Cache-->>Editor: 返回空结果
            Editor->>Renderer: 解析图表源码
            activate Renderer
            Renderer-->>Editor: 返回图表
            deactivate Renderer
            par 写入缓存
                Editor->>Cache: 保存图表
            and 记录用时
                Editor->>Metrics: 记录解析耗时
            end
        end
    end
    opt 可选标签已开启
        Editor-->>Reader: 显示图表与标签
    end
    Editor-->>Reader: 完成显示
    deactivate Editor
```

## MER-03 复合状态与汇合

检查「处理中」的内部状态、并行分叉与汇合，以及失败后从「待处理」重新进入的路径。外层终止状态应只有「完成」分支能到达。

```mermaid
stateDiagram-v2
    direction LR
    [*] --> Waiting
    state "待处理" as Waiting
    state "处理中" as Processing {
        state split <<fork>>
        state join <<join>>
        [*] --> split
        split --> Parse
        split --> Measure
        Parse --> join
        Measure --> join
        join --> [*]
    }
    state Choose <<choice>>
    state "完成" as Complete
    state "保留原文" as Fallback
    Waiting --> Processing: 收到文稿
    Processing --> Choose: 检查结束
    Choose --> Complete: 两项通过
    Choose --> Fallback: 任一失败
    Fallback --> Waiting: 修改后重试
    Complete --> [*]
    note right of Fallback : 允许继续编辑原文
```

## MER-04 含中间表的 ER 图

核对五个实体、主键、外键、唯一键及中文字段备注。文稿和标签通过 `DOCUMENT_TAG` 建立多对多关系，组合键的两个字段都应该标为 PK 和 FK。

```mermaid
erDiagram
    AUTHOR ||--o{ DOCUMENT : owns
    DOCUMENT ||--|{ REVISION : contains
    DOCUMENT ||--o{ DOCUMENT_TAG : assigns
    TAG ||--o{ DOCUMENT_TAG : uses

    AUTHOR {
        int id PK
        string display_name
        string alias UK
    }
    DOCUMENT {
        int id PK
        int author_id FK
        string title "文稿标题"
    }
    REVISION {
        int id PK
        int document_id FK
        int revision_number
    }
    TAG {
        int id PK
        string name UK
    }
    DOCUMENT_TAG {
        int document_id PK, FK
        int tag_id PK, FK
    }
```

## MER-05 类图的继承与组合

检查渲染接口、两个实现类、接口实现、关联、组合和依赖。组合端的 `1` 与 `0..*` 应各在正确一侧。泛型属性、参数和返回类型应完整显示。

```mermaid
classDiagram
    direction LR
    class PreviewProvider {
        <<interface>>
        +render(String source) Preview
    }
    class DiagramProvider
    class PlainTextProvider
    class Document {
        -String title
        -List~Block~ blocks
        +append(Block block) void
        +getBlocks() List~Block~
    }
    class Block {
        +String text
    }
    class Preview {
        +String description
    }
    PreviewProvider <|.. DiagramProvider
    PreviewProvider <|.. PlainTextProvider
    Document "1" *-- "0..*" Block : contains
    DiagramProvider --> Preview : produces
    DiagramProvider ..> Block : reads
```

## MER-06 带依赖与里程碑的甘特图

检查三段任务泳道，冻结样本和发布验收版是两个里程碑。排版与语法回归均依赖冻结样本，兼容性复核须等两者完成后开始。任务工期应排除周末。

```mermaid
gantt
    title 文稿排版验收计划
    dateFormat YYYY-MM-DD
    axisFormat %m-%d
    todayMarker off
    excludes weekends

    section 准备
    整理测试文稿      :done, docs, 2026-12-07, 2d
    冻结样本          :milestone, freeze, after docs, 0d

    section 实现
    修正排版样式      :crit, layout, after freeze, 4d
    语法回归检查      :syntax, after freeze, 3d

    section 验收
    兼容性复核        :crit, verify, after layout syntax, 2d
    发布验收版        :milestone, release, after verify, 0d
```

## MER-07 宽流程图与长标签

检查 20 个横向连续节点。宽窗口与窄窗口都必须能访问起点 P01、终点 P20 和包含长中文的节点 P16。缩放、滚动或适配窗口后检查字形、箭头与最右节点是否完整，图后的正文仍须可见。

```mermaid
flowchart LR
    P01["01 读取"] --> P02["02 校验"]
    P02 --> P03["03 解码"] --> P04["04 分段"]
    P04 --> P05["05 标题"] --> P06["06 列表"]
    P06 --> P07["07 表格"] --> P08["08 图片"]
    P08 --> P09["09 链接"] --> P10["10 代码"]
    P10 --> P11["11 样式"] --> P12["12 布局"]
    P12 --> P13["13 测量"] --> P14["14 换行"]
    P14 --> P15["15 配色"]
    P15 --> P16["16 检查中文长标签、Markdown 标点和标记 😀 是否被完整保留"]
    P16 --> P17["17 定位"] --> P18["18 预览"]
    P18 --> P19["19 核对"] --> P20(["20 完成"])
    P06 -.-> P12
    P12 -.-> P18
```

宽图后的正文定位标记。

## MER-08 图块级配置

核对图块自己的标题、节点配色和由上往下的方向。浅色与深色主题都应保有可辨识文字。再检查本图配置是否错误地改变后面的恢复图。

```mermaid
---
title: 仅本图使用的配色
config:
  theme: base
  themeVariables:
    primaryColor: "#dbeafe"
    primaryTextColor: "#1e3a8a"
    primaryBorderColor: "#2563eb"
    lineColor: "#334155"
---
flowchart TB
    Source["选取 Markdown 文稿"] --> Parse{"解析通过？"}
    Parse -->|是| Render["显示图表"]
    Parse -->|否| Text["显示原文"]
    Render --> Return(["继续编辑"])
    Text --> Return
```

## MER-09 错误图块隔离

第一个图块故意缺少右方括号。支持 Mermaid 的应用应在此图块提供错误反馈；回退为源码时应保留错误内容。检查下方的标记段落、有效图块和末尾表格仍可显示。补上 `Broken[缺少右方括号` 的右方括号后，该图应能单独恢复。

```mermaid
flowchart LR
    Broken[缺少右方括号
```

错误图后的正文定位标记。

```mermaid
flowchart LR
    Before["后续独立图块"] --> After(["可显示"])
```

| 验证对象 | 预期 |
| --- | --- |
| 恢复图 | 仍可单独渲染或按代码回退 |
| 正文与表格 | 图表处理后保持可读 |

## MER-10 源码编辑与存储往返

在副本中把 MER-02 的「记录解析耗时」改为「记录渲染耗时」。检查渲染结果或可编辑代码更新。撤销后原文字恢复。重做并存储，关闭再打开，检查新文字仍在，并核对图表命名、围栏、中文和缩进。

支持渲染的应用还需检查相邻图块的输出与主题。iTypora 的代码回退验收重点是源文本可编辑且存储保真。若应用自行规范化源码，记录实际差异。

## 复测记录

记录 MER-01 至 MER-08 为「渲染」「代码回退」「语法不兼容」或「异常」。MER-09 分别记录错误图、有效图和后续正文。MER-10 记录编辑、撤销、重做、保存后重开各步结果。

### 本次基线

- Mermaid 11.13.0 通过九个有效图块的语法校验，MER-09 的错误图按预期失败，补闭合符后通过。
- Typora 1.14.15 显示了九个有效图块。MER-09 的语法错误、后续独立图及正文表格同时可见。

### 2026-12-07 复测

| 用例 | iTypora 0.4.4 | Typora 1.14.15 |
| --- | --- | --- |
| MER-01 至 MER-08 | 保留 Mermaid 围栏和可编辑源码。用原生编辑器跑通 550 和 1180 点宽度下的浅色、深色布局，源码保持一致。 | 基线九个有效图块均可渲染。本轮重开确认长中文标签和宽图末端节点可读，宽窄窗口与深浅色的视觉对照待测。 |
| MER-09 | 错误图保留原文，十个图块均识别为围栏代码。错误图后仍识别出正文和表格。 | 显示错误反馈，后续独立图和标记段落仍可用。 |
| MER-10 | 编辑、撤销、重做、保存并重开通过。副本与预期 Markdown 逐字节一致。 | 在源码视图编辑并验证撤销、重做、保存、重开。重开后图表显示新文字，副本与预期 Markdown 逐字节一致。 |

语法参考：[流程图](https://mermaid.js.org/syntax/flowchart.html) · [时序图](https://mermaid.js.org/syntax/sequenceDiagram.html) · [状态图](https://mermaid.js.org/syntax/stateDiagram.html) · [ER 图](https://mermaid.js.org/syntax/entityRelationshipDiagram.html) · [类图](https://mermaid.js.org/syntax/classDiagram.html) · [甘特图](https://mermaid.js.org/syntax/gantt.html) · [图块级配置](https://mermaid.js.org/config/configuration.html)
