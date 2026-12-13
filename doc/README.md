# iDraftReed 文档

[English README](../README.md) · [中文简介与安装](../README.zh-CN.md)

第一次试用请从[基础样本](markdown-tests/markdown-samples.md)开始。它包含表格、代码、图片、Mermaid 和公式。需要做编辑测试时先复制样本，以便对照保存前后的文件。

## 设计与开发

| 要了解的内容 | 文档 |
| --- | --- |
| 产品范围、文件保真、交互和资源预算 | [产品需求](requirements.md) |
| AppKit、TextKit 2 与文稿数据流 | [开发设计](development-design.md) |
| 开发阶段和验收清单 | [开发路线与验证](development-roadmap.md) |
| 窗口布局、侧栏和视觉设计 | [主窗口设计](design/editor-window-design.md) |

## 实现说明

- [文稿编辑器](implementation/document-editor.md)涵盖文件打开、保存、原生编辑和右键菜单。
- [即时排版](implementation/live-markdown.md)说明源码坐标、TextKit 2 段落投影和大纲如何配合。
- [重绘机制](implementation/redraw-mechanism.md)说明视口更新、折行表格行和绘制缓存。
- [共享文稿窗口](implementation/shared-workspace.md)记录标签切换、输入法组合和会话恢复的验证方法。
- [文件入口与上下文菜单](implementation/open-and-context.md)涵盖命令行、拖放、目录和链接。
- [设置](implementation/settings.md)涵盖编辑器偏好、主题、语法开关和导出。

## 本地验证

在仓库根目录运行。以下命令均不会更新 `/Applications`。

| 验证内容 | 命令或入口 |
| --- | --- |
| 与 [GitHub CI](../.github/workflows/ci.yml) 一致的 Release 打包、资源校验、签名和离线回归 | `make check` |
| 仅运行样本读写、Markdown 排版、表格和目录缓存检查 | `Scripts/verify-markdown` |
| 窗口、标签、编辑与重启恢复 | `Scripts/verify-workspace features restore` |
| 表格往返滚动、边框与快速输入 | `Scripts/verify-workspace table-scroll-rows table-borders rapid-input` |
| CommonMark 与 GFM 官方样例、编辑与撤销 | [完整规范对照及已知差异](markdown-tests/standard-conformance.md) |
| 手工核对图片、公式、图表及编辑行为 | [Markdown 样本与用例](markdown-tests/README.md) |
| 目录切换、单文稿加载、连续滚动与滑块拖动 | [性能测试说明和历史数据](performance/README.md) |
| 本轮功能、回归与实测结果汇总 | [2026-12-13 测试报告](test-report-2026-12-13.md) |

`verify-workspace` 会启动临时应用，需要已解锁的 macOS 桌面。请在一次调用中依次传入 `features restore`，让第二次启动读取第一次的会话。真实拼音候选、VoiceOver 和性能峰值仍需单独验证。

## 历史资料

[代码审查记录](archive/code-implementation-review.md)和 [Typora 功能对照](archive/typora-feature-inventory.md)保留了当时的版本、问题和设计取舍。早期记录中的 iTypora 是项目旧名。性能报告中的实验方案和需求文档中的预算不代表当前构建的实测结果。
