import assert from 'node:assert/strict';
import {createRenderer, safeLink} from './renderer.mjs';
import {JSDOM} from 'jsdom';
import {build} from 'esbuild';
import katex from 'katex';
import {createDiagramSanitizer, sanitizeDiagramCSS} from './diagram-sanitizer.mjs';
const render = createRenderer();
let passed = 0;
let failed = 0;
function check(name, body) {
  try { body(); passed++; console.log(`PASS ${name}`); }
  catch (error) { failed++; console.error(`FAIL ${name}\n${error.stack}`); process.exitCode = 1; }
}
check('CommonMark blocks, nested structures and escapes', () => {
  const {html} = render('# 标题\n\nParagraph **bold** *italic* `code` & <script>\n\n> quote\n>\n> - nested\n\n1. first\n   - child\n\n---\n');
  for (const marker of ['<h1', '<strong>bold</strong>', '<em>italic</em>', '<blockquote>', '<ol>', '<ul>', '<hr>', '&lt;script&gt;']) assert.ok(html.includes(marker), marker);
  assert.ok(!html.includes('<script>'));
});
check('GFM table, strike, task lists and literal URLs', () => {
  const {html} = render('| left | right |\n| :--- | ---: |\n| a | b |\n\n- [x] done\n- [ ] pending\n\n~~old~~ https://example.com');
  for (const marker of ['<table>', 'text-align:left', 'text-align:right', 'task-list-item-checkbox', 'checked=', '<s>old</s>', 'href="https://example.com"']) assert.ok(html.includes(marker), marker);
  assert.ok(html.includes('disabled='));
});
check('Footnotes and local anchors', () => { const {html} = render('Hello[^note].\n\n[^note]: Footnote **content**.'); assert.ok(html.includes('id="fn1"')); assert.ok(html.includes('href="#fn1"')); assert.ok(html.includes('<strong>content</strong>')); });
check('GitHub alert blocks keep inline formatting', () => { const {html} = render('> [!NOTE]\n> **Important** details\n\n> [!WARNING]\n> Warning'); assert.ok(html.includes('markdown-alert-note')); assert.ok(html.includes('markdown-alert-warning')); assert.ok(html.includes('<strong>Important</strong>')); assert.ok(!html.includes('[!NOTE]')); });
check('Known language highlighting and unknown language fallback', () => { const {html} = render('```js\nconst x = 1;\n```\n\n```unknown\n<script>hello</script>\n```'); assert.ok(html.includes('hljs-keyword')); assert.ok(html.includes('&lt;script&gt;')); });
check('Inline and display LaTeX delimiters', () => { const {html} = render('Inline $x^2$ and \\(y_1\\).\n\n$$\n\\frac{1}{2}\n$$\n\n\\[\nx+y\n\\]'); assert.equal((html.match(/class="math(?: math-display)?"/g) || []).length, 4); assert.equal((html.match(/class="katex-mathml"/g) || []).length, 4); });
check('Malformed and unfinished LaTeX stays readable', () => { const {html} = render('bad $\\notacommand{x}$\n\n$$\nx +\n\n# Still visible\n\nAfter \\(unfinished'); assert.ok(html.includes('math-source')); assert.ok(html.includes('$$')); assert.ok(html.includes('Still visible')); assert.ok(html.includes('unfinished')); });
check('Multiline display math accepts delimiter-adjacent content and nested blocks', () => {
  const sources = [
    '$$x +\ny = 3$$', '\\[x +\ny = 3\\]',
    '> $$x +\n> y = 3$$', '> \\[x +\n> y = 3\\]',
    '- outer\n  - $$x +\n    y = 3$$', '- outer\n  - \\[x +\n    y = 3\\]'
  ];
  for (const source of sources) {
    const document = new JSDOM(render(source).html).window.document;
    assert.equal(document.querySelectorAll('.math-display .katex').length, 1, source);
    assert.ok(document.querySelector('annotation').textContent.includes('y = 3'), source);
  }
});
check('Unseparated signs and numbered expressions remain display math', () => {
  for (const expression of ['- x + y', '+ x', '* x', '1. x', '2) x']) {
    for (const [open, close] of [['$$', '$$'], ['\\[', '\\]']]) {
      const source = `${open}\n${expression}\n${close}`;
      const document = new JSDOM(render(source).html).window.document;
      assert.equal(document.querySelectorAll('.math-display .katex').length, 1, source);
      assert.ok(document.querySelector('annotation')?.textContent.includes(expression), source);
    }
  }
});
check('Unfinished display math preserves following Markdown blocks', () => {
  for (const opener of ['$$x +', '\\[x +', '$$', '\\[']) {
    const source = `${opener}\ny\n\n# Heading\n\n- first\n- second\n\n\`\`\`js\nconst x = 1;\n\`\`\`\n\n$$`;
    const document = new JSDOM(render(source).html).window.document;
    assert.equal(document.querySelectorAll('.math-display').length, 0, source);
    assert.equal(document.querySelector('h1')?.textContent, 'Heading', source);
    assert.equal(document.querySelectorAll('li').length, 2, source);
    assert.ok(document.querySelector('pre code.language-js'), source);
    assert.ok(document.body.textContent.includes(opener.replaceAll('\\', '')), source);
  }
});
check('Unfinished display math cannot capture a subsequent list or fenced code block', () => {
  for (const block of ['- first\n- second', '1. first\n2. second', '```js\nconst x = 1;\n```']) {
    const source = `$$\nx +\n\n${block}\n$$`;
    const document = new JSDOM(render(source).html).window.document;
    assert.equal(document.querySelectorAll('.math-display').length, 0, source);
    assert.ok(document.querySelector('ul, ol, pre code.language-js'), source);
  }
});
check('Unfinished math preserves subsequent tables, rules, quotes and independent formulas', () => {
  const blocks = [
    ['| A | B |\n| --- | --- |\n| one | two |', 'table'],
    ['---', 'hr'],
    ['>quote', 'blockquote'],
    ['> quote', 'blockquote']
  ];
  for (const [block, selector] of blocks) {
    const source = `$$x +\ny\n\n${block}\n\n$$z$$`;
    const document = new JSDOM(render(source).html).window.document;
    assert.ok(document.querySelector(selector), source);
    assert.equal(document.querySelectorAll('.math-display .katex').length, 1, source);
    assert.equal(document.querySelector('annotation')?.textContent, 'z', source);
    assert.ok(document.body.textContent.includes('$$x +'), source);
  }
  for (const formula of ['$$z$$', '\\[z\\]']) {
    for (const separator of ['\n', '\n\n']) {
      const source = `$$x +\ny${separator}${formula}`;
      const document = new JSDOM(render(source).html).window.document;
      assert.equal(document.querySelectorAll('.math-display .katex').length, 1, source);
      assert.equal(document.querySelector('annotation')?.textContent, 'z', source);
      assert.ok(document.body.textContent.includes('$$x +'), source);
    }
  }
});
check('Multiline math keeps ordinary blank-separated formula lines', () => {
  const source = '$$x +\n\ny = z$$';
  const document = new JSDOM(render(source).html).window.document;
  assert.equal(document.querySelectorAll('.math-display .katex').length, 1);
  assert.ok(document.querySelector('annotation')?.textContent.includes('y = z'));
});
check('Closed math fences render formulas and incomplete or invalid fences stay readable', () => {
  for (const source of ['```math\nx^2 + y^2\n```', '> ```math\n> x^2\n> ```', '- outer\n  - inner\n\n    ~~~math\n    x^2\n    ~~~']) {
    const document = new JSDOM(render(source).html).window.document;
    assert.equal(document.querySelectorAll('.math-display .katex').length, 1, source);
  }
  for (const language of ['tex', 'latex']) {
    const document = new JSDOM(render(`\`\`\`${language}\nx^2\n\`\`\``).html).window.document;
    assert.equal(document.querySelectorAll('.katex').length, 0);
    assert.ok(document.querySelector(`pre code.language-${language}`));
  }
  const unfinished = new JSDOM(render('```math\nx^2').html).window.document;
  assert.equal(unfinished.querySelectorAll('.katex').length, 0);
  assert.equal(unfinished.querySelector('pre code.language-math')?.textContent, 'x^2');
  const invalid = new JSDOM(render('```math\n\\notacommand{x}\n```').html).window.document;
  assert.ok(invalid.querySelector('.math-source')?.textContent.includes('\\notacommand{x}'));
  assert.equal(invalid.querySelectorAll('.katex').length, 0);
});
check('Single newlines preserve response lines within paragraphs, lists and quotes', () => {
  const source = '原文\r\n**Translation**\n\n- 一\n  说明\n- 二\n\n> A\n> B\n\n~~~\nA\nB\n~~~';
  const doc = new JSDOM(render(source).html).window.document;
  assert.equal(doc.querySelector('p').innerHTML, '原文<br><strong>Translation</strong>');
  assert.equal(doc.querySelectorAll('li').length, 2);
  assert.equal(doc.querySelector('li').innerHTML, '一<br>说明');
  assert.equal(doc.querySelector('blockquote p').innerHTML, 'A<br>B');
  assert.equal(doc.querySelector('pre code').textContent, 'A\nB\n');
});
check('Only plain br tags become hard line breaks outside code', () => {
  const source = '| Text |\n| --- |\n| first<br>second<BR/>third<br />fourth |\n\nplain<br>line\n\n`<br>`\n\n```html\n<br>\n```\n\n<br onclick="alert(1)"> <br class=x> <span>safe</span> <script>bad</script>';
  const document = new JSDOM(render(source).html).window.document;
  assert.equal(document.querySelectorAll('br').length, 4);
  assert.equal(document.querySelectorAll('td br').length, 3);
  assert.equal(document.querySelector('p code')?.textContent, '<br>');
  assert.equal(document.querySelector('pre code')?.textContent.trim(), '<br>');
  assert.ok(document.body.textContent.includes('<br onclick="alert(1)">'));
  assert.ok(document.body.textContent.includes('<br class=x>'));
  assert.equal(document.querySelectorAll('script,span:not(.hljs-tag,.hljs-name)').length, 0);
});
function assertFootnoteTargets(document) {
  const ids = [...document.querySelectorAll('[id]')].map(element => element.id);
  assert.equal(new Set(ids).size, ids.length, ids.join(', '));
  for (const reference of document.querySelectorAll('.footnote-ref a')) {
    assert.ok(document.getElementById(reference.getAttribute('href').slice(1))?.matches('.footnote-item'));
  }
  for (const backlink of document.querySelectorAll('.footnote-backref')) {
    assert.ok(document.getElementById(backlink.getAttribute('href').slice(1))?.closest('.footnote-ref'), backlink.outerHTML);
  }
}
check('Heading and footnote ids remain unique with reference and backlink targets', () => {
  const source = '# fn1\n\n# fnref1\n\n# fn2\n\n# fnref2\n\n# fn1-1\n\nref[^1] repeat[^1] inline^[inline footnote].\n\n[^1]: Footnote.\n\n    # fn1\n\n    More content.';
  const document = new JSDOM(render(source).html).window.document;
  assertFootnoteTargets(document);
  assert.ok(document.querySelector('li#fn1.footnote-item'));
  assert.ok(document.querySelector('li#fn2.footnote-item'));
  assert.equal(document.querySelectorAll('.footnote-ref').length, 3);
  assert.equal(document.querySelectorAll('.footnote-backref').length, 3);
  assert.equal(document.querySelector('h1').id, 'fn1-1');
});
check('Alert footnotes register once and every backlink reaches its own reference', () => {
  for (const source of [
    '> [!NOTE]  \n> Detail[^n].\n\n[^n]: Footnote.',
    '> [!NOTE]\t\n> Detail^[inline footnote].',
    '> [!TIP]\n> **Detail**[^n] and $x$[^n] with [link](https://example.com).\n\nOutside[^n].\n\n[^n]: Footnote.'
  ]) {
    const document = new JSDOM(render(source).html).window.document;
    assertFootnoteTargets(document);
    const references = [...document.querySelectorAll('.footnote-ref a')];
    const backlinks = [...document.querySelectorAll('.footnote-backref')];
    assert.equal(references.length, backlinks.length);
    for (const reference of references) assert.equal(backlinks.filter(link => link.getAttribute('href') === `#${reference.id}`).length, 1);
    assert.equal(document.body.textContent.includes('[!'), false);
    assert.equal(document.querySelectorAll('.markdown-alert br').length, 0);
  }
});
check('Currency avoids accidental math conversion', () => { const {html} = render('Cost $5 and $10, with math $x+1$ and $1 + 2$.'); assert.equal((html.match(/class="math"/g) || []).length, 2); assert.ok(html.includes('$5 and $10')); });
check('Mermaid closure and following Markdown retained', () => { const closed = render('```mermaid\ngraph TD\nA --> B\n```\n\n# Following'); assert.equal(closed.diagrams[0].closed, true); assert.ok(closed.html.includes('Following')); const open = render('```mermaid\ngraph TD\nA -->'); assert.equal(open.diagrams[0].closed, false); });
check('Mermaid fences close inside blockquotes and deep lists', () => { for (const text of ['> ```mermaid\n> graph TD\n> A --> B\n> ```', '- outer\n  - inner\n\n    ```mermaid\n    graph TD\n    A --> B\n    ```']) { const result = render(text); assert.equal(result.diagrams.length, 1); assert.equal(result.diagrams[0].closed, true); } });
check('Heading ids stay globally unique on suffix collisions', () => { const {html} = render('# A\n\n# A\n\n# A-1\n\n# A\n\n# A-1-1'); const ids = [...html.matchAll(/<h1 id="([^"]+)"/g)].map(item => item[1]); assert.equal(ids.length, 5); assert.equal(new Set(ids).size, 5); });
check('Heading anchor ids use visible inline text', () => { const {html} = render('# [API](https://example.com) usage\n\n# **Bold** and `code`\n\n# Escaped \\*star\\* &amp; text'); const ids = [...html.matchAll(/<h1 id="([^"]+)"/g)].map(item => item[1]); assert.deepEqual(ids, ['api-usage', 'bold-and-code', 'escaped-star-text']); });
check('Remote image preference preserves embedded images and escaped alt text', () => {
  const text = '![<em>remote</em>](https://external.test/a.png) ![http](http://external.test/b.png) ![local](data:image/png;base64,YQ==)';
  const blocked = new JSDOM(render(text, false).html).window.document;
  assert.deepEqual([...blocked.images].map(image => image.src), ['data:image/png;base64,YQ==']);
  assert.equal(blocked.querySelector('.image-fallback').textContent, '<em>remote</em>');
  assert.equal(blocked.querySelector('em'), null);
  for (const preference of [false, undefined, null, 1, 'true']) {
    assert.equal(render(text, preference).html, render(text, false).html);
  }
  assert.equal(new JSDOM(render(text, true).html).window.document.images.length, 3);
});
check('Link and image URL safety', () => {
  for (const bad of ['javascript:alert(1)', 'data:text/html;base64,YQ==', 'file:///tmp/image.png', 'data:image/svg+xml;base64,YQ==', 'https://example.com/\nx']) assert.equal(safeLink(bad), false, bad);
  assert.equal(safeLink('mailto:a@example.com'), true); assert.equal(safeLink('#heading'), true); assert.equal(safeLink('data:image/png;base64,YQ==', true), true);
  assert.equal(safeLink('data:image/svg+xml;base64,YQ==', true), false); assert.equal(safeLink('file:///tmp/image.png', true), false);
  const {html} = render('[bad](javascript:alert(1))\n\n![alt](file:///tmp/x)\n\n<img src=x onerror="alert(1)">\n\n![valid](https://example.com/a.png)', true);
  assert.ok(!html.includes('href="javascript:')); assert.ok(!html.includes('src="file:')); assert.ok(!html.includes('<img src=x')); assert.ok(html.includes('referrerpolicy="no-referrer"'));
});
check('Incremental incomplete Markdown remains parseable', () => {
  const text = '# Title\n\n**bold** [link](https://example.com)\n\n$$\nx^2\n$$\n\n```mermaid\ngraph TD\nA --> B\n```';
  for (let length = 0; length <= text.length; length++) assert.doesNotThrow(() => render(text.slice(0, length)));
});
check('Diagram sanitizer preserves real KaTeX HTML and MathML inside foreignObject', () => {
  const {window} = new JSDOM(''); const clean = createDiagramSanitizer(window);
  const formula = katex.renderToString('E=mc^2', {trust: false, output: 'htmlAndMathml'});
  const fragment = clean(`<svg xmlns="http://www.w3.org/2000/svg"><style>.label{color:red;fill:url(#arrow)}</style><defs><symbol id="actor"><path d="M0 0L1 1"/></symbol></defs><use href="#actor"/><foreignObject width="150" height="40"><div xmlns="http://www.w3.org/1999/xhtml">${formula}</div></foreignObject></svg>`);
  assert.equal(fragment.querySelectorAll('foreignObject .katex').length, 1);
  assert.equal(fragment.querySelectorAll('foreignObject .katex-html').length, 1);
  assert.ok(fragment.querySelectorAll('foreignObject math mi').length >= 3);
  assert.equal(fragment.querySelector('annotation').textContent, 'E=mc^2');
  assert.ok(fragment.querySelector('.katex-strut').getAttribute('style').includes('height:'));
  assert.ok(fragment.querySelector('style').textContent.includes('url(#arrow)'));
  assert.equal(fragment.querySelector('use').getAttribute('href'), '#actor');
});
check('Diagram sanitizer rejects active content and resource URLs across namespaces', () => {
  const {window} = new JSDOM(''); const clean = createDiagramSanitizer(window);
  const fragment = clean('<svg onload="alert(1)"><script>alert(1)</script><image href="https://external.test/a"/><use href="https://external.test/a"/><a href="javascript:alert(1)"><text onclick="alert(1)">safe</text></a><foreignObject><div xmlns="http://www.w3.org/1999/xhtml"><img src="https://external.test/a" onerror="alert(1)"><iframe src="https://external.test/a"></iframe><object data="https://external.test/a"></object><video src="https://external.test/a"></video><form><input autofocus></form><span style="color:green;background:url(https://external.test/a)" onclick="alert(1)">label</span></div></foreignObject></svg>');
  assert.equal(fragment.querySelectorAll('script,image,img,iframe,object,video,form,input').length, 0);
  assert.equal(fragment.querySelector('foreignObject span').textContent, 'label');
  assert.equal(fragment.querySelector('foreignObject span').getAttribute('style'), 'color:green');
  for (const element of fragment.querySelectorAll('*')) for (const attribute of element.attributes) {
    assert.ok(!/^on/i.test(attribute.name), attribute.name);
    assert.ok(!['src', 'srcset'].includes(attribute.name), attribute.name);
    if (['href', 'xlink:href'].includes(attribute.name)) assert.ok(attribute.value.startsWith('#'));
  }
});
check('Diagram CSS rejects escaped URLs, image-set, imports and opaque values', () => {
  const declarations = sanitizeDiagramCSS('height:1em;background:u\\72l(https://external.test/a);background-image:image-set("https://external.test/a" 1x);fill:url(#arrow);--external:url(https://external.test/a)');
  assert.ok(declarations.includes('height:1em')); assert.ok(declarations.includes('fill:url(#arrow)'));
  assert.ok(!declarations.includes('external.test')); assert.ok(!declarations.includes('background'));
  const stylesheet = sanitizeDiagramCSS('@import "https://external.test/a";@font-face{font-family:x;src:url(https://external.test/a)}.label{font-size:14px;background:url(data:image/png;base64,YQ==)}@media(max-width:500px){.label{color:red}}', 'stylesheet');
  assert.ok(stylesheet.includes('font-size:14px')); assert.ok(stylesheet.includes('@media')); assert.ok(stylesheet.includes('color:red'));
  assert.ok(!stylesheet.includes('@import')); assert.ok(!stylesheet.includes('@font-face')); assert.ok(!stylesheet.includes('external.test')); assert.ok(!stylesheet.includes('data:'));
});
check('SVG presentation attributes reject external CSS resources and keep local markers', () => {
  const {window} = new JSDOM(''); const clean = createDiagramSanitizer(window);
  const properties = ['fill', 'stroke', 'filter', 'clip-path', 'mask', 'cursor', 'marker', 'marker-start', 'marker-mid', 'marker-end'];
  for (const property of properties) {
    for (const value of ['url(https://external.test/a)', 'url(data:image/svg+xml;base64,YQ==)', 'u\\72l(https://external.test/a)', 'image-set("https://external.test/a" 1x)', 'url(#marker);stroke:red']) {
      const fragment = clean(`<svg><path ${property}='${value}' d="M0 0L1 1"/></svg>`);
      assert.equal(fragment.querySelector('path').hasAttribute(property), false, `${property}=${value}`);
    }
  }
  const fragment = clean('<svg><path fill="#fff" stroke="currentColor" marker-start="url(#arrow)" marker-mid="url(#arrow)" marker-end="url(#arrow)" clip-path="url(#clip)" filter="url(#shadow)" mask="url(#mask)"/></svg>');
  const path = fragment.querySelector('path'); assert.equal(path.getAttribute('fill'), '#fff'); assert.equal(path.getAttribute('stroke'), 'currentColor');
  for (const property of ['marker-start', 'marker-mid', 'marker-end']) assert.equal(path.getAttribute(property), 'url(#arrow)');
  assert.equal(path.getAttribute('clip-path'), 'url(#clip)'); assert.equal(path.getAttribute('filter'), 'url(#shadow)'); assert.equal(path.getAttribute('mask'), 'url(#mask)');
});
// Simulate a delayed or missing local script without fetching any resources.
const dom = new JSDOM('<!doctype html><main id="markdown-root"></main>', {runScripts: 'outside-only', pretendToBeVisual: true});
const {window} = dom;
window.ResizeObserver = class { observe() {} };
const bundle = await build({absWorkingDir: import.meta.dirname, entryPoints: ['sticky.mjs'], bundle: true, write: false});
window.eval(bundle.outputFiles[0].text);
const {sticky, document} = window;
check('Remote image policy is applied before updating the live Markdown document', () => {
  const text = '# sticky-local-images\n\n![visible alt](https://external.test/image.png)';
  sticky.render({text, allowsRemoteImages: true});
  assert.equal(sticky.inspect().images, 1);
  assert.equal(document.head.querySelector('#sticky-local-images'), null);
  sticky.render({text});
  assert.equal(sticky.inspect().images, 0);
  assert.ok(sticky.inspect().text.trim().endsWith('visible alt'));
  sticky.render({text, allowsRemoteImages: false});
  assert.equal(document.head.querySelectorAll('#sticky-local-images').length, 1);
  assert.equal(document.head.querySelector('#sticky-local-images').content, 'img-src data:');
});
check('Blocked and failed images follow the note language and preserve literal alt text', () => {
  const text = '![](https://external.test/a.png) ![<em>alt</em>](https://external.test/b.png)';
  for (const allowsRemoteImages of [false, true]) {
    for (const [language, fallback] of [['en', '[image]'], ['zh-CN', '[图片]'], ['zh-Hans', '[图片]'], ['en', '[image]'], [undefined, '[图片]']]) {
      sticky.render({text, language, allowsRemoteImages});
      assert.equal(document.images.length, allowsRemoteImages ? 2 : 0);
      for (const image of [...document.images]) image.dispatchEvent(new window.Event('error'));
      assert.equal(sticky.inspect().text.trim(), fallback + ' <em>alt</em>');
      assert.equal(document.querySelector('em'), null);
    }
  }
});
check('Selection follows the same result only, even if another result has identical text', () => {
  const text = 'same words in two tabs';
  sticky.render({text, documentID: 'one'});
  sticky.selectRange(5, 5);
  assert.equal(sticky.selection().text, 'words');
  sticky.render({text, documentID: 'two'});
  assert.equal(sticky.selection().text, '');
});
check('Changing remote image policy cannot select another copy of the same words', () => {
  const text = '![Word](https://external.test/image.png) Word';
  sticky.render({text, allowsRemoteImages: true});
  sticky.selectRange(1, 4);
  assert.equal(sticky.selection().text, 'Word');
  sticky.render({text, allowsRemoteImages: false});
  assert.equal(sticky.selection().text, '');
});
const tick = () => new Promise(resolve => setImmediate(resolve));
const fence = '~~~mermaid\ngraph TD\nA --> B';
sticky.render({text: fence});
await tick();
assert.equal(document.scripts.length, 0);
sticky.render({text: fence + '\n~~~'});
await tick();
assert.equal(document.scripts[0].getAttribute('src'), 'diagrams.js');
sticky.render({text: 'Newer **text**'});
document.scripts[0].onerror();
await tick();
assert.equal(sticky.inspect().text.trim(), 'Newer text');
const diagramTitles = [['en', 'Couldn’t render the diagram. Showing the source.'], ['zh-Hans', '无法渲染图表，已显示源码。']];
for (const [language, title] of diagramTitles) {
  sticky.render({text: fence + '\n~~~\n\n' + fence, language});
  await tick();
  document.scripts[0].onerror();
  await tick();
  check('Missing diagram script marks only closed fences in ' + language, () => {
    const diagrams = document.querySelectorAll('.diagram');
    assert.equal(diagrams[0].title, title);
    assert.equal(diagrams[1].title, '');
    assert.equal(sticky.inspect().diagramSources, 2);
    assert.match(sticky.inspect().text, /A --> B/);
  });
}
const diagrams = await build({absWorkingDir: import.meta.dirname, entryPoints: ['diagrams.mjs'], bundle: true, write: false});
sticky.render({text: '~~~mermaid\nsequenceDiagram\nA->>B: $$E=mc^2$$\n~~~\n\n~~~mermaid\nclassDiagram\nclass Energy["$$E=mc^2$$"]\n~~~'});
await tick();
window.eval(diagrams.outputFiles[0].text);
document.scripts[0].onload();
await tick();
check('Bundled Mermaid draws accessible math paths in sequence and class diagrams offline', () => {
  const svgs = document.querySelectorAll('.diagram-rendered svg');
  assert.equal(svgs.length, 2);
  for (const svg of svgs) {
    assert.ok(svg.querySelector('[role="math"][aria-label="E=mc^2"] path[d]'));
    assert.ok(!svg.textContent.includes('$$'));
    assert.ok(!svg.querySelector('foreignObject, script, image, iframe'));
  }
});
const colors = [];
for (const dark of [false, true]) {
  sticky.render({text: fence + '\n~~~', dark});
  await tick();
  const svg = document.querySelector('.diagram-rendered svg');
  colors.push(svg?.querySelector('.node rect')?.getAttribute('fill'));
}
check('Sanitized flowcharts retain distinct light and dark fills without CSS variables', () => {
  for (const color of colors) assert.match(color, /^#[a-f\d]{6}$/i);
  assert.notEqual(colors[0], colors[1]);
});
for (const [language, title] of diagramTitles) {
  sticky.render({text: '~~~mermaid\nnot a diagram\n~~~', language});
  await tick();
  check('Diagram errors keep source text and use the note language ' + language, () => {
    assert.equal(document.querySelector('.diagram-error').title, title);
    assert.match(sticky.inspect().text, /not a diagram/);
  });
}
check('Each visible line break contributes one newline to the native selection index', () => {
  sticky.render({text: '一\n二  \n三\\\n四<br>五'});
  assert.equal(sticky.inspect().text.trim(), '一\n二\n三\n四\n五');
});
check('Streaming selection keeps the same repeated fragment and clears removed content', () => {
  sticky.render({text: 'A word B word C'});
  sticky.selectRange(9, 4);
  sticky.render({text: 'Prefix A word B word C'});
  assert.equal(sticky.selection().location, 16);
  assert.equal(sticky.selection().text, 'word');
  sticky.render({text: 'Removed'});
  assert.equal(sticky.selection().length, 0);
});
window.close();
passed++;
console.log('PASS Mermaid loads only on closed fences and preserves source when unavailable');
console.log(`${passed} renderer checks passed; ${failed} failed`);
