# 便签的 Markdown 渲染器

[English](README.md) · **简体中文**

[StickyMarkdown.swift](../../Sources/BigBang/StickyMarkdown.swift) 在 WKWebView 中加载
[index.html](../../Resources/Markdown/index.html)。渲染器和相关资源随应用分发，日常构建 Swift 项目无需安装 Node.js。

## 重新构建与验证

当前测试支持 Node.js 22.x（至少 22.22.2）、24.x（至少 24.15.0）或 26 及以上版本。
从仓库根目录运行以下命令。

```sh
cd tools/markdown
npm ci
npm test
npm run build
```

[build.mjs](build.mjs) 打包 `sticky.js` 和 `diagrams.js`，复制 KaTeX 样式和字体，并生成许可证声明。
检查 [Resources/Markdown](../../Resources/Markdown) 中的变更，与源码一并提交。
页面和[便签样式](../../Resources/Markdown/sticky.css)可直接编辑。

[Node 测试](test.mjs) 覆盖解析、内容过滤和流式渲染。改动涉及 WebKit 行为、布局、滚动或选区时，
请在桌面可见的 macOS 环境中，从仓库根目录运行 `./Tests/Tools/acceptance.py rendering`。详见[产品验证](../../docs/development.zh-Hans.md#产品验证)。

## 渲染不受信任的文本

- 除了不带属性的换行标签，[renderer.mjs](renderer.mjs) 会转义原始 HTML。
  每个软换行或硬换行都只生成一个 `<br>`，确保选区偏移量与原生端一致。
  渲染器不会执行围栏代码块中的代码。公式或图表渲染失败时，便签会显示源码。
- 内嵌位图可离线显示。只有设置 `allowsRemoteImages: true` 才允许加载 HTTP(S) 图片。
  开启时，原生端会重新加载页面，解除原有内容安全策略对远程图片的限制。
  本地文件 URL 和以数据 URL 嵌入的 SVG 图片仍会被拦截。
- 页面等到 Mermaid 代码块闭合后才加载本地图表脚本。
  Markdown 公式使用 KaTeX，Mermaid 标签中的公式由[数学插件](diagrams.mjs)绘制为 SVG 路径。
  保留 `cssVariables: false`，以免过滤样式时丢失主题颜色。
  插入 SVG 前，[diagram-sanitizer.mjs](diagram-sanitizer.mjs) 用 DOMPurify 过滤标记，用 CSS Tree 检查样式表、内联样式和外观属性。
  拦截外部资源时，应保留图内引用和数学公式标签。

## 原生桥接

[sticky.mjs](sticky.mjs) 提供 `window.sticky` 接口，通过 `webkit.messageHandlers.sticky` 发送事件。
原生端收到 `ready` 后调用 `render({text, dark, language, revision, documentID, allowsRemoteImages})`。

- **布局** — `render` 立即返回 `{revision}`。每次 `layout` 事件都包含版本号、尺寸和可见文本。
  图片、图表和字体加载后可能改变页面高度，等到 `settled: true` 再恢复阅读位置。忽略旧版本的图表回调。
- **选区** — `selectRange(location, length)` 和 `selection()` 使用可见文本中的 UTF-16 偏移量，块边界也计入其中。
  选中的字符串取自 DOM。流式更新期间保持 `documentID` 不变。切换文档或更改图片加载策略会清除选区。
  如果 `selection` 事件带有 `restored: true` 标记，用户的“跟随输出”设置就会保持不变。
- **导航** — AppKit 负责垂直滚动，并处理 `anchor`、`contextMenu` 和 `close` 事件。
  `scrollHorizontal(x, y, delta)` 让指针下超出可视宽度的内容横向滚动。外部链接由导航代理处理。

调试便签时，可用 `inspect()` 对照源码、可见文本、版本号、尺寸和选区。
