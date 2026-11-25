"use strict";
// Run with: node --test Tests/js
// Find in the preview (PLAN.md 10.3): the pure matcher, and the DOM layer driven by a tiny fake DOM
// (Node has no DOM here). Real highlighting and scrolling are verified in the app.
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const PREVIEW = path.join(__dirname, "..", "..", "Resources", "preview");

function loadCore() {
  const ctx = vm.createContext({ console });
  ctx.self = ctx;
  ctx.globalThis = ctx;
  const module = { exports: {} };
  ctx.module = module;
  vm.runInContext(fs.readFileSync(path.join(PREVIEW, "preview.js"), "utf8"), ctx, { filename: "preview.js" });
  return module.exports;
}
// The core runs in its own vm realm: copy results into this one so deepEqual compares plain values.
const plain = (x) => JSON.parse(JSON.stringify(x));
const core = loadCore();
const findInSegments = (...args) => plain(core.findInSegments(...args));
const createFinder = (env) => {
  const f = core.createFinder(env);
  const wrap = (name) => (...args) => plain(f[name](...args));
  return {
    find: wrap("find"), step: wrap("step"), refresh: wrap("refresh"), status: wrap("status"),
    clear: () => f.clear(), suspend: () => f.suspend(), resume: () => f.resume(),
    get active() { return f.active; },
  };
};

// --- Pure matcher ------------------------------------------------------------------------------

const seg = (text, group) => ({ text, group });
const G = {};

test("case-insensitive by default, case-sensitive on request", () => {
  const segs = [seg("Hello hello HELLO", G)];
  assert.equal(findInSegments(segs, "hello").length, 3);
  assert.equal(findInSegments(segs, "hello", { caseSensitive: true }).length, 1);
  assert.deepEqual(findInSegments(segs, "HELLO", { caseSensitive: true }), [{ s0: 0, o0: 12, s1: 0, o1: 17 }]);
});

test("empty and whitespace-only queries find nothing", () => {
  assert.deepEqual(findInSegments([seg("abc", G)], ""), []);
  assert.deepEqual(findInSegments([seg("abc", G)], "   "), []);
});

test("matches span inline segments of one group but not two groups", () => {
  const a = {};
  const b = {};
  const segs = [seg("Hel", a), seg("lo wor", a), seg("ld", a), seg("lo", b)];
  assert.deepEqual(findInSegments(segs, "hello world"), [{ s0: 0, o0: 0, s1: 2, o1: 2 }]);
  // "world" + "lo" in another block must not join into "worldlo".
  assert.equal(findInSegments(segs, "worldlo").length, 0);
});

test("whitespace runs and soft line breaks match a single space", () => {
  const segs = [seg("a quick\n  brown fox", G)];
  const m = findInSegments(segs, "quick   brown");
  assert.deepEqual(m, [{ s0: 0, o0: 2, s1: 0, o1: 15 }]);
});

test("matches do not overlap", () => {
  assert.equal(findInSegments([seg("aaaa", G)], "aa").length, 2);
});

test("the limit caps the result", () => {
  assert.equal(findInSegments([seg("a".repeat(50), G)], "a", { limit: 7 }).length, 7);
});

test("offsets stay valid for characters whose lower case is longer", () => {
  // "İ".toLowerCase() is two code units; the matcher must not shift later offsets.
  const m = findInSegments([seg("İx x", G)], "x");
  assert.deepEqual(m.map((x) => x.o0), [1, 3]);
});

// --- A fake DOM --------------------------------------------------------------------------------

function text(data) { return { nodeType: 3, data, parentNode: null, childNodes: [] }; }
function el(tag, children = [], props = {}) {
  const node = {
    nodeType: 1, tagName: tag, className: props.className || "", parentNode: null,
    childNodes: children, open: props.open, _attrs: props.attrs || {},
    hasAttribute(n) { return n in this._attrs; },
  };
  for (const c of children) c.parentNode = node;
  return node;
}
function t(s) { return typeof s === "string" ? text(s) : s; }
function p(...kids) { return el("P", kids.map(t)); }

function textNodes(root, out = []) {
  for (const c of root.childNodes) { if (c.nodeType === 3) out.push(c); else textNodes(c, out); }
  return out;
}

function makeDoc(root) {
  return {
    createTreeWalker(rootNode, show, filter) {
      const order = [];
      (function walk(n) {
        for (const c of n.childNodes) {
          const verdict = filter.acceptNode(c);
          if (verdict === 2) continue; // reject: skip the subtree
          if (verdict === 1) order.push(c);
          walk(c);
        }
      })(rootNode);
      let i = 0;
      return { nextNode: () => order[i++] || null };
    },
    createRange() {
      return {
        startContainer: null, startOffset: 0, endContainer: null, endOffset: 0,
        setStart(n, o) { this.startContainer = n; this.startOffset = o; },
        setEnd(n, o) { this.endContainer = n; this.endOffset = o; },
      };
    },
    root,
  };
}

function rangeText(root, r) {
  const nodes = textNodes(root);
  const a = nodes.indexOf(r.startContainer);
  const b = nodes.indexOf(r.endContainer);
  let s = "";
  for (let i = a; i <= b; i++) {
    const d = nodes[i].data;
    s += d.slice(i === a ? r.startOffset : 0, i === b ? r.endOffset : d.length);
  }
  return s;
}

class FakeHighlight extends Set {
  constructor(...ranges) { super(ranges); this.priority = 0; }
}

function setup(children, extra = {}) {
  const root = el("ARTICLE", children);
  const doc = makeDoc(root);
  const highlights = new Map();
  const scrolled = [];
  const refreshed = [];
  const finder = createFinder({
    document: doc, root, highlights, Highlight: FakeHighlight,
    scrollToRange: (r) => scrolled.push(r),
    onRefresh: (s) => refreshed.push(s),
    ...extra,
  });
  return { root, finder, highlights, scrolled, refreshed };
}

const texts = (root, set) => [...set].map((r) => rangeText(root, r));
// What is painted: the current match has its own highlight and is left out of the all-matches one
// (WebKit does not let a higher-priority highlight override a lower one where they overlap).
const ALL = "dt-find";
const CUR = "dt-find-current";
const drawn = (highlights) => [...(highlights.get(ALL) || []), ...(highlights.get(CUR) || [])];

// --- DOM layer ---------------------------------------------------------------------------------

test("find highlights every match and makes the first one current", () => {
  const { root, finder, highlights, scrolled } = setup([p("Apple pie"), p("an apple, an Apple")]);
  const s = finder.find("apple");
  assert.deepEqual(s, { index: 0, count: 3, capped: false });
  assert.deepEqual(texts(root, drawn(highlights).sort((a, b) => (textNodes(root).indexOf(a.startContainer) - textNodes(root).indexOf(b.startContainer)) || a.startOffset - b.startOffset)),
    ["Apple", "apple", "Apple"]);
  assert.equal(highlights.get(ALL).size, 2);
  const cur = highlights.get(CUR);
  assert.equal(cur.size, 1);
  assert.equal(scrolled.length, 1);
  assert.equal(scrolled[0], [...cur][0]);
  assert.ok(!highlights.get(ALL).has(scrolled[0]), "the current match is not also in the all-matches highlight");
});

test("a match across inline elements is found", () => {
  const { root, finder, highlights } = setup([p("Hello ", el("STRONG", [text("wor")]), "ld and ", el("EM", [text("hel")]), "lo")]);
  const s = finder.find("world");
  assert.equal(s.count, 1);
  assert.deepEqual(texts(root, drawn(highlights)), ["world"]);
  assert.equal(finder.find("hello").count, 2);
});

test("matches do not cross blocks, table cells or <br>", () => {
  const row = el("TR", [el("TD", [text("foo")]), el("TD", [text("bar")])]);
  const { finder } = setup([p("end of one"), p("start of two"), el("TABLE", [el("TBODY", [row])]), p("a", el("BR"), "b")]);
  assert.equal(finder.find("onestart").count, 0);
  assert.equal(finder.find("foobar").count, 0);
  assert.equal(finder.find("ab").count, 0);
  assert.equal(finder.find("one").count, 1);
});

test("script, style, template, hidden and KaTeX's MathML copy are skipped", () => {
  const { finder } = setup([
    p("visible needle"),
    el("SCRIPT", [text("needle")]),
    el("STYLE", [text("needle")]),
    el("TEMPLATE", [text("needle")]),
    el("DIV", [text("needle")], { attrs: { hidden: "" } }),
    el("SPAN", [el("SPAN", [text("needle")], { className: "katex-mathml" }), el("SPAN", [text("x")], { className: "katex-html" })], { className: "katex" }),
  ]);
  assert.equal(finder.find("needle").count, 1);
});

test("case sensitivity option", () => {
  const { finder } = setup([p("Foo foo FOO")]);
  assert.equal(finder.find("foo").count, 3);
  assert.equal(finder.find("foo", { caseSensitive: true }).count, 1);
});

test("step moves next and previous with wrap-around and moves the current highlight", () => {
  const { root, finder, highlights, scrolled } = setup([p("a a a")]);
  finder.find("a");
  assert.equal(finder.step(1).index, 1);
  assert.equal(finder.step(1).index, 2);
  assert.equal(finder.step(1).index, 0);
  assert.equal(finder.step(-1).index, 2);
  const cur = [...highlights.get(CUR)][0];
  assert.equal(drawn(highlights).length, 3);
  assert.equal(highlights.get(ALL).size, 2);
  assert.ok(!highlights.get(ALL).has(cur));
  assert.equal(cur.startOffset, 4); // "a a a": the third "a"
  assert.equal(scrolled.length, 1 + 4);
  assert.equal(rangeText(root, scrolled[scrolled.length - 1]), "a");
});

test("step with no matches is a no-op", () => {
  const { finder, scrolled } = setup([p("abc")]);
  finder.find("zzz");
  assert.deepEqual(finder.step(1), { index: -1, count: 0, capped: false });
  assert.equal(scrolled.length, 0);
});

test("no matches leaves no highlights", () => {
  const { finder, highlights } = setup([p("abc")]);
  finder.find("b");
  assert.ok(highlights.has("dt-find"));
  finder.find("zzz");
  assert.equal(highlights.has("dt-find"), false);
  assert.equal(highlights.has("dt-find-current"), false);
});

test("highlightOnly highlights all matches with no current match and no scrolling", () => {
  const { finder, highlights, scrolled } = setup([p("x y x")]);
  const s = finder.find("x", { highlightOnly: true });
  assert.deepEqual(s, { index: -1, count: 2, capped: false });
  assert.equal(highlights.get(ALL).size, 2);
  assert.equal(highlights.has(CUR), false);
  assert.equal(scrolled.length, 0);
});

test("typing more of the query keeps the current match in place", () => {
  const { finder } = setup([p("cat cart care"), p("cargo carp")]);
  assert.equal(finder.find("c").index, 0);
  finder.step(1);
  finder.step(1); // the third "c" is the one in "care"
  assert.equal(finder.status().index, 2);
  // "car" matches cart, care, cargo, carp; the current match was in "care", so stay there.
  const s = finder.find("car");
  assert.equal(s.count, 4);
  assert.equal(s.index, 1); // "care" is the second "car"
});

test("a search starts at the first match below the top of the viewport", () => {
  const { finder } = setup([p("one hit"), p("two hit"), p("three hit")], {
    isBelowViewportTop: (r) => r.startContainer.data.startsWith("two") || r.startContainer.data.startsWith("three"),
  });
  assert.equal(finder.find("hit").index, 1);
});

test("clear removes highlights and forgets the query", () => {
  const { finder, highlights } = setup([p("abc")]);
  finder.find("b");
  assert.equal(finder.active, true);
  finder.clear();
  assert.equal(finder.active, false);
  assert.equal(highlights.size, 0);
  assert.deepEqual(finder.status(), { index: -1, count: 0, capped: false });
});

test("refresh after the document changed re-highlights, clamps the current match and reports status", () => {
  const { root, finder, highlights, refreshed } = setup([p("a b a b a")]);
  finder.find("a");
  finder.step(1);
  finder.step(1); // third match, index 2
  // Re-render: all nodes replaced, only two matches left.
  const fresh = p("a a");
  root.childNodes.length = 0;
  root.childNodes.push(fresh);
  fresh.parentNode = root;
  const s = finder.refresh();
  assert.deepEqual(s, { index: 1, count: 2, capped: false });
  assert.equal(drawn(highlights).length, 2);
  assert.deepEqual(plain(refreshed), [s]);
  for (const r of drawn(highlights)) assert.ok(textNodes(root).includes(r.startContainer));
});

test("refresh without a search does nothing", () => {
  const { finder, refreshed } = setup([p("abc")]);
  finder.refresh();
  assert.equal(refreshed.length, 0);
});

test("suspend hides highlights, resume brings them back", () => {
  const { finder, highlights } = setup([p("a a")]);
  finder.find("a");
  finder.suspend();
  assert.equal(highlights.size, 0);
  assert.equal(finder.active, true);
  finder.resume();
  assert.equal(drawn(highlights).length, 2);
  assert.equal(highlights.get(CUR).size, 1);
});

test("stepping to a match inside a closed <details> opens it", () => {
  const details = el("DETAILS", [el("SUMMARY", [text("More")]), p("secret word")], { open: false });
  const { finder } = setup([p("plain"), details]);
  finder.find("secret");
  assert.equal(details.open, true);
});

test("works without the highlight API (older engines): counts and steps still work", () => {
  const { finder } = setup([p("a a")], { highlights: undefined, Highlight: undefined });
  assert.equal(finder.find("a").count, 2);
  assert.equal(finder.step(1).index, 1);
  finder.clear();
});
