"use strict";
// Run with: node --test Tests/js
// v1.1 features: callouts, front matter, maths, Mermaid placeholders. Pure parts only (no DOM).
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
  for (const f of [
    "vendor/markdown-it.min.js",
    "vendor/markdown-it-footnote.min.js",
    "vendor/markdown-it-task-lists.min.js",
    "vendor/markdown-it-anchor.umd.js",
    "vendor/highlight.min.js",
    "vendor/katex/katex.min.js",
    "vendor/markdown-it-texmath.min.js",
  ]) vm.runInContext(read(f), ctx, { filename: f });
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
    katex: ctx.katex,
    texmath: ctx.texmath,
  });
  return { core, renderer };
}

const { core, renderer } = load();
const body = (md, o) => renderer.renderBody(md, o);

// ---- Callouts -------------------------------------------------------------------------------------

for (const [marker, type, title] of [
  ["NOTE", "note", "Note"], ["TIP", "tip", "Tip"], ["IMPORTANT", "important", "Important"],
  ["WARNING", "warning", "Warning"], ["CAUTION", "caution", "Caution"],
]) {
  test(`callout [!${marker}]`, () => {
    const html = body(`> [!${marker}]\n> Body text.\n`);
    assert.match(html, new RegExp(`<blockquote class="callout callout-${type}" data-callout="${type}"`));
    assert.match(html, /data-line-start="0" data-line-end="2"/);
    assert.ok(html.includes(`<p class="callout-title"><svg`));
    assert.ok(html.includes(`</svg>${title}</p>`));
    assert.ok(html.includes("Body text."));
    assert.ok(!html.includes("[!"), "marker removed");
  });
}

test("callout marker is case-insensitive and may stand alone", () => {
  const html = body("> [!note]\n");
  assert.match(html, /callout-note/);
  assert.ok(!html.includes("<p>"), "no empty body paragraph");
});

test("callout keeps multiple paragraphs, inline markup and line numbers", () => {
  const html = body("para\n\n> [!WARNING]\n> **Careful** here\n>\n> Second\n");
  assert.match(html, /<blockquote class="callout callout-warning" data-callout="warning" data-line-start="2" data-line-end="6">/);
  assert.ok(html.includes("<strong>Careful</strong> here"));
  assert.ok(html.includes("Second"));
});

test("unknown or inline [!X] stays an ordinary blockquote", () => {
  for (const src of ["> [!UNKNOWN]\n> text\n", "> [!NOTE] same line\n", "> plain quote\n", "> text [!NOTE]\n"]) {
    const html = body(src);
    assert.ok(html.includes("<blockquote"), src);
    assert.ok(!html.includes("callout"), src);
  }
});

test("callouts nest inside lists", () => {
  const html = body("- item\n\n  > [!TIP]\n  > nested\n");
  assert.match(html, /callout-tip/);
});

test("callout in export has no data-line attributes", () => {
  const html = renderer.renderForExport("> [!NOTE]\n> hi\n");
  assert.ok(html.includes("callout-note"));
  assert.ok(!html.includes("data-line"));
});

// ---- Front matter ---------------------------------------------------------------------------------

test("front matter parses scalars, quotes, lists, block scalars and one nesting level", () => {
  const rows = core.parseFrontMatter([
    'title: "A: quoted title"', "author: Jane Doe # comment", "tags: [a, 'b c', \"d\"]", "draft: false",
    "summary: >", "  folded", "  text", "meta:", "  version: 1.1", "  channel: stable", "cats:", "  - x", "  - y",
    "flush:", "- p", "- q",
  ].join("\n"));
  const plain = JSON.parse(JSON.stringify(rows)); // vm realm objects have other prototypes
  const get = (k) => plain.find((r) => r.key === k).value;
  assert.equal(get("title"), "A: quoted title");
  assert.equal(get("author"), "Jane Doe");
  assert.deepEqual(get("tags"), { list: ["a", "b c", "d"] });
  assert.equal(get("draft"), "false");
  assert.equal(get("summary"), "folded text");
  assert.deepEqual(get("meta"), { map: [{ key: "version", value: "1.1" }, { key: "channel", value: "stable" }] });
  assert.deepEqual(get("cats"), { list: ["x", "y"] });
  assert.deepEqual(get("flush"), { list: ["p", "q"] });
});

test("front matter that cannot be parsed returns null", () => {
  assert.equal(core.parseFrontMatter("a:\n  b:\n    c: deep"), null);   // two levels of nesting
  assert.equal(core.parseFrontMatter("a: &anchor x"), null);
  assert.equal(core.parseFrontMatter("a: {x: 1}"), null);
  assert.equal(core.parseFrontMatter("just text"), null);
  assert.equal(core.parseFrontMatter("a: 'unterminated"), null);
  assert.equal(core.parseFrontMatter("a:\n\t- tab"), null);
  assert.equal(core.parseFrontMatter("list:\n  - k: v"), null);          // list of maps
});

test("front matter renders as a table with line attributes", () => {
  const html = body("---\ntitle: Hello\ntags: [x, y]\nmeta:\n  a: 1\n---\n\n# Doc\n");
  assert.match(html, /<div class="front-matter front-matter-parsed" data-line-start="0" data-line-end="6">/);
  assert.ok(html.includes('<table class="front-matter-table">'));
  assert.ok(html.includes('<th scope="row">title</th><td>Hello</td>'));
  assert.ok(html.includes('<span class="fm-tag">x</span>'));
  assert.ok(html.includes('<table class="fm-nested">'));
  assert.match(html, /<h1[^>]*data-line-start="7"/); // later lines keep their numbers
});

test("front matter values are escaped", () => {
  const html = body("---\nk: <img src=x onerror=alert(1)>\n---\n");
  assert.ok(!html.includes("<img"));
  assert.ok(html.includes("&lt;img"));
});

test("unparseable front matter falls back to the highlighted block", () => {
  const html = body("---\na:\n  b:\n    c: deep\n---\n\ntext\n");
  assert.ok(html.includes('<div class="front-matter" data-line-start="0" data-line-end="5"><pre><code'));
  assert.ok(!html.includes("front-matter-table"));
});

test("front matter is left out of export", () => {
  const html = renderer.renderForExport("---\ntitle: x\n---\n\nbody\n");
  assert.ok(!html.includes("front-matter"));
});

// ---- Maths ----------------------------------------------------------------------------------------

test("inline maths renders KaTeX HTML and MathML in the preview", () => {
  const html = body("Energy $E = mc^2$ here.");
  assert.ok(html.includes('<span class="katex">'));
  assert.ok(html.includes('<span class="katex-mathml"><math'));
  assert.ok(html.includes('<span class="katex-html"'));
});

test("display maths ($$ block) keeps data-line-start/end", () => {
  const html = body("para\n\n$$\n\\frac{a}{b}\n$$\n");
  assert.match(html, /<div class="math-block" data-line-start="2" data-line-end="5">/);
  assert.ok(html.includes("katex-display"));
});

test("```math fence is display maths", () => {
  const html = body("```math\n\\sqrt{x}\n```\n");
  assert.match(html, /<div class="math-block" data-line-start="0" data-line-end="3">/);
  assert.ok(html.includes("katex-display"));
  assert.ok(!html.includes("<pre"));
});

test("maths with an equation number", () => {
  const html = body("$$ x = 1 $$ (1)\n");
  assert.ok(html.includes('<span class="eqno">(1)</span>'));
});

test("prices and lone dollar signs stay text", () => {
  const html = body("It costs $5 and also $10 total.");
  assert.ok(!html.includes("katex"));
  assert.ok(html.includes("$5 and also $10"));
});

test("invalid maths shows KaTeX's error output instead of throwing", () => {
  const html = body("$\\badcommand{x}$");
  assert.ok(html.includes("katex-error") || html.includes("badcommand"));
});

test("export maths is MathML only (no fonts or CSS needed)", () => {
  const html = renderer.renderForExport("Inline $a^2+b^2=c^2$\n\n$$\\int_0^1 x\\,dx$$\n");
  assert.ok(html.includes("<math"));
  assert.ok(!html.includes("katex-html"));
  assert.ok(!html.includes("<annotation") && !html.includes("<semantics"), "TeX annotation dropped");
});

test("maths output mode does not leak between export and preview", () => {
  renderer.renderForExport("$x$");
  assert.ok(body("$x$").includes("katex-html"));
});

test("maths inside code is left alone", () => {
  const html = body("`$a$` and\n\n```\n$$b$$\n```\n");
  assert.ok(!html.includes("katex"));
});

// ---- Mermaid placeholders -------------------------------------------------------------------------

test("mermaid fence becomes a placeholder with the escaped source", () => {
  const html = body("text\n\n```mermaid\ngraph TD\n  A-->B & C\n```\n");
  assert.match(html, /<div class="mermaid-block" data-line-start="2" data-line-end="6"><pre class="mermaid-source"><code>graph TD\n  A--&gt;B &amp; C\n<\/code><\/pre><\/div>/);
  assert.ok(!html.includes("hljs"));
});

test("mermaid placeholder in export has no line attributes", () => {
  const html = renderer.renderForExport("```mermaid\ngraph TD\n A-->B\n```\n");
  assert.ok(html.includes('<div class="mermaid-block"><pre class="mermaid-source">'));
  assert.ok(!html.includes("data-line"));
});

test("other fences are untouched", () => {
  const html = body("```js\nlet a;\n```\n\n```mermaidish\nx\n```\n");
  assert.ok(html.includes("language-js"));
  assert.ok(!html.includes("mermaid-block"));
});

// ---- Sample document ------------------------------------------------------------------------------

test("sample document renders every v1.1 feature", () => {
  const src = fs.readFileSync(path.join(__dirname, "v11-sample.md"), "utf8");
  const html = body(src);
  assert.ok(html.includes("front-matter-table"));
  assert.equal((html.match(/class="callout callout-/g) || []).length, 5);
  assert.ok(/<blockquote data-line/.test(html), "unknown marker kept as a plain blockquote");
  assert.equal((html.match(/class="mermaid-block"/g) || []).length, 3);
  assert.equal((html.match(/class="math-block"/g) || []).length, 2);
  assert.ok(html.includes("costs of $5 and $10"));
});
