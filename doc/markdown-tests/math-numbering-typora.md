# 公式编号与引用对照

## 先引用，后定义

前向裸编号 $\ref{eq:plain}$；前向带括号 $\eqref{eq:align-b}$；手动标签 $\ref{eq:manual}$。

未定义引用 $\ref{eq:missing}$ 和 $\eqref{eq:missing}$。

## 普通块

$$
a = 10 \label{eq:plain}
$$

## AMS 多行

$$
\begin{align}
b &= 20 \label{eq:align-a} \\
c &= 30 \label{eq:align-b} \\
d &= 40 \notag
\end{align}
$$

## 手动标签

$$
e = 50 \tag{M} \label{eq:manual}
$$

## 编号接续

$$
f = 60 \label{eq:last}
$$

## 回引和原样保留

回引普通块 $\eqref{eq:plain}$，对齐首行 $\ref{eq:align-a}$，对齐次行 $\eqref{eq:align-b}$，手动标签 $\eqref{eq:manual}$，最后一式 $\eqref{eq:last}$。

同样内容的两条公式，各有一个位置。

$$1+1=2$$

$$1+1=2$$

普通代码 `$\eqref{eq:manual}$` 不进行解析。
你陪