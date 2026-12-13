# iDraftReed Release 性能测试报告

2026-12-13 · 基线提交：`008031e` · [返回性能测试与数据](README.md) · [验收预算](../requirements.md#资源占用与响应预算)

## 测试环境

| 项目 | 数值 |
| --- | --- |
| 设备与架构 | Apple M5 · `Darwin arm64` |
| 系统版本 | macOS `27.2.1` |
| 物理内存 | 24 GiB (`25769803776` bytes) |
| 视口与缩放 | `819.0 × 628.0`（benchmark）/ `819.0 × 674.0`（scroll，2x Retina） |
| 窗口尺寸 | `1060.0 × 740.0` |
| 构建模式 | Release（`Scripts/verify-workspace` 自动以 `swiftc -O` 构建临时应用） |

## 1. 应用包体积

实测 `/Applications/iDraftReed.app` 总体积为 **12 MiB**：

| 路径 | 体积 | 说明 |
| --- | --- | --- |
| `Contents/MacOS/iDraftReed` | 3.5 MiB | 主可执行文件（arm64 Release） |
| `Contents/Resources/Mermaid` | 5.5 MiB | 离线 Mermaid 12.4.1 与可视化编辑资源 |
| `Contents/Resources/Math` | 1.7 MiB | 离线 MathJax SVG 公式资源 |
| `Contents/Resources/AppIcon.icns` | 896 KiB | 应用图标 |
| `Contents/Resources/Emoji` | 48 KiB | Emoji 简码索引 |
| `Contents/Resources/en.lproj` / `zh-Hans.lproj` | 各 20 KiB | 中英文本地化资源 |

## 2. 多标签与空闲基准（`benchmark`）

命令：`Scripts/verify-workspace benchmark`（退出码 `0`）。默认生成 **30 份**临时 Markdown 文稿（总计 `46,098` bytes），在单窗口打开 30 个标签页。

| 阶段 | 核心指标 | 结果 |
| --- | --- | --- |
| 打开 30 个标签 | `openCPU` | `2.056 s` |
| 可见空闲 | `settledMiB` / `averageCPU` | `48.59 MiB` / `3.499%` |
| 最小化空闲 | `settledMiB` / `averageCPU` | `43.45 MiB` / `0.127%` |
| 冷切换（Cold） | `p50` / `p95` / `cpuSeconds` / `endingMiB` | `21.45 ms` / `22.71 ms` / `0.992 s` / `111.86 MiB` |
| 热切换（Warm） | `p50` / `p95` / `cpuSeconds` / `endingMiB` | `19.25 ms` / `20.76 ms` / `0.580 s` / `56.42 MiB` |

**观察**：
- 最小化后空闲 CPU 降至 **`0.127%`**，内存稳定在 `43.45 MiB`。
- 热切换 `p95` 为 **`20.76 ms`**，较冷切换结束后内存从 `111.86 MiB` 回落至 `56.42 MiB`，说明编辑界面回收机制正常生效。

## 3. 单文稿 CPU 50 ms 峰值测试（`single-document-cpu`）

命令：`Scripts/verify-workspace single-document-cpu`（退出码 `1`，**未通过 5% 峰值预算**）。默认生成带 Mermaid 图表与表格的长文（高度 `15565.5 pt` / `22417.0 pt`，`scale=2.0`）。

| 阶段 | 平均 CPU | 50 ms 峰值 CPU | 峰值窗口 (ms) | 5% 预算判定 | 其他关键指标 |
| --- | --- | --- | --- | --- | --- |
| 加载 (`load`, 1 图) | `18.26%` | **`98.33%`** | `304..354` | 未通过 | `wall=1.851 s` |
| 持续滚动 (`scroll`) | `20.74%` | **`36.27%`** | `4951..5001` | 未通过 | `frameCount=480`, `wall=7.986 s`, `p50=2.94 ms`, `p95=5.06 ms`, `over16ms=0`, `gapOver20ms=1`, `beforeMiB=42.19`, `peakMiB=43.69` |
| 滑块快拖 (`fast`) | `16.00%` | **`28.70%`** | `200..250` | 未通过 | `updates=95`, `maxFraction=0.8000`, `endFraction=0.3500`, `p95DrawMs=5.63 ms`, `ticks=240` |
| 滑块细拖 (`fine`) | `9.13%` | **`17.00%`** | `0..50` | 未通过 | `updates=70`, `maxFraction=0.0351`, `endFraction=0.0156`, `p95DrawMs=2.30 ms`, `ticks=120` |

**滚动分段平均 CPU**：
- `segment 1`: `17.05%`
- `segment 2`: `22.07%`
- `segment 3`: `21.93%`
- `segment 4`: `21.89%`

**观察与分析**：
- 渲染帧率与内存表现良好：480 帧滚动中 **`over16ms = 0`**（`p50=2.94 ms`，`p95=5.06 ms`），滚动内存仅增长 **`+1.50 MiB`**（`42.19 → 43.69 MiB`）。
- 4 个阶段的 **50 ms 峰值 CPU 仍全部高于 5% 预算**：
  - `load` 峰值 `98.33%` 发生在 `304..354 ms`，与首屏 Mermaid/WebKit 渲染初始化叠加相关。
  - `scroll` / `fast` / `fine` 的持续 CPU 主要在 `9%–22%` 区间（按单核满载 100% 口径），远低于卡顿阈值（`over16ms=0`），但距离 5% 的极低 CPU 预算仍有明显差距。

## 4. 自动化校验脚本耗时

| 命令 | 退出码 | 墙钟耗时 (`real`) | 说明 |
| --- | --- | --- | --- |
| `Scripts/verify-markdown` | `0` | `26.82 s` | 包含编译临时验证器与 14 项 Markdown/表格/缓存用例 |
| `Scripts/verify-mermaid` | `0` | `0.60 s` | 包含 `MermaidFlowchart` 解析、嵌套子图、9 种连线与往返测试 |

## 5. 后续优化建议

1. **降低滚动 CPU 基线**：结合 [性能深度分析](deep-performance-analysis.md) 中的诊断方法，使用 Instruments Time Profiler 定位 `scroll` / `fast` 拖动阶段主线程与渲染层热点（TextKit 2 片段布局、表格附件绘制、背景重绘）。
2. **平滑加载峰值**：评估将首次 Mermaid 渲染延后到首屏文本稳定绘制之后，避免 `load` 阶段 300 ms 附近出现接近单核满载的尖峰。
3. **补全复测基线**：如需跨版本回归对比，固定一份含正常 Mermaid 与大表格的本地长文路径（`WORKSPACE_VERIFY_SCROLL_FILE`），并在同一设备和视口下重跑 `single-document-scroll-cpu` 与 `repeat-drag`。
