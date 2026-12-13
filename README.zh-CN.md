<p align="center">
  <img src="doc/design/app-icon.png" width="96" height="96" alt="">
</p>

# iDraftReed

[English](README.md) · **简体中文**

一款用 Swift、AppKit 和 TextKit 2 构建的 macOS 原生 Markdown 编辑器。可以直接编辑排版后的正文，随时在原处切换到 Markdown 源码。保存的是普通 UTF-8 文件，可以用其他编辑器继续写。

![iDraftReed 中文界面，左侧是文稿大纲，正文包含可编辑表格和 Mermaid 路线图](doc/design/editor-zh.png)

## 主要功能

- **边写边排版**。直接编辑标题、列表、链接、代码块和表格。按 Tab 移到下一格，在表格末格按 Tab 可新增一行。
- **浏览文稿目录**。用标签页打开多份文稿，通过大纲跳转到标题，在文件树中浏览目录，按文件名或正文搜索 Markdown 文件。
- **离线查看图表和公式**。应用内置 Mermaid 和 MathJax。可以放大查看图表，也可以在文稿内展开并编辑图表源码。
- **保留文件格式**。保留 UTF-8 BOM 和 LF 或 CRLF 换行。混用两种换行的文稿在未编辑时保持原始字节，首次编辑并保存后统一为文中第一处换行的格式。
- **导出副本**。从「文件 → 导出」生成 PDF、HTML 或 Markdown 副本。界面支持简体中文和英文。

## 构建与运行

应用的部署目标为 **macOS 14 及以上**。请安装较新版本的 Xcode 或 Command Line Tools，确保终端可使用 Swift 和 Make。项目使用 Swift tools 5.10，无外部 Swift 包依赖。

在仓库根目录运行以下命令，可以直接用 Release 构建打开内置样本，无需安装到应用程序目录。

```sh
make package
open -a "$PWD/.build/iDraftReed.app" "$PWD/doc/markdown-tests/markdown-samples.md"
```

| 命令 | 用途 |
| --- | --- |
| `make package` | 构建并在本机签名，生成 `.build/iDraftReed.app`。 |
| `make app` | 构建并安装或更新 `/Applications/iDraftReed.app`。 |
| `make run` | 安装并打开应用程序目录中的版本。 |
| `make check` | 打包应用，校验资源与签名，执行离线回归测试。 |

在终端运行 `./Scripts/idraftreed doc/markdown-tests` 可以打开样本目录。脚本优先使用 `/Applications` 中的版本，未安装时使用本地构建。

## 常用快捷键

| 操作 | 快捷键 |
| --- | --- |
| 切换排版与源码模式 | ⌥⌘S |
| 显示或隐藏侧栏 | ⇧⌘0 |
| 显示大纲、文档列表或文件树 | ⇧⌘1 / ⇧⌘2 / ⇧⌘3 |
| 在当前目录搜索 | ⇧⌘F |
| 新建标签页 | ⌘T |

## 开发与验证

推送到 `main`、提交拉取请求或手动触发时，[GitHub Actions](.github/workflows/ci.yml) 会在 macOS 上执行 `make check`。成功后可在七天内下载测试包 ZIP 和 SHA-256 校验文件。测试包使用临时签名，未经 Apple 公证。

[文档索引](doc/README.md) 汇总了设计说明、验证方法和性能记录。[完整 CommonMark 与 GFM 对照](doc/markdown-tests/standard-conformance.md)及[交互式性能测试](doc/performance/README.md)在本机单独执行。

随附组件的许可与声明见 [Mermaid](Resources/Mermaid/LICENSE)、[Mermaid 第三方声明](Resources/Mermaid/THIRD_PARTY_NOTICES)、[MathJax](Resources/Math/MathJax-LICENSE)、[mhchemparser](Resources/Math/mhchemparser-LICENSE) 和 [Emoji 数据](Resources/Emoji/LICENSE)。
