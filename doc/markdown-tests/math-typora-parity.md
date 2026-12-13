# TeX 公式对照

## 行内

行内 A：嵌套分式 $\frac{\sqrt{a^{2}+b^{2}}}{1+\frac{1}{x}}$ 后的普通文字。

行内 B：带上下限的积分 $\displaystyle\int_{0}^{\infty} e^{-x^{2}}\,dx=\frac{\sqrt{\pi}}{2}$。

行内 C：LaTeX 分隔符 \(\boldsymbol{\alpha}+\mathbf{B}_{ij}\)。

行内 D：表格之外的转义美元 \$5、价格 $20 和代码 `$\frac{1}{2}$`。

## 块级

块 A：对齐和求和。

$$
\begin{aligned}
f(x) &= \sum_{k=0}^{n}\binom{n}{k}x^k \\
     &= (1+x)^n
\end{aligned}
$$

块 B：分段函数。

$$
g(x)=\begin{cases}
x^2,&x\ge 0\\
-x,&x<0
\end{cases}
$$

块 C：LaTeX 分隔符与矩阵。

\[
A=\begin{pmatrix}1 & -1\\2 & \sqrt{3}\end{pmatrix}
\]

块 D：代码围栏与化学方程。

```math
\ce{2H2 + O2 -> 2H2O}
```

块 E：同一行的显示公式。

$$\frac{d}{dx}\bigl(x^{x}\bigr)=x^{x}(1+\ln x)$$

## 回退

未知宏保留原输入 $\notARealMacro{x}$。

```gtext
$\frac{1}{2}$
$$
x^2
$$
```
