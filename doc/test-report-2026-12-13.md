# iDraftReed 测试报告

2026-12-13 · 基线提交：`008031e` · [返回文档索引](README.md) · [配套性能测试报告](performance/2026-12-13-performance-report.md)

## 1. 测试范围与环境

| 项目 | 数值 |
| --- | --- |
| 操作系统 | macOS `27.2.1`（`Darwin arm64`） |
| 硬件 | Apple M5 · 24 GiB 内存 |
| 构建产物 | `.build/iDraftReed.app` / `/Applications/iDraftReed.app`（Release，`12 MiB`） |
| 校验命令 | `make check`、`make app`、`Scripts/verify-markdown`、`Scripts/verify-mermaid`、`Scripts/verify-workspace benchmark`、`Scripts/verify-workspace single-document-cpu` |

## 2. 自动化回归测试汇总

| 类别 | 检查项 | 命令 / 入口 | 结果 | 耗时 / 备注 |
| --- | --- | --- | --- | --- |
| 构建与签名 | Release 构建、资源 diff、`codesign --verify --deep --strict` | `make check` | ✅ 通过 | 零错误；`en.lproj` / `zh-Hans.lproj` / `Mermaid` / `Emoji` / `Math` 一致 |
| 配置与本地化 | `Info.plist`、中英文 `Localizable.strings` 语法 | `plutil -lint` | ✅ 通过 | 全部 `OK` |
| 样本往返与布局 | `markdown-samples.md`、`advanced-samples.md`、`mermaid-complex.md`、`unclosed-fence.md`、`workspace/utf8-bom-crlf.md`、`workspace/mixed-newlines.md` | `Scripts/verify-markdown` | ✅ 通过 | 6/6 `PASS` |
| 核心应用规则 | `APP-TABLE-WIDTH`、`APP-TABLE-LINKS`、`APP-INSERT-BLOCKS`、`APP-TABLE-ADJACENT-PROSE`、`APP-CODE-LANGUAGE`、`APP-LIST-EMPHASIS`、`APP-SPARSE-INVALIDATION`、`APP-DIRECTORY-CACHE` | `Scripts/verify-markdown` | ✅ 通过 | 8/8 `PASS`，总耗时 `26.82 s` |
| Mermaid Flowchart 解析 | 嵌套 `subgraph`、`direction` 归属、9 种连线样式、节点/子图重命名与 CRUD、非 flowchart 拒绝 | `Scripts/verify-mermaid` | ✅ 通过 | `0.60 s` |
| 真实文档 Mermaid 校验 | `frontline-issue-closure/architecture.md`（2 嵌套子图、18 节点、21 连线、圆柱形数据库节点） | 独立 Swift 校验脚本 | ✅ 通过 | `Preserved: 0`，往返解析一致 |
| 多标签基准 | 30 份临时 Markdown、冷/热切换、最小化空闲 | `Scripts/verify-workspace benchmark` | ✅ 通过 | 最小化 CPU `0.127%`；热切换 `p95=20.76 ms` |
| 单文稿 CPU 50 ms 峰值 | 加载、持续滚动、快拖、细拖 | `Scripts/verify-workspace single-document-cpu` | ⚠️ 未达预算 | `load 98.33%`、`scroll 36.27%`、`fast 28.70%`、`fine 17.00%`（预算 `≤ 5%`）；滚动 `over16ms=0` |

## 3. 本轮重点功能修复与验证

### 3.1 Mermaid 可视化 Flowchart 编辑
- **架构**：按需打开独立 `MermaidEditorPanel`（复用离线 `mermaid.min.js`，关闭即销毁 `WKWebView` 并通过 `WeakScriptMessageHandler` 防循环引用）。
- **已验证能力**：
  - 嵌套 `subgraph` 解析与递归序列化，`direction` 保留在所属子图内不泄漏到根级。
  - 9 种连线样式（`-->`、`<-->`、`-.->`、`-.-`、`==>`、`===`、`---`、`o--o`、`x--x`）与圆柱形数据库节点 `[(...)]`。
  - 节点/子图 ID 校验重命名、子图增删与节点移入/移出子图。
  - 原位双击编辑（时间窗口检测避免 SVG 重绘吞掉 `dblclick`）、多行 `<textarea>`、`flushInlineEditor()` 应用前同步提交、`pointercancel`/`blur` 拖拽清理。
  - 源码预览区独立 `10pt` 可拖拽高度调整条，并在窗口缩小时动态限幅。
  - 非模态编辑冲突检测：原代码块变动时弹出警告并提供「复制更新后的源码」。
  - `MermaidPreview` 缓存改为真 LRU，超时不再永久写入黑名单。

### 3.2 表格编辑、复制粘贴与对齐
- **已验证修复**：
  - 换行表格单元格支持拖拽选区与高亮绘制，右键复制保留当前选区；复制可见文本时剥离隐藏 Markdown 语法（默认非 Markdown 源码格式）。
  - `←` / `→` 与 `Shift + ← / →` 复用 `hiddenRanges` 跳过隐藏标记；`Option + 单击` 可在链接文字上直接落光标。
  - 跨单元格同行删除保留 `|` 分隔符。
  - 换行表格链接点击补齐 Y 轴缩放；双击弹窗升级为 `460×110` 多行 `NSTextView` 并支持 `<br>` ↔ 换行往返。
  - 表格工具栏移除硬编码菜单下标，并在表头滚出视口时避让当前焦点单元格。
  - 非换行表头焦点框合并 `tableDivider` 高度；换行表格附件使用零行距/零段距样式，数据行上边对齐上一可见行底边。

### 3.3 剪贴板与文件拖入
- **已验证修复**：
  - 拖入非图片、非 Markdown/目录的外置文件插入 `[文件名](file:///...)` 超链接（支持多文件按行插入与一步撤销）。
  - Excel 粘贴优先解析为标准 GFM 表格而非图片；Word 15 真实剪贴板 HTML 实测跳过 TSV 误判，正确保留 `rowspan`/`colspan` 对齐与列补齐。
  - `readRichHTML` 原始上限放宽至 `2 MiB`（先去注释并提取 `<body>` 再应用 `512 KiB` 正文限制）。
  - 粘贴表格及表尾结构编辑自动补 `\n\n`，确保表格下方可继续点击和输入。

### 3.4 侧栏导航与内存加固
- **已验证修复**：
  - `DirectorySearch` 规范化相对路径（`standardizedFileURL.resolvingSymlinksInPath()`）并支持同行多命中。
  - `DocumentSidebar` 大纲/文档列表/搜索结果统一复用行视图（`makeView(withIdentifier:owner:)`）。
  - `MarkdownTextView.observeUndoManager` 注册前去重；`MermaidEditorPanel`/`MermaidPanel` 关闭时置空回调闭包；清理未使用的 `lastTableSelectionRects` 防止高亮残留。

## 4. 已知问题与待人工验收项

| 编号 | 说明 | 状态 |
| --- | --- | --- |
| P-01 | `single-document-cpu` 四个阶段 50 ms 峰值 CPU 高于 5% 预算（详情见[性能测试报告](performance/2026-12-13-performance-report.md)） | 待优化 |
| M-01 | 真实中文拼音输入法在 Mermaid 原位编辑框与换行表格单元格内的候选确认 | 待人工确认 |
| M-02 | VoiceOver 辅助功能标签与键盘导航遍历 | 待人工确认 |
| M-03 | Instruments Leaks / Allocations 长时间反复开关标签页与可视化编辑窗口压测 | 待人工确认 |
