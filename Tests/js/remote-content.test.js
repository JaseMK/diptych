"use strict";
// Run with: node --test Tests/js
// Remote content blocking (PLAN.md 11.2): the page counts the remote URLs it references after each
// render. Pure parts only; the counting runs on a tiny fake DOM built from the rendered HTML (Node has
// no DOM here). The blocking itself (a WKContentRuleList) and the placeholders are verified in the app.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const ROOT = path.join(__dirname, "..", "..");
const PREVIEW = path.join(ROOT, "Resources", "preview");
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
  });
  return { core, renderer };
}

const { core, renderer } = load();
const plain = (x) => JSON.parse(JSON.stringify(x));

/** A fake element: nodeName plus getAttribute over a plain object. */
const el = (nodeName, attrs) => ({ nodeName, getAttribute: (k) => (k in attrs ? attrs[k] : null) });

/** A fake root whose querySelectorAll returns the img/source/video/audio tags found in `html`. */
function fakeRoot(html) {
  const decode = (s) => s.replace(/&amp;/g, "&").replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">");
  const els = [];
  const tagRe = /<(img|source|video|audio)\b([^>]*)>/gi;
  let m;
  while ((m = tagRe.exec(html))) {
    const attrs = {};
    const attrRe = /([a-z-]+)\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+))/gi;
    let a;
    while ((a = attrRe.exec(m[2]))) attrs[a[1].toLowerCase()] = decode(a[3] ?? a[4] ?? a[5] ?? "");
    els.push(el(m[1].toUpperCase(), attrs));
  }
  return {
    querySelectorAll(selector) {
      assert.equal(selector, "img, source, video, audio");
      return els;
    },
  };
}

test("remote URLs: http and https, any case, leading spaces; not protocol-relative", () => {
  for (const u of ["http://a.example/x.png", "https://a.example/x.png", "HTTPS://A.EXAMPLE/X.PNG", "  https://a.example/"]) {
    assert.equal(core.isRemoteUrl(u), true, u);
  }
  for (const u of ["//cdn.example/x.png", "diptych://doc/x.png", "diptych://file/Users/me/x.png", "images/x.png", "/abs/x.png", "data:image/png;base64,AAAA", "file:///x.png", "#top", "", null, undefined]) {
    assert.equal(core.isRemoteUrl(u), false, String(u));
  }
});

test("srcset URLs without descriptors", () => {
  assert.deepEqual(plain(core.srcsetUrls("a.png 1x, https://b.example/b.png 2x")), ["a.png", "https://b.example/b.png"]);
  assert.deepEqual(plain(core.srcsetUrls("https://a.example/a.png, https://b.example/b.png 480w")), ["https://a.example/a.png", "https://b.example/b.png"]);
  // As in the HTML spec (and rewriteSrcset), a URL runs to whitespace; only trailing commas end it.
  assert.deepEqual(plain(core.srcsetUrls("https://a.example/a.png,, b.png")), ["https://a.example/a.png", "b.png"]);
  assert.deepEqual(plain(core.srcsetUrls("https://a.example/x,y.png 2x")), ["https://a.example/x,y.png"]);
  assert.deepEqual(plain(core.srcsetUrls("  one.png  ")), ["one.png"]);
  assert.deepEqual(plain(core.srcsetUrls("")), []);
  assert.deepEqual(plain(core.srcsetUrls(null)), []);
});

test("remote URLs of each element kind and attribute", () => {
  assert.deepEqual(plain(core.remoteUrlsOf(el("IMG", { src: "https://a.example/a.png" }))), ["https://a.example/a.png"]);
  assert.deepEqual(plain(core.remoteUrlsOf(el("IMG", { src: "diptych://doc/a.png", srcset: "https://a.example/a2.png 2x, local.png 3x" }))), ["https://a.example/a2.png"]);
  assert.deepEqual(plain(core.remoteUrlsOf(el("SOURCE", { srcset: "//cdn.example/s.webp", src: "http://a.example/s.mp4" }))), ["http://a.example/s.mp4"]);
  assert.deepEqual(plain(core.remoteUrlsOf(el("VIDEO", { poster: "https://a.example/p.jpg", src: "https://a.example/v.mp4" }))), ["https://a.example/p.jpg", "https://a.example/v.mp4"]);
  assert.deepEqual(plain(core.remoteUrlsOf(el("AUDIO", { src: "https://a.example/a.mp3" }))), ["https://a.example/a.mp3"]);
  // Only the listed attributes count: audio has no poster, links are not loaded.
  assert.deepEqual(plain(core.remoteUrlsOf(el("AUDIO", { poster: "https://a.example/p.jpg" }))), []);
  assert.deepEqual(plain(core.remoteUrlsOf(el("A", { href: "https://a.example/" }))), []);
  assert.deepEqual(plain(core.remoteUrlsOf(el("IMG", {}))), []);
});

test("countRemoteContent on rendered Markdown", () => {
  const md = [
    "# Remote",
    "",
    "![logo](https://example.com/logo.png) and ![local](images/local.png)",
    "",
    "[a link](https://example.com/) is not content.",
    "",
    "![relative proto](//cdn.example.com/x.png)",
    "",
    '<img src="http://example.com/raw.png" srcset="http://example.com/raw@2x.png 2x" alt="raw">',
    "",
    "```",
    "![in code](https://example.com/not-an-image.png)",
    "```",
  ].join("\n");
  const html = renderer.renderBody(md);
  // http(s) URLs are left as they are by the renderer (only local ones are rewritten to diptych:).
  assert.match(html, /src="https:\/\/example\.com\/logo\.png"/);
  assert.match(html, /src="diptych:\/\/doc\/images\/local\.png"/);
  assert.equal(core.countRemoteContent(fakeRoot(html)), 3);   // logo, raw src, raw srcset
});

test("a document without remote content counts zero", () => {
  const html = renderer.renderBody("# Local\n\n![a](a.png)\n\n![b](file:///tmp/b.png)\n\n![c](data:image/png;base64,AAAA)\n");
  assert.equal(core.countRemoteContent(fakeRoot(html)), 0);
});

test("the remote-images fixture has remote content to block", () => {
  const md = fs.readFileSync(path.join(ROOT, "Fixtures", "remote-images.md"), "utf8");
  const n = core.countRemoteContent(fakeRoot(renderer.renderBody(md)));
  assert.ok(n >= 5, "expected several remote URLs, got " + n);
});
