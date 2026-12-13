# 代码块语言自动识别样例

用 iDraftReed 的排版模式打开本文。前八个代码块的围栏均未填写语言名，代码块顶部应显示对应的语言标签，并对关键字、字符串或数字等内容着色。切到源码模式可以检查原始围栏。

## C++ · 预期 `cpp`

```
#include <iostream>

int main() {
    std::cout << "Hello, C++" << '\n';
    return 0;
}
```

## C · 预期 `c`

```
#include <stdio.h>

int main(void) {
    printf("Hello, C\n");
    return 0;
}
```

## Python · 预期 `python`

```
def greet(name):
    return f"Hello, {name}!"

print(greet("Python"))
```

## Go · 预期 `go`

```
package main

import "fmt"

func main() {
    fmt.Println("Hello, Go")
}
```

## JavaScript · 预期 `javascript`

```
const greet = (name) => `Hello, ${name}!`;
console.log(greet("JavaScript"));
```

## JSON · 预期 `json`

```
{
  "name": "示例文档",
  "enabled": true,
  "count": 8,
  "tags": ["markdown", "example"]
}
```

## SQL · 预期 `sql`

```
SELECT name, price
FROM inventory
WHERE price >= 10
ORDER BY name;
```

## Dockerfile · 预期 `dockerfile`

```
FROM alpine:3.22
WORKDIR /app
RUN echo "Hello, Docker" > message.txt
CMD ["cat", "message.txt"]
```

## 对照一 · 显式指定 `text`

即使内容看起来像 SQL，仍应显示 `text` 标签，按纯文本代码块展示。

```text
SELECT name FROM inventory;
```

## 对照二 · 无法可靠识别

这段代码可以出现在多种语言中，顶部应保持空白。

```
return 42;
```
