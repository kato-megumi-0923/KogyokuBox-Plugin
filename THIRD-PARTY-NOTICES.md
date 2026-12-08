# 第三方组件声明

本仓库的采集桥与采集模组为作者自研；包内下列组件来自第三方，按其各自许可分发。

## AzurLua

`runtime/AzurLuaHost.dll`、`runtime/xinput1_4.dll` 来自 AzurLua 框架：
<https://github.com/horizon8964/AzurLua>

```
MIT License

Copyright (c) 2026 horizon8964

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## 特殊奇波超视距雷达

`mods/kibo.hudrange/` 源自社区流传的 `kibo.hudrange.zip`。原包只有 `mod.ini`、`main.lua`、
`config.ui.json` 与一份 README，**没有作者署名，也没有许可声明**，因此这里无法列出准确的版权方。
本仓库在其基础上修复了每秒死循环写内存的问题，并改写为「安全脉冲版」，改动说明见
`mods/kibo.hudrange/README.md`。若原作者认领或要求署名/下架，请联系处理。
