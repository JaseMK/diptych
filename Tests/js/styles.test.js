"use strict";
// Run with: node --test Tests/js
// Preview styles (PLAN.md 11.1): the style id mapping, the <link> switching driven by a tiny fake DOM
// (Node has no DOM here), and the built-in style sheets' scoping. Real rendering is checked in the app.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const PREVIEW = path.join(__dirname, "..", "..", "Resources", "preview");
const read = (p) => fs.readFileSync(path.join(PREVIEW, p), "utf8");

function loadCore() {
  const ctx = vm.createContext({ console, setTimeout });
  ctx.self = ctx;
  ctx.globalThis = ctx;
  const module = { exports: {} };
  ctx.module = module;
  vm.runInContext(read("preview.js"), ctx, { filename: "preview.js" });
  return module.exports;
}
const core = loadCore();
const plain = (x) => JSON.parse(JSON.stringify(x));
const info = (s, v) => plain(core.styleInfo(s, v));

// --- Style ids ---------------------------------------------------------------------------------

test("built-in styles set data-style and load no sheet", () => {
  for (const s of ["github", "academic", "book"]) assert.deepEqual(info(s, 0), { attr: s, href: null });
});

test("user styles load from diptych://style with an encoded name and a cache-buster", () => {
  assert.deepEqual(info("user:Mine.css", 0), { attr: "user", href: "diptych://style/Mine.css?v=0" });
  assert.deepEqual(info("user:Night Reader #2.CSS", 3), { attr: "user", href: "diptych://style/Night%20Reader%20%232.CSS?v=3" });
});

test("unknown or unsafe styles are GitHub", () => {
  for (const s of [undefined, null, 7, "", "Academic", "user:", "user:.css", "user:.x.css", "user:a.txt", "user:a/b.css", "user:..\\a.css"]) {
    assert.deepEqual(info(s, 0), { attr: "github", href: null }, String(s));
  }
});

test("file name rule matches StyleCatalog.isUserStyleFileName", () => {
  assert.ok(core.isUserStyleFileName("a.css"));
  assert.ok(core.isUserStyleFileName("v1.2.CSS"));
  for (const n of [".css", ".hidden.css", "css", "a.css/", "a\0.css"]) assert.ok(!core.isUserStyleFileName(n), n);
});

// --- Fake DOM ----------------------------------------------------------------------------------

function fakeDocument() {
  const attrs = {};
  const head = {
    children: [],
    appendChild(el) { el.parent = head; head.children.push(el); return el; },
  };
  const doc = {
    head,
    documentElement: { setAttribute(k, v) { attrs[k] = v; }, getAttribute(k) { return attrs[k]; } },
    createElement(tag) {
      const a = {};
      const listeners = {};
      const el = {
        tag,
        setAttribute(k, v) { a[k] = String(v); },
        getAttribute(k) { return k in a ? a[k] : null; },
        removeAttribute(k) { delete a[k]; },
        addEventListener(type, fn) { (listeners[type] = listeners[type] || []).push(fn); },
        fire(type) { for (const fn of listeners[type] || []) fn(); },
        remove() { const i = head.children.indexOf(el); if (i >= 0) head.children.splice(i, 1); },
      };
      return el;
    },
  };
  return doc;
}

function setup() {
  const doc = fakeDocument();
  let layouts = 0;
  const switcher = core.createStyleSwitcher({ document: doc, onLayoutChange() { layouts++; }, setTimeout });
  const links = () => doc.head.children;
  return { doc, switcher, links, layouts: () => layouts };
}

test("a built-in style only sets data-style", async () => {
  const { doc, switcher, links } = setup();
  switcher.apply("academic");
  assert.equal(doc.documentElement.getAttribute("data-style"), "academic");
  assert.equal(links().length, 0);
  assert.equal(await switcher.whenLoaded(50), true);
});

test("a user style adds <link id=dt-user-style> last in head", async () => {
  const { doc, switcher, links, layouts } = setup();
  doc.head.appendChild(doc.createElement("base"));
  switcher.apply("user:Mine.css");
  assert.equal(doc.documentElement.getAttribute("data-style"), "user");
  const link = links()[links().length - 1];
  assert.equal(link.tag, "link");
  assert.equal(link.getAttribute("id"), "dt-user-style");
  assert.equal(link.getAttribute("rel"), "stylesheet");
  assert.equal(link.getAttribute("href"), "diptych://style/Mine.css?v=0");
  link.fire("load");
  assert.equal(await switcher.whenLoaded(50), true);
  assert.equal(layouts(), 1);
  // Applying the same settings again (width or colours changed) leaves the link alone.
  switcher.apply("user:Mine.css");
  assert.equal(links().length, 2);
  assert.equal(links()[1], link);
});

test("reload swaps in a fresh link and drops the old one only once it has loaded", async () => {
  const { switcher, links } = setup();
  switcher.apply("user:Mine.css");
  const first = links()[0];
  first.fire("load");
  switcher.reload();
  assert.equal(links().length, 2, "old sheet stays until the new one is in");
  const second = links()[1];
  assert.equal(second.getAttribute("href"), "diptych://style/Mine.css?v=1");
  assert.equal(second.getAttribute("id"), "dt-user-style");
  assert.equal(first.getAttribute("id"), null);
  second.fire("load");
  assert.deepEqual(links(), [second]);
  switcher.reload();
  links()[1].fire("load");
  assert.equal(links()[0].getAttribute("href"), "diptych://style/Mine.css?v=2");
});

test("a missing file fails to load: the old sheet goes and the page is GitHub-looking", async () => {
  const { switcher, links } = setup();
  switcher.apply("user:Gone.css");
  const pending = switcher.whenLoaded(1000);
  links()[0].fire("error");
  assert.equal(await pending, false);
  assert.equal(links().length, 1); // a failed link has no rules; it is replaced on the next reload
});

test("switching to a built-in style removes user links; reload then does nothing", () => {
  const { doc, switcher, links } = setup();
  switcher.apply("user:Mine.css");
  switcher.apply("book");
  assert.equal(links().length, 0);
  assert.equal(doc.documentElement.getAttribute("data-style"), "book");
  switcher.reload();
  assert.equal(links().length, 0);
});

test("switching between user styles replaces the sheet", () => {
  const { switcher, links } = setup();
  switcher.apply("user:A.css");
  links()[0].fire("load");
  switcher.apply("user:B.css");
  const b = links()[1];
  b.fire("load");
  assert.deepEqual(links().map((l) => l.getAttribute("href")), ["diptych://style/B.css?v=0"]);
  assert.equal(b.getAttribute("id"), "dt-user-style");
});

test("whenLoaded gives up after the timeout", async () => {
  const { switcher } = setup();
  switcher.apply("user:Slow.css");
  assert.equal(await switcher.whenLoaded(10), false);
});

// --- Built-in sheets and the page --------------------------------------------------------------

/** A selector list split on its top-level commas (not those inside :is(…) or :not(…)). */
function topLevelSelectors(list) {
  const out = [];
  let depth = 0, start = 0;
  for (let i = 0; i < list.length; i++) {
    const c = list[i];
    if (c === "(") depth++;
    else if (c === ")") depth--;
    else if (c === "," && depth === 0) { out.push(list.slice(start, i).trim()); start = i + 1; }
  }
  out.push(list.slice(start).trim());
  return out.filter(Boolean);
}

for (const id of ["academic", "book"]) {
  test(`styles/${id}.css scopes every rule by html[data-style="${id}"]`, () => {
    const css = read(`styles/${id}.css`).replace(/\/\*[\s\S]*?\*\//g, "");
    // Every selector list before a "{" (other than at-rules) must start each selector with the scope.
    const re = /([^{}]+)\{/g;
    let m, count = 0;
    while ((m = re.exec(css))) {
      const prelude = m[1].trim();
      if (prelude.startsWith("@")) continue;
      for (const s of topLevelSelectors(prelude)) {
        assert.ok(s.startsWith(`html[data-style="${id}"] `), `${id}: ${s}`);
        count++;
      }
    }
    assert.ok(count > 20, `${id}: found ${count} selectors`);
    // No hard-coded colours: themes come from the --color-* variables.
    assert.ok(!/#[0-9a-f]{3,8}\b/i.test(css), `${id}: hard-coded colour`);
  });
}

test("index.html loads the built-in styles after preview.css and allows diptych://style", () => {
  const html = read("index.html");
  const at = (s) => html.indexOf(s);
  assert.ok(at('href="preview.css"') < at('href="styles/academic.css"'));
  assert.ok(at('href="styles/book.css"') < at('href="print.css"'));
  assert.match(html, /style-src[^;]*diptych:\/\/style/);
});

test("Style default font adds no font rule; System, Serif and Monospaced do", () => {
  const css = read("preview.css");
  assert.ok(!/data-font="auto"\]\s*[^{]*\{/.test(css));
  for (const f of ["system", "serif", "mono"]) assert.match(css, new RegExp(`html\\[data-font="${f}"\\] #content\\.markdown-body`));
});
