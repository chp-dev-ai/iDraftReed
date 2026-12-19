# iDraftReed Mermaid 兼容性与编辑功能检测报告

2026-12-19 · 基线提交：`ed7bb5c` · [返回文档索引](README.md) · [复杂用例集](markdown-tests/mermaid-complex.md)

本文档基于静态代码审计与自动化实测（`WKWebView` 真实渲染管线 + `MermaidFlowchart` 语法往返测试），对 iDraftReed 当前的 **Mermaid 渲染兼容性**、**安全与性能边界**以及**查看／编辑功能**进行全面评估，并列出已发现的问题与改进建议。

---

## 1. 检测环境与架构基线

| 项目 | 实测配置 / 参数 | 代码位置 |
| --- | --- | --- |
| 操作系统 | macOS `27.3`（`Darwin arm64`） | — |
| 内置引擎版本 | `Mermaid 12.4.1`（离线单包 `5.5 MiB`，含 Pele `layered` 布局引擎） | [Resources/Mermaid/mermaid.min.js](../Resources/Mermaid/mermaid.min.js) |
| 渲染管线 | 按需懒加载非持久 `WKWebView` → `mermaid.render` → `WKWebView.createPDF` → `NSPDFImageRep` → TextKit 2 `NSTextAttachmentViewProvider` | [MermaidPreview.swift](../Sources/iDraftReed/MermaidPreview.swift)、[render.js](../Resources/Mermaid/render.js) |
| 安全隔离 | `CSP: default-src 'none'`、禁外部导航、`securityLevel: 'strict'`、`secure` 锁定核心配置项、`htmlLabels: false` | [renderer.html](../Resources/Mermaid/renderer.html)、[render.js](../Resources/Mermaid/render.js) |
| 资源与限额 | 单图源码 `≤ 32 KiB`、`maxEdges: 350`、输出边长 `1–4096 pt`、单图 PDF `≤ 4 MiB`、LRU 缓存 `24` 张 / `24 MiB`、队列上限 `24`、超时 `8 s`、空闲 `6 s` 销毁 WebView | [MermaidPreview.swift](../Sources/iDraftReed/MermaidPreview.swift) |
| 自动化回归脚本 | `Scripts/verify-mermaid`（子图 `direction`、扩展连线、嵌套子图 CRUD、重命名、非流程图拒绝） | [Scripts/verify-mermaid](../Scripts/verify-mermaid) |

---

## 2. Mermaid 渲染兼容性实测

通过独立 AppKit + `WKWebView` 测试驱动直接加载包内 `renderer.html` 与 `render.js`，并对输出执行 `createPDF` 与 `NSPDFImageRep` 校验，结果如下：

### 2.1 图表类型兼容矩阵（26 种语法）

**25 / 26 种**图表语法均可在完全离线状态下渲染为有效的矢量 PDF 图表：

| 分类 | 图表关键字 | 渲染与矢量 PDF 校验 | 实测尺寸示例 (pt) | 说明 |
| --- | --- | :---: | --- | --- |
| 核心标准图 | `flowchart` (`TD`/`TB`/`LR`/`RL`/`BT`) | ✅ 通过 | `187 × 414` | 同时支持可视化编辑与原位源码编辑 |
| 核心标准图 | `graph`（旧版流程图关键字） | ✅ 通过 | `358 × 65` | 同时支持可视化编辑与原位源码编辑 |
| 核心标准图 | `sequenceDiagram` | ✅ 通过 | `450 × 317` | 支持 `autonumber`、`alt`/`loop`/`par`/`opt`、中英文角色 |
| 核心标准图 | `stateDiagram` / `stateDiagram-v2` | ✅ 通过 | `152 × 159` | 支持复合状态、`<<fork>>`/`<<join>>`/`<<choice>>`、备注 |
| 核心标准图 | `classDiagram` | ✅ 通过 | `116 × 251` | 支持泛型 `~T~`、`<<interface>>`、多重度与五种关系线 |
| 核心标准图 | `erDiagram` | ✅ 通过 | `116 × 277` | 支持 `PK`、`FK`、`UK` 及中文字段注释 |
| 核心标准图 | `gantt` | ✅ 通过 | `960 × 124` | 支持 `milestone`、`crit`、`after` 多重依赖与 `excludes` |
| 核心标准图 | `pie` | ✅ 通过 | `551 × 450` | 支持标题与数值比例扇区 |
| 进阶标准图 | `gitGraph` | ✅ 通过 | `253 × 176` | 支持分支、切换、提交与合并 |
| 进阶标准图 | `journey` | ✅ 通过 | `500 × 540` | 用户旅程图正常生成矢量图 |
| 进阶标准图 | `mindmap` | ✅ 通过 | `146 × 354` | 缩进层级与节点形状正常渲染 |
| 进阶标准图 | `timeline` | ✅ 通过 | `895 × 478` | 时间轴正常渲染 |
| 进阶标准图 | `quadrantChart` | ✅ 通过 | `500 × 500` | 四象限坐标与数据点正常渲染 |
| 进阶标准图 | `requirementDiagram` | ✅ 通过 | `164 × 200` | 需求块属性完整显示 |
| 进阶标准图 | `C4Context`（及 C4 系列） | ✅ 通过 | `832 × 511` | `Person`、`System`、`Rel` 正常渲染 |
| 扩展 / Beta 图 | `sankey-beta` | ✅ 通过 | `600 × 413` | 桑基流向图正常生成 `viewBox` 与 PDF |
| 扩展 / Beta 图 | `xychart-beta` | ✅ 通过 | `700 × 500` | 柱状／折线直角坐标图正常渲染 |
| 扩展 / Beta 图 | `block-beta` | ✅ 通过 | `187 × 45` | 分栏块图正常渲染 |
| 扩展 / Beta 图 | `packet-beta` | ✅ 通过 | `1026 × 62` | 网络报文结构图正常渲染 |
| 扩展 / Beta 图 | `kanban` | ✅ 通过 | `425 × 94` | 看板列与任务项正常渲染 |
| 扩展 / Beta 图 | `architecture-beta` | ✅ 通过 | `361 × 180` | 架构服务组件与方向端口连线正常 |
| 扩展 / Beta 图 | `radar-beta` | ✅ 通过 | `700 × 700` | 雷达图正常渲染 |
| 扩展 / Beta 图 | `treemap-beta` | ✅ 通过 | `996 × 371` | 矩形树图正常渲染 |
| 扩展 / Beta 图 | `venn-beta` | ✅ 通过 | — | 韦恩图正常渲染 |
| 外部插件图 | `zenuml` | ❌ 回退代码块 | — | 需外部 `@mermaid-js/mermaid-zenuml` 插件，未内置；抛错后安全回退为代码块 |

### 2.2 复杂样本集（`MER-01`–`MER-10`）与特性兼容性

| 测试维度 | 用例 / 输入特征 | 实测结果 | 详细表现 |
| --- | --- | :---: | --- |
| 复杂回归集 | `mermaid-complex.md` 全部 10 个图块 | ✅ 10/10 符合预期 | 9 个有效图块全部输出高清矢量 PDF（`32 KB–131 KB`）；`MER-09` 错误图块独立回退源码，后续图块和表格不受污染 |
| 图块级配置 | YAML Frontmatter（`--- title / config ---`） | ✅ 通过 | 支持单图自定义 `title` 与 `themeVariables`，且每次调用前重新 `mermaid.initialize`，不会污染后续图块 |
| 初始化指令 | `%%{init: {'theme': 'dark'}}%%`（顶部或底部） | ✅ 通过 | 置于首行或末行均可被 Mermaid 12.4.1 识别并应用配色 |
| 安全锁防护 | `%%{init: {'securityLevel': 'loose'}}%%` + `<img onerror=...>` | ✅ 成功拦截 | `secure` 数组锁死 `securityLevel` 与 `htmlLabels`，恶意脚本不执行（`window.__xss === false`） |
| 换行与 HTML 标签 | `<br/>`、`<br>`、`<b>Bold</b>` | ⚠️ 部分支持 | `<br/>` 与 `<br>` 可正常拆分为多行 SVG `<tspan>`；因 `htmlLabels: false`，`<b>` 等其他 HTML 标签会按字面文本显示（如 `<b> Bold </b>`） |
| Markdown 富文本标签 | `` A["`**加粗** 与 *斜体*`"] `` | ✅ 通过 | 无需开启 `htmlLabels`，原生 SVG `<tspan>` 即可正确渲染 `font-weight="bold"` 与 `font-style="italic"` |
| 多语言与符号 | 中文长句、Emoji（🚀/✅）、希腊字母、`#quot;` | ✅ 通过 | 等待 `document.fonts.ready` 后测量尺寸，无截断与乱码 |
| 围栏语法识别 | ```` ```mermaid ````、```` ```Mermaid ````、`~~~mermaid` | ✅ 通过 | `MarkdownLiveLayout` 与 `MarkdownBlocks` 均对语言名做 `lowercased()` 处理，反引号与波浪线围栏一致支持 |
| 边数与尺寸上限 | `350` 条边 vs `351` 条边；`55` 节点超宽横向图 | ✅ 符合设计边界 | `350` 条边与 `55` 节点超宽图（自动按比例缩至 `4096 × 37 pt`）均成功渲染；`351` 条边触发 `maxEdges: 350` 安全回退 |

---

## 3. 查看与编辑功能评估

iDraftReed 针对 Mermaid 提供了三层渐进式交互能力，职责划分清晰：

### 3.1 独立图表查看器（`MermaidPanel`）
- **触发方式**：正文图表双击、悬停右上角点击「查看图表」，或右键菜单选择「查看 Mermaid 图表…」。
- **交互完备度**：
  - 窗口初始尺寸根据图表宽高与当前屏幕 `visibleFrame` 自适应计算并默认居中；
  - 支持 `5%–400%` 缩放、`−` / `+` 按钮、「适应窗口」、原生全屏（`⌃⌘F`）及 `Return` 键快速关闭；
  - 鼠标滚轮以指针所在坐标为缩放中心，触控板双指滚动用于平移，按住鼠标左键可抓手拖拽（`MermaidClipView` 保证了图表小于视口时仍可在留白范围内拖动且不会拖出可视区）；
  - 监听宿主文稿窗口 `willCloseNotification`，关闭文稿时自动清理查看窗口。

### 3.2 正文原位源码编辑（内联模式）
- **触发方式**：悬停点击「编辑源码」或右键菜单「编辑 Mermaid 源码」（适用于**所有** 25 种可渲染图表类型）。
- **交互完备度**：
  - 展开后围栏首行继续展示当前矢量图，下方用原生 `NSTextView` 直接编辑 Mermaid 源码，无坐标偏移；
  - 编辑后按 `180 ms` 防抖异步请求新预览图，输入法拼音组合（`hasMarkedText()`）期间自动延后渲染；编辑过程中若出现临时语法错误，保留上一张成功渲染的图表，避免画面闪烁与跳动；
  - 点击右上角「完成」、按 `Esc` 或将光标移出围栏范围时自动收起源码，所有修改直接走文稿原生 `NSUndoManager` 与文件保存链路。

### 3.3 Flowchart 可视化编辑器（`MermaidEditorPanel` + `MermaidFlowchart`）
- **触发方式**：当图块为 `flowchart` 或 `graph` 且通过 `MermaidFlowchart.canVisuallyEdit` 解析时，悬停工具条和右键菜单额外显示「可视化编辑」。
- **已验证通过的能力**：
  - **结构解析与生成**：支持 `TD`/`TB`/`LR`/`BT`/`RL` 五种方向、7 种核心节点形状（矩形、圆角、体育场形、子程序、数据库圆柱、圆形、菱形）、9 种连线样式（含双向 `<-->`、圆头 `o--o`、叉头 `x--x`、虚线、粗线及 `-- text -->` 行内文字边）、分号多语句拆分、嵌套 `subgraph` 及子图独立 `direction`；
  - **画布与检查器联动**：支持画布空白处双击新增节点、节点悬停四向圆点拖拽连线、选中连线拖拽首尾手柄重连、一键反转连线方向、节点跨子图移动、节点／子图 ID 合法性与唯一性实时校验（非法标红提示）；
  - **原位双击浮层编辑**：使用 `400 ms` 时间窗口判定双击（避免 SVG 重绘吞掉原生 `dblclick`），多行标签自动切换为 `<textarea>`，正确处理中文输入法 `compositionstart`/`compositionend`，并在点击「应用」时调用 `flushInlineEditor()` 同步写回尚未失焦的输入；
  - **并发冲突保护**：非模态窗口打开期间若底层文稿中的原代码块被外部或正文编辑修改，点击「应用」时会弹出冲突提示并提供「复制更新后的源码」，防止覆盖丢失。

---

## 4. 发现的问题与限制清单

按影响程度分为 **P1（影响数据保真或核心交付物）**、**P2（语法兼容缺口、交互或本地化缺陷）** 与 **P3（视觉体验细节与已知设计边界）**：

### P1-1：可视化编辑器会将平行四边形与梯形节点静默改写为普通矩形（数据失真）
- **代码位置**：[MermaidFlowchart.swift](../Sources/iDraftReed/MermaidFlowchart.swift)（`Scanner.scanNode`，第 `627–641` 行）
- **原因与实测现象**：
  `shapePairs` 仅匹配了 `[(`、`([`、`[[`、`((`、`[`、`(`、`{`，未识别 Mermaid 标准的平行四边形 `[/text/]`、`[\text\]` 和梯形 `[/text\]`、`[\text/]`。扫描器遇到 `A[/Input/]` 或 `A[/Trap\]` 时，外层 `[`...`]` 被直接当作 `.rect` 矩形匹配，内部斜杠被当作普通文字存入 `label`，且 `hasComplexSyntax` 仍为 `false`。
  用户在可视化编辑器中点击「应用」后：
  - `A[/Input/]` 被改写为 `A["/Input/"]`
  - `A[/Trap\]` 被改写为 `A["/Trap\\"]`
  原有几何形状永久丢失且节点文本多出斜杠。

### P1-2：导出 PDF 与导出 HTML 未渲染 Mermaid 图表
- **代码位置**：[PDFExport.swift](../Sources/iDraftReed/PDFExport.swift)（第 `74–120` 行）、[DocumentExport.swift](../Sources/iDraftReed/DocumentExport.swift)（第 `36–51` 行）
- **原因与实测现象**：
  排版编辑区已能离线生成矢量 PDF 图像，但 `PDFExport.data(...)` 在构建打印富文本时仅投影了 `mathBlock`、行内公式、分隔线和本地图片，未处理 `line.diagram`。因此执行「文件 → 导出 → PDF」时，文稿中的所有 Mermaid 图表均以原始围栏代码输出，与所见即所得排版区不一致；HTML 导出同样只输出纯文本 `<pre><code>`。

### P2-1：带 YAML Frontmatter 或多行 `%%{init}%%` 的流程图无法使用可视化编辑
- **代码位置**：[MermaidFlowchart.swift](../Sources/iDraftReed/MermaidFlowchart.swift)（`parse`，第 `338–346` 行）
- **原因与实测现象**：
  查找 `flowchart` / `graph` 头部时仅跳过空行与 `%%` 开头的单行注释。当流程图顶部包含标准的 YAML Frontmatter（如 `MER-08` 中的 `---\ntitle: ...\n---`）或跨行的 `%%{\n init: ...\n}%%` 指令时，首行非空文本不是 `flowchart`/`graph`，`parse` 直接返回 `nil`，导致「可视化编辑」按钮与右键菜单项被隐藏。

### P2-2：无空格紧凑虚线文字边 `B-. text .->C` 解析失败
- **代码位置**：[MermaidFlowchart.swift](../Sources/iDraftReed/MermaidFlowchart.swift)（`Scanner.scanNode`，第 `612` 行）
- **原因与实测现象**：
  紧凑写法 `A-- yes -->B` 与 `C== force ==>D` 均可正常解析，但 `scanNode` 在扫描节点 ID 遇到连字符 `-` 时，前瞻条件只写了 `matches("-->") || matches("---") || matches("-.->") || matches("-.-") || matches("-- ")`，漏掉了 `matches("-.")`。导致 `B-. maybe .->C` 将 `B-` 吞入节点 ID，剩余 `. maybe .->C` 解析失败并整行退化进 `preservedLines`。

### P2-3：可视化编辑器检查器输入撤销粒度过细，且未绑定 `⌘Z` / `⌘⇧Z` 快捷键
- **代码位置**：[MermaidEditorPanel.swift](../Sources/iDraftReed/MermaidEditorPanel.swift)（第 `170–171`、`904–947` 行）
- **原因与实测现象**：
  1. 在底部属性栏（节点／子图／连线 `Label` 输入框）打字时，`controlTextDidChange` 每变更一个字符都会立即向 `undoStack` 压入一次完整快照并调用 `pushStateToWebView()` 触发 Mermaid 全量重渲染，既无防抖也未按编辑会话合并撤销步；
  2. 工具栏的撤销／重做按钮未设置 `keyEquivalent`，`MermaidEditorPanel` 也未实现 `undo:` / `redo:` 响应方法。当焦点位于画布 `WKWebView` 时按下 `⌘Z`，事件会沿主菜单响应链落到底层 `MarkdownDocument`，意外撤销正文里的历史修改（若恰好改动了原代码块区间，后续点击「应用」还会触发源码变更冲突警告）。

### P2-4：简体中文界面下可视化编辑器的 4 处 `Delete` 未本地化
- **代码位置**：[MermaidEditorPanel.swift](../Sources/iDraftReed/MermaidEditorPanel.swift)（第 `169`、`247`、`290`、`327` 行）、[zh-Hans.lproj/Localizable.strings](../Resources/zh-Hans.lproj/Localizable.strings)
- **原因与实测现象**：
  代码调用了 `L10n.text("Delete")`，但 `Resources/zh-Hans.lproj/Localizable.strings` 中仅定义了 `"Delete Row"`、`"Delete Table"` 等复合词条，缺少独立的 `"Delete" = "删除";`，导致中文界面下工具栏删除提示及子图、节点、连线三处检查器按钮均显示英文 `Delete`。

### P3：视觉细节与已知设计边界
1. **深色模式视觉对比度**：
   - 正文渲染器 `renderer.html` 固定使用 `background: white` 与浅色 `base` 主题，在深色主题下文字清晰可读，但表现为白底卡片；
   - 可视化编辑器 `editor.css` 在系统深色模式下将画布背景切换为深色 `#1e2126`，但 `editor.js` 仍沿用浅色主题的连线色 `#446289` 与标题文字色 `#172c49`，导致连线、箭头与子图标题在深色画布上对比度偏低。
2. **可视化编辑器放大后左上溢出区域滚动受限**：
   - `editor.css` 中 `#viewport` 采用 `display: flex; align-items: center; justify-content: center; overflow: auto`，且缩放通过 `#stage { transform: scale(...) }`（`transform-origin: center center`）实现。对于超宽／超高流程图或放大至 `200%–300%` 时，Flex 居中叠加 `transform` 会使左上侧溢出部分进入负坐标区，滚动条无法滚到最左或最上边缘。
3. **高级 Flowchart 语法与编辑范围边界**：
   - 六边形 `{{...}}`、双圆 `(((...)))`、旗帜形 `>...]`、v11/v12 新语法 `A@{ shape: ... }`、多节点并列 `A & B --> C`、内联类 `A:::cls`、加长连线 `---->` / `===>`、带点号节点 ID `app.api` 会退化存入 `preservedLines` 原样保留（不在画布上作为独立可编辑元素，且应用修改后连同注释统一排在代码块底部）；
   - 可视化编辑器的「源码」折叠区为只读预览（`sourceTextView.isEditable = false`），如需手写修改源码需回到正文使用「编辑源码」；
   - 可视化检查器暂不支持修改子图内部的 `direction`、调整子图父子嵌套层级，或通过拖拽新建自环边（`A --> A`）。

---

## 5. 修复与改进建议优先级

1. **优先修复（P1）**：
   - 在 `MermaidFlowchart.swift` 的 `NodeShape` 中补齐平行四边形（`[/.../]`、`[\...\]`）、梯形（`[/...\]`、`[\.../]`）、六边形（`{{...}}`）与双圆（`(((...)))`），至少在 `scanNode` 中优先识别 `[/`、`[\` 形态，避免误判为普通矩形造成静默改写；
   - 在 `PDFExport.swift` 中复用 `MermaidPreview`（或在导出前同步预渲染文稿内的 Mermaid 围栏为矢量 `NSPDFImageRep` 附件），使导出 PDF 与编辑器排版保持一致。
2. **体验完善（P2）**：
   - 在 `Resources/zh-Hans.lproj/Localizable.strings` 中补充 `"Delete" = "删除";`；
   - 在 `MermaidFlowchart.parse` 开头支持识别并保留顶部的 `--- ... ---` YAML Frontmatter 块与多行 `%%{ ... }%%` 指令（单独存为 `headerLines` 原位写回顶部），并在 `scanNode` 第 `612` 行补充 `matches("-.")`；
   - 在 `MermaidEditorPanel` 中为文本输入框增加 `150–250 ms` 渲染防抖、在 `controlTextDidBeginEditing`/`EndEditing` 级别合并撤销记录，并为面板拦截 `⌘Z` / `⌘⇧Z` 指向面板自身的 `undoClicked` / `redoClicked`。
3. **视觉打磨（P3）**：
   - 在 `editor.js` 中根据 `window.matchMedia('(prefers-color-scheme: dark)')` 动态调整 `lineColor` 与文字配色，并将 `#viewport` 的居中方式由 `align-items/justify-content: center` 改为 `margin: auto` + 实际尺寸包裹层，消除放大后的左上滚动盲区。
