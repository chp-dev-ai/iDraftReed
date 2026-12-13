# 文稿编辑器实现计划

本轮交付 macOS AppKit 应用、Markdown 文稿的打开与保存、源码编辑及正文右键菜单。对应 [产品需求](../requirements.md#右键菜单验收) 和 [开发设计](../development-design.md#打开编辑与存储) 中的文稿与编辑阶段。

## 工程与边界

当前机器使用 Command Line Tools。用 Swift Package Manager 构建 Swift 可执行目标，通过 Makefile 打包原生 `.app`。部署目标为 macOS 14，使用系统框架，正文菜单无需 Markdown 解析依赖。系统通过 `Info.plist` 将 Markdown 文稿类型交给 `MarkdownDocument`。

## 执行步骤

- [x] 建立 `Package.swift`、`Makefile`、应用属性列表和 AppKit 入口。用 `make run` 构建、安装并启动应用包。
- [x] 实现 `MarkdownDocument` 和 `MarkdownFile`，通过 `NSDocument` 打开并安全保存。用编码样例验证 UTF-8、BOM、CRLF、混合换行和无效输入。
- [x] 用 TextKit 2 的 `NSTextView` 提供纯文本编辑和系统查找栏，使用文稿撤销管理器。
- [x] 实现 `MarkdownTextView` 的正文菜单与 `MarkdownEdit` 的源码变更。验证选区保留、无选区时剪切及复制置灰、右键格式命令、撤销重做及空行块插入命令的启用状态。
- [x] 添加浅色应用图标并打入 `.app`。使用 `swift Scripts/generate-app-icon.swift Resources/AppIcon.icns` 可重新生成图标。
- [x] 用 macOS 界面打开含 BOM 和 CRLF 的临时文稿，右键加粗中文及 emoji，撤销与重做，保存并重开核对正文。系统查找栏可通过 ⌘F 打开。

后续阶段接入预览、大纲、链接与块级语义菜单。外部编辑竞争、未命名草稿恢复和发布验证按开发路线单独验收。
