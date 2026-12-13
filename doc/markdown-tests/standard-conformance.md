# Markdown 官方规范回归

第 1 版 · 2026-12-07

CommonMark 0.31.2 发布了 652 条 JSON 示例。每条有编号、Markdown 输入和预期 HTML。GitHub Flavored Markdown 0.29-gfm 的规范页面给出了 677 条编号示例，其中包括表格、任务列表、删除线、扩展自动链接和受限 HTML。GitHub 的 `cmark-gfm` 仓库还提供单独的扩展测试集。本次 GFM 输入取自规范页面，两套规范有重叠示例。 [CommonMark 规范](https://spec.commonmark.org/0.31.2/) · [官方 JSON](https://spec.commonmark.org/0.31.2/spec.json) · [GFM 规范](https://github.github.com/gfm/) · [cmark-gfm 扩展测试](https://github.com/github/cmark-gfm/blob/0.29.0.gfm.13/test/extensions.txt)

## 覆盖与通过条件

| 用例 | 需求 | 操作与预期 |
| --- | --- | --- |
| STD-01 源码保真 | R-03 | 把每个官方示例作为单独 UTF-8 文稿传给 `MarkdownDocument.read`，不做编辑，调用文稿编码。每个输出与输入逐字节一致。 |
| STD-02 CommonMark 核心排版 | R-04、R-06 | 逐条运行下表的 CommonMark 示例。对照官方 HTML 的语义，检查原生段落角色、显示字符、行内样式意图、链接和图片目标。 |
| STD-03 GFM 扩展排版 | R-04、R-06 | 逐条运行下表的 GFM 示例。检查行列、对齐、块边界、字面管道、任务状态、删除线及链接范围和目标。 |
| STD-04 表格编辑往返 | R-02、R-03、R-04 | 用官方 [GFM #198](https://github.github.com/gfm/#example-198) 打开 AppKit 文稿。在编辑区将首个正文单元格的 `baz` 改为 `edited`。确认仍识别为表格，检查撤销、重做、安全存储与重新读取，最终文件应只改动该词。 |
| STD-05 分隔线宽度 | R-04 | 用官方 [CommonMark #43](https://spec.commonmark.org/0.31.2/#example-43) 在 420 点及 660 点宽视口渲染三条分隔线。再在 420 点视口下加入宽表格。每种情况下位图都应有三条横跨正文且保留两侧留白的细线，Markdown 源码保持原样。 |
| APP-REFLOW 编辑宽度 | R-04 | 在同一文稿中使用长段落与宽表格。调整窗口宽度、开关大纲侧栏、切换源码与排版。开启自动折行时正文和表格均应适配当前视口，长单元格在列内折行，保存数据逐字节一致。 |

STD-01 需要 1,329 条输入全部通过。STD-02 与 STD-03 的所有选例均符合各自断言时，才判定本轮排版回归通过。STD-04 每一步都必须通过，STD-05 的三个布局场景都必须通过。源码字节变化优先于显示缺陷处理。若排版不符但源码仍完整，记录规范编号和实际显示，按表格边界、块边界、标记残留等症状复测。需求依据见 [需求设计](../requirements.md)。

预期 HTML 用于确定可观察的语义。测试直接调用 iTypora 的原生渲染组件和文稿类型，并线下绘制位图测量分隔线。表格边框、外部链接实际打开、输入法、VoiceOver 与耗时由[应用回归](README.md)及[开发路线](../development-roadmap.md)覆盖。Mermaid 走[独立测试](mermaid-complex.md)。

## 标准用例明细

示例编号使用各自规范页面中的 `#example-N`。下面每组的输入保持独立，避免未闭合围栏或引用定义影响后一例。

| 范围 | 官方编号 | 验收点 |
| --- | --- | --- |
| CommonMark 转义、实体和分隔线 | 14、25、43 | 转义后保留文本含义，实体解码，三个分隔线成为三个独立块。 |
| CommonMark 标题与容器 | 62、63、80、228、301 | 标题 1 至 6 级均可识别，第七个井号按正文；Setext 标题和引用内标题保留结构；列表有三项。 |
| CommonMark 代码与换行 | 107、119、124、127、328、634 | 缩进代码消耗四个前导空格；围栏内的尖括号、短围栏保持字面；未闭合围栏持续到文末；行内代码与硬换行移除语法标记。 |
| CommonMark 行内内容 | 192、350、482、572、594 | 引用定义隐藏，链接目标保留；强调无星号；图片解析到预期目标，缺少资源时按 R-06 显示替代文字；尖括号链接显示其标签。 |
| GFM 表格 | 198–205 | 两列基础表格、列对齐、转义管道、引用与空行边界、列数不匹配回退、缺列补空、超列忽略和只有表头。 |
| GFM 任务、删除线、自动链接 | 279、491、624、630 | 两种复选状态均正确；单和双波浪线均有删除线；句末点号在链接范围外；邮箱形成 `mailto:` 目标。 |

## 复现

从项目根目录用 zsh 执行。完整套件需要可见的 macOS 桌面，会打开编辑器窗口。只运行 CI 所用的离线检查可执行 `Scripts/verify-markdown`。Swift 编译器与 macOS AppKit 必须可用。下载用于测试的官方快照并核对本轮摘要，测试文件、工具和日志写入 `.build`。退出码 1 表示有断言失败，可在日志中查看示例编号和可见段落。

```zsh
set -e
set -o pipefail
test_dir=.build/markdown-standard
mkdir -p "$test_dir"
curl -fsSL https://spec.commonmark.org/0.31.2/spec.json -o "$test_dir/commonmark.json"
curl -fsSL https://github.github.com/gfm/ -o "$test_dir/gfm.html"
shasum -a 256 -c <<'SHA256'
d431b29d97b6f73e69d547109cf5081578fac931e72afe95639ebe766c1b2a20  .build/markdown-standard/commonmark.json
b153d814fdfc8624bb6da7449162c1cd707a637f7d1c1b636eb44b9cf63fa220  .build/markdown-standard/gfm.html
SHA256
Scripts/verify-markdown "$test_dir/commonmark.json" "$test_dir/gfm.html" | tee "$test_dir/result.txt"
```

可单独手工复查 STD-04。在 `.build` 中建一个文稿，把 GFM #198 的 Markdown 输入完整复制进去，用 iDraftReed 打开，在排版模式编辑目标单元格。依次执行撤销、重做、保存、关闭和重新打开，再切换源码模式核对只改动了该词。

## 2026-12-13 发布准备复测

在 macOS 27.2.1、Apple Silicon 和 Swift 6.4.2 上用优化构建执行上述完整套件。CommonMark 652 条和 GFM 677 条的源码读写均逐字节一致。GFM 排版检查通过 12/12，表格悬停、编辑、撤销与重开通过。CommonMark 排版检查通过 15/19，仍有下方记录的 #14、#107、#228 和 #634 四项显示差异，完整套件返回非零状态。

`make check` 在本地和 CI 运行相同的离线用例。它使用仓库样本检查文件保真和排版，并复用表格、代码语言、列表、引用失效与目录缓存测试。上面的完整规范套件还需要外部快照和窗口交互，独立运行。

## 2026-12-07 执行结果

iTypora 0.4.4 工作区源码 · macOS 27.2.1（26B131）· arm64 · Swift 6.4.2 · `swiftc -O`

| 验证 | 结果 |
| --- | --- |
| STD-01 源码保真 | CommonMark 652/652、GFM 677/677，读写字节一致。 |
| STD-02 CommonMark 排版 | 15/19 通过，4 条显示差异。 |
| STD-03 GFM 排版 | 11/12 通过，1 条显示差异。 |
| STD-04 表格编辑 | 1/1 通过。编辑、撤销、重做、安全存储和重新读取均已执行，存储字节符合预期。 |
| STD-05 分隔线宽度 | 420 点和 660 点视口均通过。420 点视口加入宽表格后，文档宽度增至约 904 点，三条线仍延伸至文档右侧正文边距。源码保持原样。 |
| APP-REFLOW 编辑宽度 | 普通文稿及含宽表格文稿在窗口缩放、开关大纲和模式切换后均按视口折行。附加图片复测中的宽图从 520 点缩到 292 点，窗口放宽后恢复。 |

| 规范示例 | 预期 | 实际 |
| --- | --- | --- |
| [CommonMark #14](https://spec.commonmark.org/0.31.2/#example-14) | 转义的尖括号显示为字面字符。 | 显示了尖括号，前面的反斜杠仍可见。 |
| [CommonMark #107](https://spec.commonmark.org/0.31.2/#example-107) | 代码内容消耗四个结构缩进空格。 | 两行识别为代码，两行仍分别显示四和六个前导空格。 |
| [CommonMark #228](https://spec.commonmark.org/0.31.2/#example-228) | 引用内第一行显示为标题，引用符和井号隐藏。 | 第一行识别为一级标题，但仍显示 `> # Foo`。 |
| [CommonMark #634](https://spec.commonmark.org/0.31.2/#example-634) | 换行显示，行末反斜杠隐藏。 | 换行发生，反斜杠仍可见。 |
| [GFM #200](https://github.github.com/gfm/#example-200) | 一个转义管道仍位于加粗的单元格内容中。 | 单元格数量正确，普通和行内代码管道显示正确，加粗管道之后仍显示两个星号。 |

失败项进入下一次对应语法变更的回归。复跑时同时检查其相邻场景，表格变更复跑 GFM #198–205 和 STD-04，块或行内标记变更复跑 STD-02，文稿存储变更复跑 STD-01 与 STD-04。

### 与 Typora 对照宽表格

使用外部宽表格文稿的独立副本。Typora 1.14.15 的表格边缘与正文对齐，长单元格在自身列里折行。iTypora 此前用单行制表位排列表元，按内容自然宽度扩展文档。

修复后在 580、780、1,050 点窗口宽度下检查该文件的四张表，侧栏保持打开。长单元格按列折行，窗口无横向滚动条，左右各至少保留约 49 点。实测右键可定位对应单元格，原文与文稿编码逐字节一致。需要折行的单元格可双击或用右键打开编辑弹窗。
