"use strict";
// Run with: node --test Tests/js
// Marp slides (issue #4): the trigger, each slide's source lines, remote URLs in CSS, and the slide
// renderer's offline configuration. Pure parts only; the page itself (sanitising, Marp's runtime,
// scroll sync, find) is verified in the app.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const ROOT = path.join(__dirname, "..", "..");
const PREVIEW = path.join(ROOT, "Resources", "preview");
const read = (p) => fs.readFileSync(path.join(PREVIEW, p), "utf8");

function load() {
  // Marp's bundle includes its browser runtime, which needs these two names when it loads.
  const ctx = vm.createContext({ console, HTMLElement: class {}, customElements: { define() {} } });
  ctx.self = ctx;
  ctx.globalThis = ctx;
  vm.runInContext(read("vendor/marp/marp.bundle.js") + "\n;self.MarpCore = MarpCore;", ctx, { filename: "marp.bundle.js" });
  const module = { exports: {} };
  ctx.module = module;
  vm.runInContext(read("preview.js"), ctx, { filename: "preview.js" });
  return { core: module.exports, MarpCore: ctx.MarpCore };
}

const { core, MarpCore } = load();
const plain = (x) => JSON.parse(JSON.stringify(x));

test("marp: true in the front matter is the only trigger", () => {
  const yes = [
    "---\nmarp: true\n---\n# A",
    "---\ntitle: x\nmarp: true\ntheme: gaia\n---\n# A",
    "---\r\nmarp: true\r\n---\r\n# A",
    "---\nmarp:   true   # a deck\n---\n",
    "---\nmarp: True\n---\n",
  ];
  const no = [
    "# A\n\nmarp: true\n",
    "---\nmarp: false\n---\n# A",
    "---\ntitle: x\n---\n# A",
    "---\nmarpit: true\n---\n",
    "---\nnested:\n  marp: true\n---\n",
    "---\nmarp: truely\n---\n",
    "",
  ];
  for (const s of yes) assert.equal(core.isMarpDeck(s), true, JSON.stringify(s));
  for (const s of no) assert.equal(core.isMarpDeck(s), false, JSON.stringify(s));
});

test("slide line ranges are contiguous and end at the last line", () => {
  assert.deepEqual(plain(core.slideLineRanges([0, 13, 23], 30)), [[0, 13], [13, 23], [23, 30]]);
  assert.deepEqual(plain(core.slideLineRanges([0], 1)), [[0, 1]]);
  assert.deepEqual(plain(core.slideLineRanges([0, 5], 5)), [[0, 5], [5, 6]]);
  assert.deepEqual(plain(core.slideLineRanges([], 10)), []);
});

test("cssRemoteUrls finds http(s) url() and @import values only", () => {
  const css = `a{background-image:url("https://x.org/a.png")} b{background:url(img/b.png)}
    c{background:url('http://y.org/c.jpg')} @import "https://fonts.example/css"; d{background:url(data:image/png;base64,AA)}`;
  assert.deepEqual(plain(core.cssRemoteUrls(css)), ["https://x.org/a.png", "http://y.org/c.jpg", "https://fonts.example/css"]);
  assert.deepEqual(plain(core.cssRemoteUrls("")), []);
  assert.deepEqual(plain(core.cssRemoteUrls(null)), []);
});

const DECK = [
  "---",            // 0
  "marp: true",     // 1
  "theme: gaia",    // 2
  "---",            // 3
  "",               // 4
  "# One :smile:",  // 5
  "",               // 6
  "---",            // 7
  "",               // 8
  "## Two",         // 9
  "",               // 10
  "![bg](https://example.com/a.png)", // 11
  "",               // 12
  "---",            // 13
  "",               // 14
  "$E=mc^2$",       // 15
].join("\n");

test("the slide renderer reports where each slide starts", () => {
  const r = core.createSlideRenderer({ Marp: MarpCore.Marp, katexFontPath: "fonts/" });
  const out = r.render(DECK);
  assert.deepEqual(plain(out.starts), [0, 7, 13]);
  assert.equal((out.html.match(/<svg data-marpit-svg/g) || []).length, 3);
  assert.deepEqual(plain(core.slideLineRanges(out.starts, core.countLines(DECK))), [[0, 7], [7, 13], [13, 16]]);
});

test("the slide renderer needs no network", () => {
  const r = core.createSlideRenderer({ Marp: MarpCore.Marp, katexFontPath: "fonts/" });
  const out = r.render(DECK);
  assert.doesNotMatch(out.css, /@import/, "the gaia theme's web fonts are removed");
  assert.doesNotMatch(out.html, /<script/, "no inline runtime: the page runs the vendored one");
  assert.doesNotMatch(out.html, /twemoji|cdn\.jsdelivr/, "native emoji, not Twemoji images");
  assert.match(out.html, /😄/);
  assert.match(out.html, /<mjx-container/, "maths as MathJax SVG (Marp's default)");
  // The only remote URL is the author's own background image.
  const remote = core.cssRemoteUrls(out.html.replace(/&quot;/g, '"')).concat(core.cssRemoteUrls(out.css));
  assert.deepEqual(plain(remote), ["https://example.com/a.png"]);
});

test("math: katex decks take the KaTeX fonts from the app", () => {
  const r = core.createSlideRenderer({ Marp: MarpCore.Marp, katexFontPath: "diptych://app/vendor/katex/fonts/" });
  const out = r.render("---\nmarp: true\nmath: katex\n---\n\n$x^2$\n");
  assert.match(out.html, /class="katex"/);
  assert.match(out.css, /url\(['"]?diptych:\/\/app\/vendor\/katex\/fonts\/KaTeX_Main-Regular\.woff2/);
  assert.deepEqual(plain(core.cssRemoteUrls(out.css)), []);
});

test("Marp's own HTML filter keeps scripts and event handlers out", () => {
  const r = core.createSlideRenderer({ Marp: MarpCore.Marp, katexFontPath: "fonts/" });
  const out = r.render('---\nmarp: true\n---\n\n<script>alert(1)</script>\n\n<img src="x" onerror="alert(2)">\n');
  assert.doesNotMatch(out.html, /<script/);
  assert.doesNotMatch(out.html, /onerror/);
});

test("cssUrls finds every url() and @import value", () => {
  const css = `a{background:url("img/a.png")} b{background:url(https://x.org/b.png)} @import 'local.css';`;
  assert.deepEqual(plain(core.cssUrls(css)), ["img/a.png", "https://x.org/b.png", "local.css"]);
  assert.deepEqual(plain(core.cssUrls("color: red")), []);
});

test("slide size comes from the slide's viewBox", () => {
  assert.deepEqual(plain(core.slideSizeOf("0 0 1280 720")), { width: 1280, height: 720 });
  assert.deepEqual(plain(core.slideSizeOf("0,0,960,720")), { width: 960, height: 720 });
  assert.equal(core.slideSizeOf(""), null);
  assert.equal(core.slideSizeOf("0 0 0 720"), null);
  assert.equal(core.slideSizeOf(null), null);
  const r = core.createSlideRenderer({ Marp: MarpCore.Marp, katexFontPath: "fonts/" });
  const box = (md) => /viewBox="([^"]*)"/.exec(r.render(md).html)[1];
  assert.deepEqual(plain(core.slideSizeOf(box("---\nmarp: true\n---\n# A\n"))), { width: 1280, height: 720 });
  assert.deepEqual(plain(core.slideSizeOf(box("---\nmarp: true\nsize: 4:3\n---\n# A\n"))), { width: 960, height: 720 });
});
