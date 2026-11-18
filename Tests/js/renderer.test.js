"use strict";
// Run with: node --test Tests/js
// Loads the vendored UMD builds into a vm context (no DOM), then exercises the pure parts of
// preview.js. DOMPurify and scrolling are DOM-dependent and are verified in the real app.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const PREVIEW = path.join(__dirname, "..", "..", "Resources", "preview");
const read = (p) => fs.readFileSync(path.join(PREVIEW, p), "utf8");

function loadCore() {
  const ctx = vm.createContext({ console });
  ctx.self = ctx;
  ctx.globalThis = ctx;
  for (const f of [
    "vendor/markdown-it.min.js",
    "vendor/markdown-it-footnote.min.js",
    "vendor/markdown-it-task-lists.min.js",
    "vendor/markdown-it-anchor.umd.js",
    "vendor/highlight.min.js",
  ]) {
    vm.runInContext(read(f), ctx, { filename: f });
  }
  // preview.js in a context without `document`: only the pure helpers are set up.
  const module = { exports: {} };
  ctx.module = module;
  vm.runInContext(read("preview.js"), ctx, { filename: "preview.js" });
  const core = module.exports;
  const renderer = core.createRenderer({
    markdownit: ctx.markdownit,
    footnote: ctx.markdownitFootnote,
    taskLists: ctx.markdownitTaskLists,
    anchor: ctx.markdownItAnchor,
    hljs: ctx.hljs,
  });
  return { core, renderer, ctx };
}

const { core, renderer } = loadCore();
const body = (md, o) => renderer.renderBody(md, o);

test("vendored libraries load", () => {
  assert.equal(typeof renderer.md.render, "function");
  assert.ok(core.createRenderer && core.rewriteUrl);
});

test("line attributes on headings, paragraphs, lists, fences and tables", () => {
  const src = [
    "# Title", //                        0
    "", //                               1
    "A paragraph", //                    2
    "", //                               3
    "- one", //                          4
    "- two", //                          5
    "", //                               6
    "```js", //                          7
    "let a = 1;", //                     8
    "```", //                            9
    "", //                               10
    "| a | b |", //                     11
    "|---|---|", //                     12
    "| 1 | 2 |", //                     13
    "", //                               14
    "> quote", //                        15
    "", //                               16
    "---", //                            17
  ].join("\n");
  const html = body(src);
  assert.match(html, /<h1[^>]*data-line-start="0" data-line-end="1"/);
  assert.match(html, /<p data-line-start="2" data-line-end="3"/);
  assert.match(html, /<ul[^>]*data-line-start="4" data-line-end="7"/);
  assert.match(html, /<li[^>]*data-line-start="4" data-line-end="5"/);
  assert.match(html, /<li[^>]*data-line-start="5" data-line-end="7"/);
  assert.match(html, /<pre data-line-start="7" data-line-end="10"/);
  assert.match(html, /<table[^>]*data-line-start="11" data-line-end="14"/);
  assert.match(html, /<tr[^>]*data-line-start="13" data-line-end="14"/);
  assert.match(html, /<blockquote[^>]*data-line-start="15" data-line-end="16"/);
  assert.match(html, /<hr[^>]*data-line-start="17" data-line-end="18"/);
});

test("heading anchors use GitHub-style slugs", () => {
  const html = body("## Hello, World!\n\n## Hello, World!\n");
  assert.match(html, /id="hello-world"/);
  assert.match(html, /id="hello-world-1"/);
});

test("task lists, strikethrough, tables, footnotes render", () => {
  const html = body("- [x] done\n- [ ] todo\n\n~~gone~~\n\n| a |\n|---|\n| b |\n\nText[^1]\n\n[^1]: Note\n");
  assert.match(html, /task-list-item/);
  assert.match(html, /type="checkbox"/);
  assert.match(html, /disabled/);
  assert.match(html, /checked/);
  assert.match(html, /<s>gone<\/s>/);
  assert.match(html, /<table/);
  assert.match(html, /footnote-ref/);
  assert.match(html, /class="footnotes/);
});

test("fenced code is highlighted; unknown language is escaped plain text", () => {
  const html = body("```js\nconst x = 1 < 2;\n```\n\n```nosuchlang\n<b>\n```\n");
  assert.match(html, /<code class="hljs language-js">/);
  assert.match(html, /hljs-keyword/);
  assert.match(html, /<code class="language-nosuchlang">&lt;b&gt;/);
});

test("rewriteUrl rules", () => {
  const r = core.rewriteUrl;
  assert.equal(r("https://example.com/a.png"), "https://example.com/a.png");
  assert.equal(r("http://example.com/a.png"), "http://example.com/a.png");
  assert.equal(r("mailto:a@b.c"), "mailto:a@b.c");
  assert.equal(r("data:image/png;base64,AAAA"), "data:image/png;base64,AAAA");
  assert.equal(r("#section"), "#section");
  assert.equal(r("//cdn.example.com/x.js"), "//cdn.example.com/x.js");
  assert.equal(r("img/a.png"), "diptych://doc/img/a.png");
  assert.equal(r("./img/a b.png"), "diptych://doc/img/a%20b.png");
  assert.equal(r("../up.png"), "diptych://doc/%5E%5E/up.png");
  assert.equal(r("a/../../b c.png"), "diptych://doc/a/%5E%5E/%5E%5E/b%20c.png");
  assert.equal(r("other.md#frag"), "diptych://doc/other.md#frag");
  assert.equal(r("/Users/me/pic.png"), "diptych://file/Users/me/pic.png");
  assert.equal(r("file:///Users/me/pic.png"), "diptych://file/Users/me/pic.png");
  assert.equal(r("diptych://doc/x.png"), "diptych://doc/x.png");
});

test("images and links are rewritten in rendered output", () => {
  const html = body("![a](pics/a.png) ![b](/abs/b.png) ![c](file:///abs/c.png) ![d](https://x.test/d.png)\n\n[md](other.md) [web](https://x.test) [anchor](#top)");
  assert.match(html, /src="diptych:\/\/doc\/pics\/a\.png"/);
  assert.match(html, /src="diptych:\/\/file\/abs\/b\.png"/);
  assert.match(html, /src="diptych:\/\/file\/abs\/c\.png"/);
  assert.match(html, /src="https:\/\/x\.test\/d\.png"/);
  assert.match(html, /href="diptych:\/\/doc\/other\.md"/);
  assert.match(html, /href="https:\/\/x\.test"/);
  assert.match(html, /href="#top"/);
});

test("markdown javascript: links are not turned into links", () => {
  const html = body("[x](javascript:alert(1))");
  assert.doesNotMatch(html, /href="javascript:/i);
});

test("renderForExport keeps original URLs and drops data-line-*", () => {
  const out = renderer.renderForExport("---\ntitle: x\n---\n\n# T\n\n![a](pics/a.png) [l](other.md) ![c](/abs/c.png)\n\n```js\nlet a;\n```\n");
  assert.doesNotMatch(out, /data-line-/);
  assert.doesNotMatch(out, /diptych:/);
  assert.match(out, /src="pics\/a\.png"/);
  assert.match(out, /href="other\.md"/);
  assert.match(out, /src="\/abs\/c\.png"/);
  assert.match(out, /hljs-keyword/);
  assert.doesNotMatch(out, /front-matter/);
  assert.match(out, /<h1 id="t"/);
});

test("sanitiser hook is applied to rendered output", () => {
  const seen = [];
  const r = core.createRenderer({
    markdownit: loadCore().ctx.markdownit,
    sanitize: (h) => { seen.push(h); return h.replace(/<script[\s\S]*?<\/script>/g, ""); },
  });
  const out = r.renderBody("hi\n\n<script>alert(1)</script>\n");
  assert.equal(seen.length, 1);
  assert.doesNotMatch(out, /<script/);
});

test("front matter becomes a block and keeps later line numbers", () => {
  const html = body("---\ntitle: Hi\ntags: [a]\n---\n\n# Heading\n");
  assert.match(html, /<div class="front-matter front-matter-parsed" data-line-start="0" data-line-end="4">/);
  assert.match(html, /<h1[^>]*data-line-start="5" data-line-end="6"/);
  assert.doesNotMatch(html, /<hr/);
  // A leading thematic break that is not YAML stays a thematic break.
  const hr = body("---\n\nJust text\n\n---\n");
  assert.match(hr, /<hr/);
  assert.doesNotMatch(hr, /front-matter/);
});

test("showcase fixture renders without throwing and covers all lines", () => {
  const src = fs.readFileSync(path.join(__dirname, "..", "..", "Fixtures", "showcase.md"), "utf8");
  const html = body(src);
  assert.match(html, /<h1/);
  assert.match(html, /front-matter/);
  const total = src.split("\n").length;
  const starts = [...html.matchAll(/data-line-start="(\d+)"/g)].map((m) => Number(m[1]));
  assert.ok(starts.length > 30);
  assert.ok(Math.max(...starts) <= total);
});

// ---- scroll mapping --------------------------------------------------------------------------

function accessor(arr) {
  return {
    count: arr.length,
    start: (i) => arr[i].start,
    end: (i) => arr[i].end,
    top: (i) => arr[i].top,
    bottom: (i) => arr[i].bottom,
  };
}
const sample = accessor([
  { start: 2, end: 3, top: 100, bottom: 140 },  // heading, then blank line 3
  { start: 4, end: 8, top: 160, bottom: 360 },  // paragraph / list, 4 lines
  { start: 4, end: 5, top: 160, bottom: 210 },  // first item (same start, nested: later wins)
  { start: 5, end: 6, top: 210, bottom: 260 },
  { start: 10, end: 12, top: 400, bottom: 500 },
]);

test("lineToOffset interpolates within and between blocks", () => {
  const f = core.lineToOffset;
  assert.equal(f(sample, 0), 0);
  assert.equal(f(sample, 1), 50);               // before first block: linear from 0 to its top
  assert.equal(f(sample, 2), 100);              // block start
  assert.equal(f(sample, 2.5), 120);            // half-way down the 1-line heading box
  assert.equal(f(sample, 4), 160);
  assert.equal(f(sample, 5), 210);
  assert.equal(f(sample, 5.5), 235);
  assert.equal(f(sample, 12), 500);             // end of last block
  assert.equal(f(sample, 99), 500);             // clamped
  // gap after block 0 (end 3) up to next block start (4): bottom 140 -> next top 160
  assert.equal(f(sample, 3.5), 150);
});

test("offsetToLine inverts lineToOffset", () => {
  for (const line of [0.5, 1.25, 2, 2.5, 3.5, 4, 4.5, 5, 5.5, 7, 8, 9, 10, 11, 11.5]) {
    const y = core.lineToOffset(sample, line);
    const back = core.offsetToLine(sample, y);
    assert.ok(Math.abs(back - line) < 1e-6, `line ${line} -> y ${y} -> ${back}`);
  }
  assert.equal(core.offsetToLine(sample, -5), 0);
});

test("empty document maps to zero", () => {
  const empty = accessor([]);
  assert.equal(core.lineToOffset(empty, 10), 0);
  assert.equal(core.offsetToLine(empty, 10), 0);
});

test("monotonicIndices drops relocated footnote blocks so mapping stays correct", () => {
  const src = "# A\n\nText[^1]\n\n[^1]: Note\n\npara6\n\npara8\n\npara10\n";
  const html = body(src);
  const starts = [...html.matchAll(/data-line-start="(\d+)"/g)].map((m) => Number(m[1]));
  // markdown-it-footnote moves the definition (start 4) to the end of the DOM.
  assert.ok(starts.some((s, i) => i > 0 && s < starts[i - 1]), "fixture should be out of order: " + starts);
  const keep = core.monotonicIndices(starts);
  const filtered = keep.map((i) => starts[i]);
  for (let i = 1; i < filtered.length; i++) assert.ok(filtered[i] >= filtered[i - 1]);
  assert.ok(filtered.includes(10));
  const items = filtered.map((s, k) => ({ start: s, end: s + 1, top: k * 100, bottom: k * 100 + 80 }));
  const acc = accessor(items);
  const k = filtered.lastIndexOf(10);
  assert.equal(core.lineToOffset(acc, 10), k * 100);
});

test("countLines and reportLine (top / bottom / middle)", () => {
  assert.equal(core.countLines(""), 0);
  assert.equal(core.countLines("a"), 1);
  assert.equal(core.countLines("a\nb"), 2);
  assert.equal(core.countLines("a\nb\n"), 2);
  const b = sample;
  assert.equal(core.reportLine(b, 0, 600, 5000, 120), 0);
  assert.equal(core.reportLine(b, 4400, 600, 5000, 120), 120);
  assert.equal(core.reportLine(b, 4399, 600, 5000, 120), 120);
  assert.equal(core.reportLine(b, 160, 600, 5000, 120), core.offsetToLine(b, 160));
  assert.equal(core.reportLine(b, 100, 600, 500, 120), core.offsetToLine(b, 100)); // no overflow
});

test("rewriteSrcset rewrites each candidate and keeps descriptors", () => {
  const f = core.rewriteSrcset;
  assert.equal(f("a.png 1x, ../b.png 2x"), "diptych://doc/a.png 1x, diptych://doc/%5E%5E/b.png 2x");
  assert.equal(f("/abs/x.png 480w,https://e.com/i.png 800w"), "diptych://file/abs/x.png 480w, https://e.com/i.png 800w");
  assert.equal(f("img/one.png"), "diptych://doc/img/one.png");
  assert.equal(f("data:image/png;base64,AAA 1x"), "data:image/png;base64,AAA 1x");
  assert.equal(f("file:///tmp/a.png 2x"), "diptych://file/tmp/a.png 2x");
});

test("highlight cache is bounded and skips auto-detect for large documents", () => {
  const cache = renderer._hlCache;
  renderer.renderBody("```js\nlet x = 1;\n```\n");
  assert.ok(cache.has("js\u0000let x = 1;\n"));
  for (let i = 0; i < 2100; i++) renderer.renderBody("```js\nlet v" + i + " = 1;\n```\n");
  assert.ok(cache.size <= 2000);
  const code = "import os\ndef foo(a, b):\n    return a + b\n\nclass A:\n    pass\nprint(foo(1, 2))\n";
  const big = "```\n" + code + "```\n\n" + "x".repeat(210 * 1024);
  assert.doesNotMatch(renderer.renderBody(big), /hljs-keyword/);
  assert.match(renderer.renderBody("```\n" + code + "```\n"), /hljs-keyword/);
});
