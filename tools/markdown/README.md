# Markdown renderer for notes

**English** · [简体中文](README.zh-Hans.md)

[StickyMarkdown.swift](../../Sources/BigBang/StickyMarkdown.swift) loads
[index.html](../../Resources/Markdown/index.html) in WKWebView. The app ships
the renderer and its assets, so normal Swift builds need no Node.js installation.

## Rebuild and verify

For the current test suite, use Node.js 22.22.2+ on 22.x, 24.15.0+ on 24.x, or 26+.
Run these commands from the repository root.

```sh
cd tools/markdown
npm ci
npm test
npm run build
```

[build.mjs](build.mjs) bundles `sticky.js` and `diagrams.js`, copies KaTeX styles
and fonts, and generates license notices. Review and commit the resulting changes
in [Resources/Markdown](../../Resources/Markdown) alongside the source changes.
Edit the page and [note styles](../../Resources/Markdown/sticky.css) directly.

[Node tests](test.mjs) cover parsing, sanitization and streaming. For changes to
WebKit behavior, layout, scrolling or selection, run `./Tests/Tools/acceptance.py rendering`
from the repository root on a visible desktop. See [Product checks](../../docs/development.md#product-checks).

## Rendering untrusted text

- [renderer.mjs](renderer.mjs) escapes raw HTML except attribute-free line breaks.
  Each soft or hard break emits one `<br>` so native selection offsets stay aligned.
  The renderer never executes fenced code. If a formula or diagram fails to render,
  the note shows its source.
- Embedded raster images work offline. HTTP(S) images require
  `allowsRemoteImages: true`. The host reloads the page when enabling them to lift
  the previous content security policy. File URLs and SVG data images stay blocked.
- The page loads the local diagram bundle only after a Mermaid fence closes.
  Markdown formulas use KaTeX. Mermaid labels use [the math plugin](diagrams.mjs)
  to draw SVG paths. Keep `cssVariables: false` so theme colors survive sanitization.
  Before inserting the SVG, [diagram-sanitizer.mjs](diagram-sanitizer.mjs) uses DOMPurify
  for markup and CSS Tree for stylesheets, inline styles and presentation attributes.
  Preserve local fragment references and math labels while blocking external resources.

## Native bridge

[sticky.mjs](sticky.mjs) exposes `window.sticky` and posts events through
`webkit.messageHandlers.sticky`. After `ready`, the host calls
`render({text, dark, language, revision, documentID, allowsRemoteImages})`.

- **Layout** — `render` returns `{revision}` immediately. Each `layout` reports
  the revision, dimensions and visible text. Wait for `settled: true` before
  restoring the reading position. Images, diagrams and fonts may change the
  initial height. Discard stale diagram callbacks.
- **Selection** — `selectRange(location, length)` and `selection()` use UTF-16
  offsets in the visible text, including block boundaries. The selected string
  comes from the DOM. Keep `documentID` stable while streaming. Changing the
  document or image policy clears the selection. A `selection` event marked
  `restored: true` preserves the user's choice to follow output.
- **Navigation** — AppKit owns vertical scrolling and handles `anchor`,
  `contextMenu` and `close` events. `scrollHorizontal(x, y, delta)` scrolls
  overflowing content under the pointer. The navigation delegate handles external links.

Use `inspect()` to compare the source, visible text, revision, dimensions and
selection when debugging a note.
