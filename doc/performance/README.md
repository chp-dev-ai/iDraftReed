# 性能测试与数据

[返回文档索引](../README.md) · [测量口径与验收预算](../requirements.md#资源占用与响应预算) · [完整验证清单](../development-roadmap.md)

## 运行测试

从仓库根目录运行 [Scripts/verify-workspace](../../Scripts/verify-workspace)。脚本用 `swiftc -O` 构建临时应用，使用独立偏好和测试目录，退出时清理。请保持桌面解锁、窗口可见，并在测试期间避免移动窗口或操作滑块。

默认生成一组临时目录文稿和一份含 Mermaid、表格的长文，用于在新环境检查测试流程。历史测试用的外部文稿没有随仓库分发。要对比两个版本，请在两次运行中指定同一份本地样本，并保持设备、屏幕倍率和视口一致。

```sh
# 使用仓库样本生成的临时语料检查标签切换
Scripts/verify-workspace benchmark

# 使用自己的测试副本。先把下面两个路径改为实际路径
export WORKSPACE_VERIFY_CORPUS="$HOME/Documents/markdown-corpus"
export WORKSPACE_VERIFY_SCROLL_FILE="$WORKSPACE_VERIFY_CORPUS/long-mermaid.md"

Scripts/verify-workspace directory
Scripts/verify-workspace single-document-cpu
Scripts/verify-workspace repeat-drag
```

| 模式 | 关注项 |
| --- | --- |
| `benchmark`、`directory` | 在至少 30 份 `.md` 文稿中抽样，检查标签切换、目录打开和侧栏状态。 |
| `single-document-cpu` | 文稿加载、持续滚动、快拖与细拖，包含首屏图表渲染。 |
| `single-document-scroll-cpu` | 等待 Mermaid 渲染后测量滚动和滑块操作。 |
| `repeat-drag` | 在右上角的同一窗口内从文首拖至 80%，回顶后再拖一次，分开记录两遍结果。 |

单文稿测试应使用足够长且图表能正常渲染的文稿。[复杂 Mermaid 用例](../markdown-tests/mermaid-complex.md)含故意写错的图块，适合测试错误恢复。运行性能验收时请选用没有错误图块的文稿。

主进程所有线程的 CPU 时间按单核满载为 100% 计算。每个场景、每一轮的每个 50 ms 窗口都应 **≤ 5%**。任一窗口超限即未通过，脚本会以非零状态退出。比较多种方案时可分别调用命令，保留各次原始输出。GitHub CI 不测这个指标。

## 历史记录

- [2026-12-13 Release 性能测试报告](2026-12-13-performance-report.md)记录 Apple M5 上的安装包体积、30 标签基准、`single-document-cpu` 50 ms 峰值与自动化脚本耗时。
- [多标签性能分析](tab-performance-analysis.md)记录原生标签、文稿切换和内存占用的早期对照。
- [性能深度分析](deep-performance-analysis.md)记录共享窗口、解析、正文和表格绘制、视口及图层实验。文中保留了未达标和出现退化的结果。
- [原始 CSV 数据](data/)按实验命名。优先查看相应报告中的数据链接和列定义。文件名中的 `runs` 通常表示整遍汇总，`windows` 表示采样窗口，`diagnostics` 表示带额外探针的记录。
- [重绘机制](../implementation/redraw-mechanism.md)描述主线如何处理正文和表格。部分图层与字形实验只在探针中启用。
