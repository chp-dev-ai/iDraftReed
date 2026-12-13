# iDraftReed 协作说明

iDraftReed 是使用 Swift + AppKit 的轻量 macOS Markdown 文稿编辑器。运行 `make app` 构建并更新 `/Applications/iDraftReed.app`。运行 `make run` 构建、更新并打开已安装的应用。只生成 `.build/iDraftReed.app` 时使用 `make package`。

- 修改功能、交互、语法范围或性能目标前，读取 [产品需求设计](doc/requirements.md)。
- 修改工程、文稿存储、编辑器、解析、预览或资源加载前，读取 [开发设计](doc/development-design.md)。
- 安排实现顺序或执行验收时，读取 [开发路线与验证](doc/development-roadmap.md)。

以 Markdown 源码作为文稿的持久数据，样式和大纲从源码派生。优先使用 AppKit 的文稿、输入和菜单机制。变更文稿行为时，同步检查 UTF-8 往返、输入法组合、撤销和存储。资源占用以 Release 实测为准。
