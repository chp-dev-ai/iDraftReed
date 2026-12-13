# Markdown 渲染对照样本

## GFM-01 表格与列对齐

| 名称 | 收入 | 备注 |
| :--- | ---: | :---: |
| 苹果 🍎 | 12 | 已确认 |
| 梨 | 300 | **需复核** |
| 合计 | 312 | — |

## GFM-02 转义与空表元

| 条目 | 说明 |
| --- | --- |
| 转义管道 | A\|B |
| 行内代码 | `X\|Y` |
| 空值 | |
| 缺列 |

## CM-01 相对路径图片

![青绿色应用图标](assets/sample%20image.png "本地 PNG")

## CM-02 缺失图片

![缺失图片的替代文本](assets/does-not-exist.png)

## EXT-01 Mermaid 流程图

```mermaid
flowchart LR
    Begin["开始"] --> Check{"资料齐全？"}
    Check -->|是| Done["完成"]
    Check -->|否| Fix["补充资料"]
    Fix --> Check
```

## EXT-02 Mermaid 时序图

```mermaid
sequenceDiagram
    participant Reader as 读者
    participant Editor as 编辑器
    Reader->>Editor: 打开文稿
    Editor-->>Reader: 显示正文
```

## CM-03 标题、分隔线和嵌套块

二级标题示例
------------

### 三级标题

> 引用正文。
>
> - 第一项
>   - 子项
> - 第二项

3. 从第三项开始
4. 下一项

---

## CM-04 行内样式与链接

**粗体**、*斜体*、`a < b && b > c`、\*字面星号\*、&amp;。

[行内链接](https://example.com "示例链接") · [引用式链接][example] · <https://example.com>

[example]: https://example.com "引用式链接"

第一行硬换行\
第二行。

第一行软换行
第二行。

## CM-05 围栏代码与编辑

````swift demo
// 注释，含中文
let count = 42
let label = "中文 😀"
if count > 0 {
    print(label) // 保持缩进
}

let fence = "```" // 三个反引号不会结束四反引号围栏
/* 跨行注释
   let ignored = 99 */
````

~~~python
def greet(name):
    """跨行字符串
    return 99"""
    return f"你好，{name}"
~~~

~~~unknown-demo
let count = 42
~~~

    缩进代码：*星号*保持字面值

## GFM-03 任务列表、删除线与自动链接

- [ ] 待处理
- [x] 已完成

~~删除线~~ · https://example.com

## GFM-04 HTML 方言与应用策略

<p>普通 HTML 段落，含 <strong>粗体</strong>。</p>

<iframe title="无资源测试"></iframe>

## EXT-03 数学公式与脚注

行内公式 $a^2+b^2=c^2$。

$$
\sum_{i=1}^{3} i = 6
$$

脚注标记[^note]。

[^note]: 脚注正文。
