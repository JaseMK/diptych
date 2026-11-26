"use strict";
// Run with: node --test Tests/js
// Selection mirroring in Split view (preview.js): source points <-> offsets, the block source text, and
// the alignment of rendered text with its source, which maps a selection in the page down to the word
// and character in the editor (and back). The DOM glue and the drawing are verified in the app.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const PREVIEW = path.join(__dirname, "..", "..", "Resources", "preview");
const read = (p) => fs.readFileSync(path.join(PREVIEW, p), "utf8");

function load() {
  const ctx = vm.createContext({ console });
  ctx.self = ctx;
  ctx.globalThis = ctx;
  for (const f of ["vendor/markdown-it.min.js", "vendor/markdown-it-footnote.min.js",
    "vendor/markdown-it-task-lists.min.js", "vendor/markdown-it-anchor.umd.js", "vendor/highlight.min.js"]) {
    vm.runInContext(read(f), ctx, { filename: f });
  }
  const module = { exports: {} };
  ctx.module = module;
  vm.runInContext(read("preview.js"), ctx, { filename: "preview.js" });
  const core = module.exports;
  const renderer = core.createRenderer({
    markdownit: ctx.markdownit, footnote: ctx.markdownitFootnote, taskLists: ctx.markdownitTaskLists,
    anchor: ctx.markdownItAnchor, hljs: ctx.hljs,
  });
  return { core, renderer };
}
const { core, renderer } = load();
const plain = (x) => JSON.parse(JSON.stringify(x));

// --- Points and offsets ---------------------------------------------------------------------------

test("source lines split on LF, CRLF and CR like LineIndex", () => {
  assert.deepEqual(plain(core.sourceLines("ab\ncd")), { starts: [0, 3], ends: [2, 5], length: 5 });
  assert.deepEqual(plain(core.sourceLines("a\r\nb\rc\n")), { starts: [0, 3, 5, 7], ends: [1, 4, 6, 7], length: 7 });
  assert.deepEqual(plain(core.sourceLines("")), { starts: [0], ends: [0], length: 0 });
});

test("points and offsets convert both ways, clamped to the text", () => {
  const lines = core.sourceLines("# Hi\n\ntext here\r\nend");
  assert.equal(core.offsetOfPoint(lines, 2, 5), 11);
  assert.deepEqual(plain(core.pointOfOffset(lines, 11)), { line: 2, column: 5 });
  // Columns stop at the end of a line's content, lines at the last line.
  assert.equal(core.offsetOfPoint(lines, 0, 99), 4);
  assert.equal(core.offsetOfPoint(lines, 99, 1), 18);
  assert.equal(core.offsetOfPoint(lines, -3, -3), 0);
  // An offset inside the CRLF belongs to the line it ends.
  assert.deepEqual(plain(core.pointOfOffset(lines, 16)), { line: 2, column: 9 });
  for (let o = 0; o <= lines.length; o++) {
    const pt = core.pointOfOffset(lines, o);
    if (o !== 16) assert.equal(core.offsetOfPoint(lines, pt.line, pt.column), o);
  }
});

test("a block's own lines leave out nested blocks", () => {
  assert.deepEqual(plain(core.ownLineRanges(2, 6, [])), [[2, 6]]);
  assert.deepEqual(plain(core.ownLineRanges(2, 6, [[3, 5]])), [[2, 3], [5, 6]]);
  assert.deepEqual(plain(core.ownLineRanges(2, 6, [[2, 4], [4, 6]])), [[2, 3]]); // all nested: keep the first line
  assert.deepEqual(plain(core.ownLineRanges(0, 9, [[5, 7], [1, 3]])), [[0, 1], [3, 5], [7, 9]]);
});

test("block source text keeps absolute offsets, joining lines with their terminators", () => {
  const src = "intro\n- item one\n  - nested\n- two\r\nlast";
  const lines = core.sourceLines(src);
  const bs = plain(core.blockSourceText(src, lines, [[1, 2], [3, 5]]));
  assert.equal(bs.text, "- item one\n- two\nlast");
  assert.equal(bs.pos.length, bs.text.length + 1);
  for (let i = 0; i < bs.text.length; i++) {
    if (bs.text[i] !== "\n") assert.equal(src[bs.pos[i]], bs.text[i]);
  }
  assert.equal(bs.pos[10], 16); // the "\n" after "item one" is that line's terminator
  assert.equal(bs.pos[16], 33); // the "\r" of the CRLF
  assert.equal(bs.pos[bs.text.length], src.length);
  assert.equal(core.blockIndexOfOffset(bs.pos, 34), 17); // inside the CRLF: the next line's start
  assert.equal(core.blockIndexOfOffset(bs.pos, 0), 0);
  // An empty block still has an end position.
  assert.deepEqual(plain(core.blockSourceText("a\n\nb", core.sourceLines("a\n\nb"), [[1, 2]])), { text: "", pos: [2] });
});

// --- Alignment ------------------------------------------------------------------------------------

/** The source text a selection of `word` (its n-th occurrence) in the rendered text maps to. */
function mapped(rendered, source, word, nth = 0) {
  const map = core.alignTexts(rendered, source);
  let at = -1;
  for (let k = 0; k <= nth; k++) at = rendered.indexOf(word, at + 1);
  assert.ok(at >= 0, `${word} not in ${rendered}`);
  const a = core.renderedToSource(map, at, false);
  const b = core.renderedToSource(map, at + word.length, true);
  return source.slice(a, b);
}

/** The rendered text a selection of `word` (its n-th occurrence) in the source maps to. */
function mappedBack(rendered, source, word, nth = 0) {
  const map = core.alignTexts(rendered, source);
  let at = -1;
  for (let k = 0; k <= nth; k++) at = source.indexOf(word, at + 1);
  const a = core.sourceToRendered(map, at, false);
  const b = core.sourceToRendered(map, at + word.length, true);
  return rendered.slice(a, b);
}

test("words map through emphasis, code, links and headings", () => {
  const cases = [
    ["Hello bold world", "Hello **bold** world", ["Hello", "bold", "world"]],
    ["an emphasised word", "an _emphasised_ word", ["emphasised", "word"]],
    ["call run() now", "call `run()` now", ["run()", "now"]],
    ["see the docs here", "see [the docs](https://example.com/the/docs/path) here", ["the docs", "here"]],
    ["Title", "## Title ##", ["Title"]],
    ["1*2*3", "1\\*2\\*3", ["2"]],
    ["quoted text\ncontinues", "> quoted text\n> continues", ["text", "continues"]],
    ["first item", "- first item", ["first", "item"]],
    ["cell one", "| cell | one |", ["cell", "one"]],
  ];
  for (const [rendered, source, words] of cases) {
    for (const w of words) assert.equal(mapped(rendered, source, w), w, `${w} in ${source}`);
    for (const w of words) assert.equal(mappedBack(rendered, source, w), w, `${w} back in ${source}`);
  }
});

test("entities map to their whole source", () => {
  const rendered = "a < b & c", source = "a &lt; b &amp; c";
  assert.equal(mapped(rendered, source, "<"), "&lt;");
  assert.equal(mapped(rendered, source, "&"), "&amp;");
  assert.equal(mapped(rendered, source, "< b &"), "&lt; b &amp;");
  assert.equal(mappedBack(rendered, source, "&lt;"), "<");
  assert.equal(mappedBack(rendered, source, "b"), "b");
});

test("repeated words map to the right occurrence", () => {
  const rendered = "the cat and the hat and the bat";
  const source = "the *cat* and the **hat** and the `bat`";
  const map = core.alignTexts(rendered, source);
  for (let nth = 0; nth < 3; nth++) {
    let r = -1, s = -1;
    for (let k = 0; k <= nth; k++) { r = rendered.indexOf("the", r + 1); s = source.indexOf("the", s + 1); }
    assert.equal(core.renderedToSource(map, r, false), s);
    assert.equal(core.sourceToRendered(map, s, false), r);
  }
});

test("text in a link target is skipped, not matched", () => {
  // "hi" also occurs in the URL; the visible "hi" must map to the one after it.
  const source = "[x](http://hi.example)hi";
  const map = core.alignTexts("xhi", source);
  assert.equal(core.renderedToSource(map, 1, false), source.lastIndexOf("hi"));
  assert.equal(mapped("see the docs", 'see [the docs](./the-docs.md "the docs") ', "docs"), "docs");
  assert.equal(mapped("an image here", "an ![image](here.png) here", "here"), "here");
  assert.equal(mapped("raw bold here", 'raw <b class="here">bold</b> here', "here"), "here");
});

test("matched indices strictly increase, and generated text stays unmatched", () => {
  const map = plain(core.alignTexts("Note: remember this", "remember this"));
  const matched = map.src.filter((x) => x >= 0);
  for (let i = 1; i < matched.length; i++) assert.ok(matched[i] > matched[i - 1]);
  // "remember this" still lands on itself.
  assert.equal(mapped("Note: remember this", "remember this", "remember"), "remember");
});

test("carets sit between the right characters", () => {
  const rendered = "foo bar", source = "**foo** bar";
  const map = core.alignTexts(rendered, source);
  // Rendered -> source.
  assert.equal(core.renderedToSource(map, 0, false), 2);      // |foo
  assert.equal(core.renderedToSource(map, 3, false), 5);      // foo| (before the closing **)
  assert.equal(core.renderedToSource(map, 4, false), 8);      // |bar
  assert.equal(core.renderedToSource(map, 7, false), 11);     // bar|
  // Source -> rendered: a caret inside markup goes to the nearest text.
  assert.equal(core.sourceToRendered(map, 0, false), 0);                     // |**foo
  assert.equal(core.sourceToRendered(map, 1, false), 0);                     // *|*foo
  assert.equal(core.sourceToRendered(map, 5, false), 3);                     // foo|**
  assert.equal(core.sourceToRendered(map, 7, false), 4);                     // foo**| bar
  assert.equal(core.sourceToRendered(map, 11, false), 7);                    // bar|
  assert.equal(core.sourceToRendered(map, 99, true), 7);
});

test("empty texts map to the block's start", () => {
  assert.equal(core.renderedToSource(core.alignTexts("", "$$x$$"), 0, false), 0);
  assert.equal(core.renderedToSource(core.alignTexts("", "$$x$$"), 0, true), 0);
  assert.equal(core.sourceToRendered(core.alignTexts("", "abc"), 2, false), 0);
  assert.equal(core.sourceToRendered(core.alignTexts("abc", ""), 0, false), 0);
});

test("code spans and escapes are literal, not markup", () => {
  // Masking HTML tags, link targets and entities must not reach inside code spans or escaped characters,
  // which markdown-it renders as they are.
  const cases = [
    ["Array<Int> is generic", "`Array<Int>` is generic", ["Int", "Array<Int>", "generic"]],
    ["a <div> tag", "a `<div>` tag", ["div", "<div>", "tag"]],
    ["fn Vec<T> here", "fn ``Vec<T>`` here", ["T", "Vec<T>", "here"]],
    ["x [a](b) y", "x `[a](b)` y", ["a", "b", "[a](b)", "y"]],
    ["see &amp; there", "see `&amp;` there", ["&amp;", "there"]],
    ["a <br> b", "a \\<br> b", ["br", "b"]],
    ["tag <b> stays", "tag \\<b\\> stays", ["b", "stays"]],
  ];
  for (const [rendered, source, words] of cases) {
    for (const w of words) {
      assert.equal(mapped(rendered, source, w), w, `${w} in ${source}`);
      // Selecting the word in the editor highlights it in the preview (not a caret).
      assert.equal(mappedBack(rendered, source, w), w, `${w} back in ${source}`);
    }
  }
  // Real tags and links outside code spans are still masked.
  const src = "x `Array` y [here](./here.md) here", ren = "x Array y here here";
  assert.equal(core.renderedToSource(core.alignTexts(ren, src), ren.lastIndexOf("here"), false), src.lastIndexOf("here"));
});

test("literal mask covers code span contents and escaped punctuation only", () => {
  const lit = (src) => Array.from(core.literalMask(src)).map((x, i) => (x ? src[i] : "")).join("");
  assert.equal(lit("a `<b>` c"), "<b>");
  assert.equal(lit("``a ` b`` and `c`"), "a ` bc");
  assert.equal(lit("unclosed `tick <b>"), "");
  assert.equal(lit("\\<x\\> \\a"), "<>"); // \a is not punctuation: no escape
  assert.equal(lit("\\`not code`"), "`"); // an escaped backtick opens nothing
});

test("code blocks align line by line, without indentation", () => {
  const fenced = "```js\nconst a = 1;\n  if (x) <b>\n```";
  const code = "const a = 1;\n  if (x) <b>\n";
  const map = core.alignTexts(code, fenced, { code: true });
  const at = (w) => core.renderedToSource(map, code.indexOf(w), false);
  assert.equal(at("<b>"), fenced.indexOf("<b>")); // literal: not masked as a tag
  assert.equal(at("if"), fenced.indexOf("if"));
  // Indented code: four spaces of indentation are not in the rendered text.
  const indented = "    let x = 1;\n    x += 2;";
  const imap = core.alignTexts("let x = 1;\nx += 2;\n", indented, { code: true });
  assert.equal(core.renderedToSource(imap, 11, false), indented.indexOf("x +="));
  assert.equal(core.sourceToRendered(imap, indented.indexOf("2;"), false), "let x = 1;\nx += ".length);
  // A fenced block inside a list item, with its indentation removed and a tilde fence.
  const inList = "  ~~~\n  echo hi\n  ~~~";
  const lmap = core.alignTexts("echo hi\n", inList, { code: true });
  assert.equal(core.renderedToSource(lmap, 5, false), inList.indexOf("hi"));
});

test("huge code blocks align fast enough for every keystroke", () => {
  const code = Array.from({ length: 30000 }, (_, i) => `let value${i} = ${i} * 2; // <tag> [x](y)`).join("\n");
  const source = "```js\n" + code + "\n```";
  assert.ok(source.length > 800 * 1024);
  const t0 = Date.now();
  const map = core.alignTexts(code + "\n", source, { code: true });
  const ms = Date.now() - t0;
  assert.ok(ms < 100, `took ${ms} ms`);
  const word = "value23456";
  assert.equal(core.renderedToSource(map, code.indexOf(word), false), source.indexOf(word));
  assert.equal(core.sourceToRendered(map, source.indexOf(word), false), code.indexOf(word));
});

// --- Against the real renderer ---------------------------------------------------------------------

/** Rendered text of HTML: tags dropped, the few entities markdown-it emits decoded. */
function textOf(html) {
  return html.replace(/<[^>]*>/g, "").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&amp;/g, "&");
}

test("every word of rendered blocks maps back to the same word in the source", () => {
  const docs = [
    "Some **bold**, some _italic_ and `code` with a [link](https://example.com/some/path \"title\").",
    "# A heading with `code`",
    "> [!NOTE]\n> Callout body with **strong** text\n> over two lines.",
    "- [ ] task item\n- [x] done item",
    "Line one  \nline two after a hard break, and an autolink https://example.com/x.",
    "Escapes: \\*not emphasis\\* and 5 &lt; 6 &amp; 7.",
    "| Name | Value |\n|------|------:|\n| alpha | 1 |\n| beta | 22 |",
    "```python\ndef greet(name):\n    return f\"hi {name}\"\n```",
    "Use `Array<Int>`, `<div>`, ``Vec<T>`` and `[a](b)`, or \\<br> and \\*stars\\* here.",
  ];
  for (const md of docs) {
    const lines = core.sourceLines(md);
    const html = renderer.renderBody(md, { rewrite: false });
    const rendered = textOf(html).replace(/^\s*Note\n/, ""); // the callout title is generated (left out in the page)
    const bs = core.blockSourceText(md, lines, [[0, lines.starts.length]]);
    const map = core.alignTexts(rendered, bs.text);
    const re = /[\p{L}\p{N}_]+/gu;
    let m;
    while ((m = re.exec(rendered))) {
      const a = core.renderedToSource(map, m.index, false);
      const b = core.renderedToSource(map, m.index + m[0].length, true);
      assert.equal(md.slice(bs.pos[a], bs.pos[b]), m[0], `"${m[0]}" in ${JSON.stringify(md)}`);
    }
  }
});
