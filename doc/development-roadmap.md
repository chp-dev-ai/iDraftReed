# iDraftReed 开发路线与验证

2026-12-07 · 方案草案

| 阶段 | 交付内容 | 退出条件 |
| --- | --- | --- |
| 0 · 技术验证 | 建立可用的 Xcode 工具链与最小 AppKit 原型。分别验证 TextKit 2 的中文输入和长行行为、`NSDocument` 自动存储与外部变更、解析器的源码位置及包开销。 | 记录最低系统候选上的框架表现与本机启动/空闲基线。明确自动存储和脏文稿冲突可用的接入点。 |
| 1 · 文稿与编辑 | 实现应用目标、文件类型注册、文稿窗口、文件保真、编辑、正文右键菜单和存储恢复。覆盖 R-01、R-02、R-03、R-07 及 R-10 的正文操作。 | 从 Finder 或打开面板成功打开样本，可完成编辑、撤销、存储和重开。包含 UTF-8 BOM、CRLF、混合换行、中文输入、emoji、无效编码、权限失败、外部覆盖冲突和右键选区状态。 |
| 2 · 即时排版与大纲 | 实现同区即时排版、源码模式、大纲、链接、图片及链接和块级右键命令。覆盖 R-04、R-05、R-06，完成 R-10。 | 已识别的标记保持隐藏，编辑、删除、撤销与切换模式保留预期源码。同名标题、关闭文稿和快速编辑时，旧结果无法覆盖当前视图。 |
| 3 · 性能与系统体验 | 验证派生功能降级、原生交互、辅助功能和发布候选构建。覆盖 R-08、R-09、R-11、R-12、R-13 与全部资源预算。 | Release 构建通过完整验收，记录实际硬件、系统、测量结果与任何预算差距。 |

## 验证重点

- **文件正确性**。对 UTF-8、BOM、LF、CRLF、末尾换行等比较预期字节。验证普通另存副本和冲突另存后的当前路径，验证未命名文稿在关闭和退出时的处理。模拟不可写路径、文件删除和第二个进程替换文件，检查恢复入口和盘上数据。并发触发自动存储和手动存储，确认较新编辑仍可保存。
- **输入与可访问性**。在实际 macOS 会话中使用系统拼音和 VoiceOver。验证候选提交或取消、选区、查找替换、一次格式修改对应一次撤销，以及预览往返后焦点恢复。用引号、连字符和代码缩进验证 Markdown 源码按输入保留。
- **右键菜单**。分别验证选中文字、无选区、有效链接、表格单元格、围栏代码块与只读预览。检查剪贴板内容、HTTP(S) 打开行为、表格模板和格式命令的一步撤销，以及选区跨块、未闭合围栏、分析中或修订号过期时的命令状态。验证末格 Tab 新增行、首格输入和单步撤销。验证普通及折行表格的边缘「＋」、滚动后隐藏及单击追加，并在插入返回后立即检查排版，确认无中间源码行。
- **表格与公式右键**。在同一文稿检查省略空格的目标列、无竖线表格行、正文竖线处的块插入、公式内部的插入保护，以及行内和块级公式的原位编辑。逐项比较撤销前后的源码与保存重开后的数据。
- **表格输入**。在普通及折行表格的空白第二格连续输入并退格，在后台解析提交前检查当前行及下方行的 TextKit 排版。滚动到长文档中的表格，核对短输入和连续输入后实际绘制的边框。核对当前列内容、光标位置和一次撤销后的原始字节。
- **表格列宽**。在软折行开启时增加某列内容，核对宽度向有需要的列分配，短列保留最小可读宽度，整体随正文宽度调整。
- **表格回车**。在表格中间行及末行的单元格内按 Enter，核对下一行新增完整空行、原行各列保留、光标进入新行第一格，以及一步撤销后的保存字节。
- **连续 Tab 插行**。在普通和折行表格中连续按 Tab 新增多条相同空行，逐行检查插入时的 TextKit 排版、首格位置和撤销后的原始字节。
- **缺列导航**。用 Tab 和 Shift+Tab 进入源码省略的尾部空格，核对输入落在目标列，并能撤销补齐空格的源码改动。
- **单元格焦点位置**。在普通及折行表格中从首列逐格按 Tab，核对实际绘制的插入光标和焦点框均进入当前列，旧位置的插入线应消失。覆盖宽表格与空单元格，检查离开表格和输入法组合时的系统光标。
- **折行格内光标**。在折行表格中连续输入，核对插入位置随当前文字前进，并随单元格内的视觉折行移动。
- **空格首字位置**。分别在普通与折行表格的空白末列输入第一个字符，核对空格的光标与首字起点一致，输入后光标跟随字符前进。
- **表格退格边界**。在普通及折行表格的首列格首按 Backspace，确认可删除全空数据行，有内容的行保留换行和分隔符。通过工具条分别删除当前行、当前列及整张表格，检查光标、排版、撤销及保存。
- **图片与链接编辑**。删除排版中的图片并核对完整图片标记一起移除。通过插入和右键编辑行内链接的名称和地址，核对点击目标、标题、撤销与保存重开。
- **文件入口**。用包含空格的路径验证命令行、打开面板和文件 URL 拖放，展开子目录并打开文件。分别测试拖入空白文稿、已有文件、未保存文稿和目录，以及在当前窗口打开、在新窗口打开、取消和打不开目标时的行为。用已有文稿验证 Dock 最近文件和打开命令。命令和当前实现见 [文件入口与上下文菜单实现计划](open-and-context-implementation.md)。
- **侧栏导航**。在目录窗口和文稿侧栏搜索中文文件名及正文，打开子目录中的第二份文稿并验证定位。输入期间切换查询和关闭侧栏，检查旧结果不会回填。验证标题栏按钮和左缘拖动均可切换侧栏，重开后保留原侧栏页面。在文件树和文档列表切换新旧文稿时，验证目标标签首次显示即沿用当前侧栏宽度，且只激活一次。切换同目录文稿时，文档列表在刷新期间仍可浏览。打开包含重复标题、围栏伪标题、Setext 标题和 emoji 的文稿，在源码和排版模式跳转，并修改标题验证大纲刷新。
- **设置**。从应用菜单和 ⌘, 打开设置，验证二级导航、分类折叠、主题和编辑器偏好实时更新、重启持久化。逐项切换六个新增主题，确认排版和源码模式中的正文、背景和链接颜色可读。比较新建与已有文件的换行符，并核对插入的代码块语言和表格列数。分别启动简体中文和英文界面并检查菜单、设置和文稿提示。按设置对照清单验证七类页面、导出目录、隐藏文件、初始侧栏与缩放、本地图片和 Mermaid 开关。
- **会话、补全和导出**。退出后分别以关闭恢复、仅目录、文件及目录模式重新启动，验证缺失项目与工作区关联。在真实输入区选择、取消和撤销 Emoji 补全，核对输入法组合与代码文本。逐项切换语法开关并检查源码不变。新增、编辑、排序和删除导出预设，重启核对文件菜单，使用 PDFKit 检查页数、纸型、方向和可提取文字。
- **公式对照**。打开[同份 TeX 用例](markdown-tests/math-typora-parity.md)，逐项切换公式开关，核对分式、积分、矩阵、对齐、分段和化学反应式。双击展开源码并按 Esc 恢复。检查未知宏和普通代码保留文字，验证 PDF 页边界以及公式对象是否仍为矢量。用[编号与引用用例](markdown-tests/math-numbering-typora.md)检查三种编号模式、前向和后向引用、手动标签、跳过编号、未定义引用和文稿间隔离。
- **缩放与 Mermaid 编辑**。验证新文稿默认 100%、连续缩到 50% 后禁用缩小、放大显示横向滚动及恢复 100% 后归位。验证小图、宽图、长图的查看窗口初始尺寸、屏幕上限、悬浮查看和编辑按钮，以及单图初始居中、拖动和平移边界、适应窗口后归中、进入和退出全屏、鼠标滚轮与触控板滚动、缩放独立、矢量文字、默认和自定义配色、原位展开后可输入和撤销、离开图块或按 Esc 后恢复显示，以及错误图修正后重新渲染。
- **Markdown 对照**。使用 [规范用例与本机实测](markdown-tests/README.md) 复测 CommonMark、GFM 和应用扩展，重点核对表格列对齐、相对路径图片、裸链接边界、列表续写与 Mermaid 回退。
- **解析与预览**。使用块嵌套、围栏中的伪标题、重复标题、中文、emoji、制表符和 CRLF 输入校验解析及区间转换。在 Preview 切换、文稿关闭或新修订到达后，验证旧任务与图片不会刷新当前内容。验证断网、路径空格、移位后的相对图片及无权限的资源。
- **性能**。按[产品需求的测量口径](requirements.md#资源占用与响应预算)使用 Release 构建和固定文稿。在 Instruments 或等效工具中分别记录启动、空闲、编辑和预览。辅助视图关闭时确认没有持续解析和远程资源请求。单文稿的 5% 上限用 `Scripts/verify-workspace single-document-cpu` 检查加载、持续滚动和右侧滑块快拖、细拖，默认样本为 `rd-platform-technical-design.md`，可用 `WORKSPACE_VERIFY_SCROLL_FILE` 指定本地样本。仅验收滚动时运行 `Scripts/verify-workspace single-document-scroll-cpu`，仍等待 Mermaid 加载完成，沿用相同视口、轨迹和采样窗口。分别核对每个阶段的 50 ms 峰值和拖动落点。遇到超预算场景，记录主线程、布局、解析或图片的开销，再修正并复测。
- 对比同一区间的首次拖过和再次拖过时，运行 `Scripts/verify-workspace repeat-drag`。该诊断沿用上述文稿、持续滚动预处理和可见性检查，随后在同一窗口中两次用一秒把滑块从文首拖到 80%，两遍之间回文首并等 400 ms。逐个 50 ms 窗口输出进程 CPU 和探针每次刷新时同步显示、显式提交的墙钟耗时。首遍指本次首次重放这条滑块轨迹，文稿和先前可见的区域已加载。
- 在 macOS 27 和 Swift 6.4 工具链上用 `Scripts/verify-workspace repeat-drag-layers` 重放同一轨迹，检查第二遍重挂图层次数、新建段落位图数及每遍结束时的物理内存。另跑一轮时可将 `WORKSPACE_VERIFY_SCROLL_VISUALS` 设为截图目录，在计时结束后将三个位置的合成画面与原生文字对比。
- `Scripts/verify-workspace repeat-drag-surfaces` 对照普通段落和折行表格直接显示在图层上时的快拖成本。用 `repeat-drag-scroller` 可单独测量滑块按下、松手两种状态的图像复用。各两遍快拖模式都把测试窗口放在屏幕可用区域的右上角，并检查窗口位置与正文视口。使用同一份文稿、同一滚动轨迹，分别核对两遍的 50 ms CPU 峰值。此模式也支持用 `WORKSPACE_VERIFY_SCROLL_VISUALS` 核对文字、表格以及退出实验绘制后的画面。
- 用 `Scripts/verify-workspace repeat-drag-tracking repeat-drag-cold` 对照首遍冷绘制。前者只在第二遍按刷新平移缓存，后者在首遍拖动中按需生成正文和表格图层。使用 `repeat-drag-color` 可单独检查位图匹配窗口色彩空间的效果，`repeat-drag-srgb` 则让测试窗口采用位图原有的 sRGB。两遍均需检查 50 ms 峰值、可见位置数和松手后原生视口落点。另设 `WORKSPACE_VERIFY_SCROLL_VISUALS` 比对 15%、48%、80% 三处画面。
- 用 `Scripts/verify-workspace repeat-drag-atlas` 测试字形图集与 Metal 合成，基线为 `repeat-drag-tracking`。两种模式分别启动进程，单独运行可避免第一个模式超预算后脚本提前退出。使用支持统一内存的 Mac。核对 `metalSetup`、每遍的 `atlas` 计数和逐窗 `withinBudget`。第二遍不得增加字形或提交新的图集合成命令。用 `WORKSPACE_VERIFY_SCROLL_VISUALS` 另跑画面对比。
- 用 `Scripts/verify-workspace repeat-drag-direct` 检查正文复用 TextKit 2 排版、表格整行预检后使用图集的效果。比较 `repeat-drag-once` 可单独检查同一正文路径配合原生表格行缓存的效果。分别运行 `repeat-drag-tracking`、`repeat-drag-atlas` 作基线。检查 `direct` 行的首遍绘制和第二遍零重绘，`direct` 模式的 `layout` 行应满足 `bodyCTLines=0` 和 `lateSkips=0`。每次保留两个阶段的完整窗口记录。
- 用 `WORKSPACE_VERIFY_DRAG_PEAK=1 Scripts/verify-workspace repeat-drag-once` 检查覆盖第 375 ms 的实际采样窗。逐项记录正文、表格、窗口显示余项、显式提交和主循环观察区间的主线程及进程 CPU 毫秒数。单独用 `repeat-drag-shared` 检查表格共享 IOSurface，用 `repeat-drag-ahead` 检查分批绘制，用 `repeat-drag-staged` 检查组合。用 `repeat-drag-aligned` 单独检查 Retina 正文按设备像素绘制的效果。每个模式单独启动，正式验收去掉诊断开关。核对每遍所有窗口的 `withinBudget`、最终位置、第二遍缓存命中和新画正文数。详见[峰窗分解](deep-performance-analysis.md#快拖首遍的峰窗分解与分批绘制)。
- 正文冷绘制用 `WORKSPACE_VERIFY_DRAG_PEAK=1 Scripts/verify-workspace repeat-drag-once` 采集 `cold` 记录。每行含遍次、位图序号、像素尺寸、步骤、起止时间和两种 CPU 毫秒数。分开运行 `repeat-drag-lines`（普通段落直接绘制排版行）、`repeat-drag-clipped`（长段落分上下两块）、`repeat-drag-selective`（仅在下半块尚未露出时拆分并缓存切分点）和 `repeat-drag-masks`（关闭字体平滑）。另设 `WORKSPACE_VERIFY_SCROLL_VISUALS` 检查三处画面。正式验收去掉两个环境变量，分别检查首遍、第二遍峰值，以及缓存命中、正文重绘与最终落点。见[正文冷绘制分解](deep-performance-analysis.md#正文冷绘制分解与长段落裁剪)。
- 用 `Scripts/verify-workspace repeat-drag-reuse` 测量从原生正文位图提取和复用汉字掩码的效果。基线为 `repeat-drag-once`，两个模式分进程交错运行。检查 `reuse` 首遍的查询数、命中数、掩码字节数和覆盖段落数。第二遍查询必须为零，命中及掩码数量不得增长。正式计时去掉诊断和截图开关。单独用 `WORKSPACE_VERIFY_DRAG_PEAK=1` 和 `WORKSPACE_VERIFY_SCROLL_VISUALS` 做分解及三处画面对照，见[汉字掩码复用](deep-performance-analysis.md#从原生正文位图复用汉字掩码)。
- 用 `Scripts/verify-workspace repeat-drag-once repeat-drag-display` 对比快拖时首次绘制和复用常规滚动期间已显示的正文。记录 480 帧正常滚动的 CPU、耗时和内存，回顶测高前冻结缓存。核对首遍 `displayReuse` 的实际复用段数、字节数和 `layers` 新增绘制数。第二遍要求新增正文绘制为零、复用段数不再增长、平移容器无未命中。保持右上角窗口，同一文稿分进程交错运行，每遍独立检查所有 50 ms 窗口的 CPU 不超过 5%。正式测量关闭截图和分步计时。 同样对照 `repeat-drag-display-surface`，检查正常绘制和快拖共用 IOSurface 时 `direct` 计数包含已显示段落，并核对两遍图层数、像素和松手窗口。
- 用 `Scripts/verify-workspace repeat-drag-display repeat-drag-landing repeat-drag-spaced` 对照保留上次落点图层、再分散首遍长段落绘制的效果。每轮轮换起始模式。检查 `landing` 中提前绘制的段数与实际使用段数，第二遍正文新增、重新挂载、表格行图像设置和容器未命中均应为零。检查松手尾窗及整遍最高窗口，分开报告每遍均值和峰值。另开 `WORKSPACE_VERIFY_SCROLL_VISUALS` 核对三处画面。
- 用 `Scripts/verify-workspace repeat-drag-display repeat-drag-threequarters repeat-drag-half` 对照 2×、1.5×、1× 的正文绘制，轮换起始模式。核对 `resolution` 的累计降分辨率与恢复段数、实际像素数，检查 `afterMouseUp` 的收尾 CPU 和首遍尾窗，松手恢复必须在计时内。第二遍不得新增正文绘制。单独打开 `WORKSPACE_VERIFY_SCROLL_VISUALS`，检查三处拖动画面和 `released.png` 与 2× 基线的差异。
- 用 `WORKSPACE_VERIFY_GLYPH_CPU=1 Scripts/verify-workspace repeat-drag-display repeat-drag-threequarters repeat-drag-uniform repeat-drag-half` 在相同排版片段上诊断字形绘制，逆序再测一次。按 `paragraph` 的文稿偏移、行数、字形数配对，区分首次绘制和松手恢复。对比 `glyphs` 在原位图的首次绘制、`warm` 在新位图的同变换重画、`shape` 独立构造 CTLine 和 `replay` 再画的主线程与进程 CPU。额外绘制只用于诊断。关闭两个诊断开关后交错对照 `repeat-drag-display`、`repeat-drag-threequarters`、`repeat-drag-uniform`，逐窗验收。
- 用 `Scripts/verify-workspace repeat-drag-display repeat-drag-warm repeat-drag-warmline` 比较不预热、按出现频率预热汉字、按原样式预热邻近短文本。每轮轮换首个模式，保留原有两秒停顿，在测高回顶前计量该阶段的 CPU 平均值、50 ms 峰值和每批消耗。核对 `warmup` 实际工作量、预热与两遍快拖的合计 CPU、两遍峰值及松手恢复。分别打开 `WORKSPACE_VERIFY_SCROLL_VISUALS` 检查像素，或用 `WORKSPACE_VERIFY_DRAG_PEAK=1` 对比同尺寸片段的绘制时间。正式测量关闭这些开关。
- 独立阅读实验用 `Scripts/verify-workspace reader-preview` 打开固定宽度的只读窗口，关闭窗口退出。默认读取同一份 Mermaid 长文稿，可用 `WORKSPACE_VERIFY_SCROLL_FILE` 指定样本。分别运行 `Scripts/verify-workspace repeat-drag-native` 和 `Scripts/verify-workspace repeat-drag-reader`，任一阶段超标时命令会返回失败，需分别保留两组输出。交错启动新进程，检查右上角可见性、视口、滑块落点、源码和每个 50 ms 窗口。对比加载、480 帧持续滚动、两次从文首到 80% 的快拖及细拖。另设 `WORKSPACE_VERIFY_SCROLL_VISUALS` 为独立目录，检查 0%、15%、48%、80%、100%、48% 的合成画面。正式测量关闭截图。
- 对比只读原型自身的快拖优化时，分别执行 `Scripts/verify-workspace repeat-drag-reader-base` 和 `Scripts/verify-workspace repeat-drag-reader`。基线保留原滑块和整段位图。优化组按 60 Hz 定时处理最新位置，快速移动合并相邻更新，松手立即同步。核对两遍终点、更新次数、第二遍新增绘制数、细拖落点和图层缓存字节。分别加 `WORKSPACE_VERIFY_DRAG_PEAK=1` 在诊断轮次输出每遍实际峰值窗的 `focus` 明细。正文、表格、滑块、显示、显式提交及自动提交区间使用互斥计时，跨窗段单列。对照轮次关闭该开关及截图。
- 对比同一份只读排版的整帧裁剪和逐行绘制，分别执行 `Scripts/verify-workspace repeat-drag-reader` 及 `Scripts/verify-workspace repeat-drag-reader-lines`，依照上面的可见窗口条件和验收标准。原滑块版本 `repeat-drag-reader-base` 不参与这项对照。单独执行 `Scripts/verify-workspace reader-frame-pixels reader-line-pixels` 测量首屏以外正文的离屏首绘，并逐块核对两条路径的像素。设置 `WORKSPACE_VERIFY_SCROLL_FILE` 可覆盖输入文件。逐行模式也可用 `Scripts/verify-workspace reader-preview-lines` 手动预览。
- 保留 CTFrame 对照缓存平移时，分别运行 `Scripts/verify-workspace repeat-drag-reader` 和 `Scripts/verify-workspace repeat-drag-reader-warm`。按原、缓存、缓存、原、原、缓存的顺序开新进程。核对 `cachedTrack` 的实际平移次数、显示时观察到的位置变化、原生视口更新和回退情况。细拖必须实际经过换向点，第二遍和细拖应无新增绘制。单独设置 `WORKSPACE_VERIFY_SCROLL_VISUALS` 目录比较平移和落点的正文像素以及滑块位置。独立交互验证用 `Scripts/verify-workspace reader-preview-warm`。额外诊断加 `WORKSPACE_VERIFY_DRAG_PEAK=1`，用 `focus` 区分 nextEvent、坐标换算、刷新、显示回调和滑块动作，用 `replayCPU` 单列事件回放线程的消耗。
- 检查缓存命中后的事件积压和唤醒时，基线为 `Scripts/verify-workspace repeat-drag-reader-warm`，候选为 `Scripts/verify-workspace repeat-drag-reader-track`。分别开启 `WORKSPACE_VERIFY_DRAG_PEAK=1`，核对 `eventQueue` 的序号、积压和唤醒分类。两遍快拖各 121 个输入，细拖 241 个，均含松手。正式对照关闭诊断和截图，按基线、候选、候选、基线、基线、候选的顺序分别启动进程，检查每轮 50 ms 峰值、超标窗数、显示间隔、换向位置及松手同步。独立交互验证用 `Scripts/verify-workspace reader-preview-track`。
- 拆解只读 CTFrame 首绘时，用 `Scripts/verify-workspace repeat-drag-reader-track` 为基线，对照 `Scripts/verify-workspace repeat-drag-reader-cold`。先开 `WORKSPACE_VERIFY_DRAG_PEAK=1` 核对 `frameDraw`、`rowLabels`、`rowRules`、两类 `Image` 和 `mount` 计时，主线程和进程分别报告，计入各作用域时避免嵌套重复。正式对照关闭分项和截图，按基线、候选、候选、基线、基线、候选分别启动新进程。核对首遍的总新增块和预绘块数，第二遍快拖与细拖都不应新增位图。检查各场景每轮 50 ms 峰值、显示间隔、缓存占用、初始与释放位置。另用 `WORKSPACE_VERIFY_SCROLL_VISUALS` 做像素检查，交互模式为 `reader-preview-cold`。
- 单独测试 Retina 正文字形位置对齐时，用 `Scripts/verify-workspace repeat-drag-reader-grid` 对照 `repeat-drag-reader-track`，沿用上面的回放与采样规则。此模式保留原预绘策略，不能与 `repeat-drag-reader-cold` 合并统计。独立查看用 `Scripts/verify-workspace reader-preview-grid`。核对表格行数、总高度、换向、松手位置和重访像素。正文抗锯齿边缘可能与基线不同，需另行报告画面差异。
- 定位 CTFrame 快拖首遍位图时，以 `repeat-drag-reader-track` 为基线，和 `repeat-drag-reader-visible` 对照。分别运行 `WORKSPACE_VERIFY_READER_TRACE=1 Scripts/verify-workspace repeat-drag-reader-track` 和 `WORKSPACE_VERIFY_READER_TRACE=1 Scripts/verify-workspace repeat-drag-reader-visible`。检查 `paint` 的正文与表格行、UTF-16 源范围、进入视口时间和松手仍未用到的块（`entry=-1`）。跨时段边界的绘制单列。正式三轮关闭跟踪、分项探针及截图，保留完整轨迹和尾窗，核对每轮各场景 50 ms 峰值、重访新增位图、回退与换向。另用 `WORKSPACE_VERIFY_SCROLL_VISUALS` 检查像素，用 `Scripts/verify-workspace reader-preview-visible` 手动检查。
- 检查 CTFrame 和表格行位图的字形开销时，分别执行 `WORKSPACE_VERIFY_DRAG_PEAK=1 WORKSPACE_VERIFY_READER_TRACE=1 Scripts/verify-workspace repeat-drag-reader-visible` 和 `WORKSPACE_VERIFY_DRAG_PEAK=1 WORKSPACE_VERIFY_READER_TRACE=1 Scripts/verify-workspace repeat-drag-reader-glyph`。按 `index` 关联 `paintScope` 与 `paint`，用源范围、块高度确认同一内容。核对主线程和进程 CPU，区分 CTFrameDraw、制图、挂载、表格文字及裁剪。关闭探针和截图后各跑三轮，再单独截图对比。候选只用于 Retina 画质与 CPU 实验，文字边缘会变，可以通过 `Scripts/verify-workspace reader-preview-glyph` 检查。
- 保留原字形、每块最多分两批绘制的基线为 `Scripts/verify-workspace repeat-drag-reader-visible`，候选为 `Scripts/verify-workspace repeat-drag-reader-batch`，独立预览用 `Scripts/verify-workspace reader-preview-batch`。先设 `WORKSPACE_VERIFY_READER_TRACE=1`，按块编号把中间批次 `partialBody` 和最终挂载 `paint` 合并，核对首遍新增量、分批次数和松手仍未使用的内容。正式三轮关闭跟踪、截图和分项探针，交错运行六个独立进程。检查 `batches` 中待进入视口的峰值不超过 4，第二遍与细拖没有新增位图、额外批次或缓存回退。另用 `WORKSPACE_VERIFY_SCROLL_VISUALS` 分目录截图，核对 `batchPixels` 中可分批块的像素与原 CTFrame 一致，并逐一比较六幅合成图。
- 对照正文和表格直接挂载 IOSurface 时，以 `Scripts/verify-workspace repeat-drag-reader-batch` 为基线，候选用 `Scripts/verify-workspace repeat-drag-reader-surface`，预览用 `Scripts/verify-workspace reader-preview-surface`。诊断时在两条命令前加 `WORKSPACE_VERIFY_DRAG_PEAK=1 WORKSPACE_VERIFY_READER_TRACE=1`，核对首遍 450～550 ms 的 `readerWindow`、`paint` 和 `partialBody`。跨窗片段只列入 `crossing`，不要累加到两个窗口。正式三轮关闭诊断，交错跑两组，核对 `directReader` 的实际共享数量、预绘上限及重访新增位图。另设 `WORKSPACE_VERIFY_SCROLL_VISUALS` 到两个独立目录，逐一比较原始正文像素和六张合成图。
- 用 `WORKSPACE_VERIFY_DRAG_PEAK=1 WORKSPACE_VERIFY_READER_TRACE=1 Scripts/verify-workspace repeat-drag-reader-surface` 检查 `lineReuse`。先计入已缓存的正文和表格，再检查首遍新画的文字行。重复文字只能用于估算，不能直接判断像素可复用。关闭诊断，用 `Scripts/verify-workspace repeat-drag-reader-surface` 和 `Scripts/verify-workspace repeat-drag-reader-pan` 交错跑三轮。后者在首遍核对图层实际位移次数和松手同步，独立预览用 `Scripts/verify-workspace reader-preview-pan`。另设 `WORKSPACE_VERIFY_SCROLL_VISUALS`，检查六幅合成图、七次缓存平移和候选五次清空图层后补画的 `panPixels`。
- 逐字形诊断用 `WORKSPACE_VERIFY_READER_GLYPHS=1 Scripts/verify-workspace repeat-drag-reader-surface`。单独跑三轮，确认 `glyphKeys` 记录中每个首遍新增块都通过两轮原位图重画比对。表格独立排版的 `verified=false` 块只计绘制耗时。检查 `phaseRule` 中的误匹配数以及 `glyphCopy` 的预制位图合成耗时。关闭该变量再跑三轮正式验收，两组分开报告。
- 独立阅读滚动引擎用 `swiftc -O Scripts/reader-scroll-engine.swift Scripts/reader-scroll-engine-tests.swift -o .build/reader-scroll-tests && .build/reader-scroll-tests` 验证边界和反向移动。用 `Scripts/verify-workspace repeat-drag-reader-pan` 与 `Scripts/verify-workspace repeat-drag-reader-retained` 交错各跑三轮。单独设置 `WORKSPACE_VERIFY_SCROLL_VISUALS` 为图片输出目录检查像素。手动体验用 `Scripts/verify-workspace reader-preview-retained`。保留每窗 5% 的失败结果，见[对照分析](rendering-feasibility.md#独立滚动引擎的首次按下成本)。

当前工程通过 SwiftPM 和 Command Line Tools 构建原生应用包。文稿编辑与正文右键的实现范围及验证记录见 [文稿编辑器实现计划](document-editor-implementation.md)。外部文稿冲突处理、中文输入法候选操作和 Release 性能基线仍需专项验证。

### 自研编辑引擎分支

用 `Scripts/verify-workspace engine` 完成文稿、命中、输入、GPU 及标签集成测试。分别使用 `Scripts/verify-workspace engine-save-before-open` 和 `Scripts/verify-workspace save-before-open` 检查两条路径的打开确认。性能测量使用 `repeat-drag-engine` 和 `repeat-drag-native`，见[五阶段实现与验证数据](editor-engine.md)。保留原有验收标准。

[新引擎功能与 CPU 验收](engine-acceptance.md)按 R-01 至 R-13 列出实测范围、未通过项和复现命令，附每个 50 ms 窗口的原始读数。兼容性、外部冲突与超长行测试分开运行，保留失败退出状态。

- 实验编辑器的[滚动与超长行复测](engine-scroll-performance.md)补充了 `engine-pixels` 全宽纹理对照、`engine-large-open` 两组各 10 次打开和滑块平移时的实际显示覆盖检查。所有覆盖和落点断言都通过后，再用 `repeat-drag-engine` 判断 5% 上限。
- [相邻段落合并缓存复测](engine-retained-bands.md)使用 `engine-pixels` 独立检查 IOSurface 与原全宽 Metal 读回、缓存释放和覆盖。三轮 `repeat-drag-engine` 对照继续检查每个 50 ms 窗口。五个场景均未达到上限。
- [绘制预算与 Mermaid 复用](engine-diagram-performance.md)分别检查无缓存打开和新进程复用。用 `Scripts/verify-workspace repeat-drag-engine repeat-drag-engine` 复测这两类打开，任一轮超标均返回失败。`engine-audit` 覆盖缓存失效和损坏。`engine-pixels` 检查显示覆盖、像素、源码以及编辑状态。
- [Metal 纹理复用复测](engine-metal-reuse.md)增加 `Scripts/verify-workspace engine-metal-revisit`。将 `WORKSPACE_VERIFY_SCROLL_FILE` 指向包含有效 Mermaid、渲染纹理总量超过 64 MiB 的文稿，确认回访时触发恢复，核对两轮显示像素、源码、编辑状态和缓存释放。另用 `engine-pixels` 对比完整文稿的全宽参考。性能用 `repeat-drag-engine` 独立测量，保留所有超标窗口。
- [图层复用与内存复测](engine-resident-surfaces.md)对同一 Mermaid 文稿的三个修订分别运行三轮 Release 对照。`engine-pixels` 检查图表共享、像素和内存压力回退，`repeat-drag-engine` 将打开预绘计入加载。当前稿第二遍快拖和细拖三轮通过，加载、持续滚动、首遍快拖仍超标。
- [首屏直接显示复测](engine-opening-surfaces.md)使用两份固定修订分别交错运行三轮基线与初版，再对调整调度后的版本各跑三轮。用 `engine-pixels` 检查首屏挂载、内存复用、逐像素对照、切回 Metal 与缓存释放。用 `repeat-drag-engine` 核对相邻图层数量、首屏绘制次数、CPU 窗口与落点，另从验证进程外读取物理足迹峰值。
- [实验编辑器滚动时的状态栏高度变化](engine-status-layout.md)用 `engine-audit` 检查窄窗、宽窗的字数显示、缩放和布局。`repeat-drag-engine` 检查 480 帧正文视口尺寸稳定。拖动前单独对齐历史视口尺寸，并保持测试窗口靠右上角。执行 `engine-audit` 后再用两份快照运行 `engine-pixels`，核对第一张相邻图层的出现时机、整篇覆盖、重访、图表存储复用和像素一致性。
