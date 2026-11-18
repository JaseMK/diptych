/*
 * Diptych preview renderer. Implements the PLAN.md section 3.2 API:
 *   window.Diptych.render(markdown) / scrollToLine(line) / renderForExport(markdown)
 * and posts {type: "ready" | "rendered" | "scroll"} to window.webkit.messageHandlers.diptych.
 *
 * Structure:
 *   1. Pure, DOM-free helpers (createRenderer, rewriteUrl, line <-> offset mapping). These are
 *      exported via module.exports for Node tests (Tests/js) and as window.DiptychCore.
 *   2. The browser runtime (only runs when a `document` exists).
 */
(function (root) {
  "use strict";

  // ---------------------------------------------------------------------------------------------
  // 1. Pure helpers
  // ---------------------------------------------------------------------------------------------

  const pick = (m) => (m && m.default ? m.default : m);

  function escapeHtml(s) {
    return String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  }

  /** GitHub-style heading slug: lowercase, drop punctuation, spaces to hyphens. */
  function slugify(s) {
    return String(s)
      .trim()
      .toLowerCase()
      .replace(/[^\p{L}\p{N}\p{M}\s_-]/gu, "")
      .replace(/\s/g, "-");
  }

  /**
   * URL rewriting per PLAN.md 3.3.
   *  - http(s), mailto, data:, other schemes, protocol-relative and "#fragment" values are untouched.
   *  - file:///abs and /abs                     -> diptych://file/abs
   *  - relative (foo/bar.png, ./x, ../x)         -> diptych://doc/foo/bar.png
   */
  function rewriteUrl(url) {
    if (typeof url !== "string") return url;
    const u = url.trim();
    if (u === "" || u[0] === "#") return url;
    if (/^file:\/\//i.test(u)) {
      let p = u.slice(7).replace(/^localhost(?=\/)/i, "");
      if (p[0] !== "/") p = "/" + p;
      return "diptych://file" + p.replace(/ /g, "%20");
    }
    if (u.startsWith("//")) return url;
    if (u[0] === "/") return "diptych://file" + u.replace(/ /g, "%20");
    if (/^[a-z][a-z0-9+.\-]*:/i.test(u)) return url;
    // WebKit normalises ".." out of diptych://doc/../x before the host sees it, so parent-folder
    // segments travel as "^^" (%5E%5E); SchemeURL.documentResource turns them back into "..".
    const rel = u.replace(/^\.\//, "").split("/").map((seg) => (seg === ".." ? "%5E%5E" : seg)).join("/");
    return "diptych://doc/" + rel.replace(/ /g, "%20");
  }

  /**
   * Split YAML front matter off the top of a document. The front matter's lines are replaced by
   * blank lines in `body` so every later line keeps its original number (scroll sync depends on it).
   */
  function splitFrontMatter(src) {
    const m = /^﻿?---[ \t]*\r?\n(?:([\s\S]*?)\r?\n)?(?:---|\.\.\.)[ \t]*(?:\r?\n|$)/.exec(src);
    if (!m) return { front: null, body: src, lines: 0 };
    const inner = m[1] || "";
    const firstLine = inner.split(/\r?\n/).find((l) => l.trim() !== "");
    const looksYaml = firstLine === undefined || /^\s*#/.test(firstLine) || /^[A-Za-z0-9_"'\-][^\n]*?:(\s|$)/.test(firstLine) || /^\s*-\s/.test(firstLine);
    if (!looksYaml) return { front: null, body: src, lines: 0 };
    const newlines = (m[0].match(/\n/g) || []).length;
    const lines = m[0].endsWith("\n") ? newlines : newlines + 1;
    return { front: inner, body: "\n".repeat(newlines) + src.slice(m[0].length), lines };
  }

  /**
   * Build a renderer. All dependencies are injected so this works in Node (vm-loaded UMD files)
   * and in the browser.
   *   deps: { markdownit, footnote, taskLists, anchor, hljs, sanitize? }
   * Returns { md, renderBody(markdown, opts), renderForExport(markdown) } where opts is
   *   { lines: bool (data-line-*), rewrite: bool (URL rewriting), frontMatter: bool }.
   * `sanitize(html) -> html` is optional (DOMPurify in the browser).
   */
  function createRenderer(deps) {
    const markdownit = pick(deps.markdownit);
    const hljs = deps.hljs;

    // Bounded highlight cache keyed by lang + NUL + code (cleared when full). Documents are
    // re-rendered on every edit; most fences are unchanged between renders.
    const HL_CACHE_MAX = 2000;
    const hlCache = new Map();
    // Above this many source characters, unlabelled fences skip highlightAuto (too slow).
    const AUTO_DETECT_MAX_DOC = 200 * 1024;

    function highlight(str, lang, allowAuto) {
      // Plain results of unlabelled fences in big documents are keyed apart so they cannot
      // shadow a real auto-detected result for the same code in a small document.
      const base = lang + "\u0000" + str;
      const key = (!lang && !allowAuto) ? "\u0001" + base : base;
      const cached = hlCache.get(key);
      if (cached) return cached;
      let res = null;
      try {
        if (hljs) {
          if (lang && hljs.getLanguage(lang)) {
            res = { html: hljs.highlight(str, { language: lang, ignoreIllegals: true }).value, lang, hl: true };
          } else if (!lang && allowAuto && str.length < 20000) {
            const r = hljs.highlightAuto(str);
            if (r && r.language && r.relevance >= 5) res = { html: r.value, lang: r.language, hl: true };
          }
        }
      } catch (e) { res = null; /* fall through to plain text */ }
      if (!res) res = { html: escapeHtml(str), lang: lang, hl: false };
      if (hlCache.size >= HL_CACHE_MAX) hlCache.clear();
      hlCache.set(key, res);
      return res;
    }

    const md = markdownit({ html: true, linkify: true, typographer: false });

    // markdown-it rejects file: links/images by default; we rewrite them instead.
    // javascript:, vbscript: and non-image data: stay blocked.
    const origValidate = md.validateLink;
    md.validateLink = function (url) {
      const s = String(url).trim().toLowerCase();
      if (/^(javascript|vbscript):/.test(s)) return false;
      if (/^file:/.test(s)) return true;
      return origValidate(url);
    };

    if (deps.footnote) md.use(pick(deps.footnote));
    if (deps.taskLists) md.use(pick(deps.taskLists), { enabled: false, label: false });
    if (deps.anchor) md.use(pick(deps.anchor), { slugify, tabIndex: false });

    // Fenced / indented code: render our own <pre> so line attributes and hljs classes land on it.
    function renderFence(tokens, idx, options, env, slf) {
      const token = tokens[idx];
      const info = token.type === "fence" ? token.info.trim() : "";
      const lang = info.split(/\s+/g)[0] || "";
      const r = token.type === "fence" ? highlight(token.content, lang, env.autoDetect !== false) : { html: escapeHtml(token.content), lang: "", hl: false };
      const cls = [];
      if (r.hl) cls.push("hljs");
      if (lang) cls.push("language-" + lang.replace(/[^\w+#.\-]/g, ""));
      const code = `<code${cls.length ? ` class="${cls.join(" ")}"` : ""}>${r.html}</code>`;
      return `<pre${slf.renderAttrs(token)}>${code}</pre>\n`;
    }
    md.renderer.rules.fence = renderFence;
    md.renderer.rules.code_block = renderFence;

    // Core rule: data-line-start / data-line-end on block tokens; URL rewriting on links/images.
    md.core.ruler.push("diptych_post", function (state) {
      const env = state.env || {};
      const lines = env.lines !== false;
      const rewrite = env.rewrite !== false;
      for (const t of state.tokens) {
        if (lines && t.map && t.block && !t.hidden && t.type !== "inline" && t.type !== "html_block" &&
            (t.nesting === 1 || t.nesting === 0)) {
          t.attrSet("data-line-start", String(t.map[0]));
          t.attrSet("data-line-end", String(t.map[1]));
        }
        if (rewrite && t.type === "inline" && t.children) {
          for (const c of t.children) {
            if (c.type === "image") {
              const i = c.attrIndex("src");
              if (i >= 0) c.attrs[i][1] = rewriteUrl(c.attrs[i][1]);
            } else if (c.type === "link_open") {
              const i = c.attrIndex("href");
              if (i >= 0) c.attrs[i][1] = rewriteUrl(c.attrs[i][1]);
            }
          }
        }
      }
    });

    const sanitize = deps.sanitize || ((h) => h);

    function frontMatterHtml(front, lines, withLines) {
      const r = highlight(front, "yaml", true);
      const attrs = withLines ? ` data-line-start="0" data-line-end="${lines}"` : "";
      return `<div class="front-matter"${attrs}><pre><code class="${r.hl ? "hljs " : ""}language-yaml">${r.html}</code></pre></div>\n`;
    }

    function renderBody(markdown, opts) {
      const o = Object.assign({ lines: true, rewrite: true, frontMatter: true }, opts);
      const fm = splitFrontMatter(String(markdown));
      const autoDetect = fm.body.length <= AUTO_DETECT_MAX_DOC;
      let html = md.render(fm.body, { lines: o.lines, rewrite: o.rewrite, autoDetect });
      if (o.frontMatter && fm.front !== null && fm.front.trim() !== "") {
        html = frontMatterHtml(fm.front, fm.lines, o.lines) + html;
      }
      return o.fragment && deps.sanitizeFragment ? deps.sanitizeFragment(html) : sanitize(html);
    }

    return {
      md,
      renderBody,
      _hlCache: hlCache,
      /** Sanitised, highlighted body HTML with original URLs and no data-line-* attributes. */
      renderForExport(markdown) {
        return renderBody(markdown, { lines: false, rewrite: false, frontMatter: false });
      },
    };
  }

  /**
   * Scroll mapping between source lines and vertical pixel offsets (document coordinates).
   * `blocks` is an accessor over the blocks in document order, with non-decreasing start lines:
   *   { count, start(i), end(i), top(i), bottom(i) }
   * Algorithm (PLAN.md section 4, Workstream A): take the last block whose start <= line, then
   * interpolate with (line - start) / (end - start) between the block top and the top of the next
   * block. Where a block's end lies before the next block's start (blank lines, raw HTML blocks)
   * the gap is interpolated from the block's bottom to the next block's top.
   */
  function lineToOffset(b, line) {
    const n = b.count;
    if (n === 0) return 0;
    if (!(line > 0)) return 0;
    if (line < b.start(0)) {
      const s0 = b.start(0);
      return s0 > 0 ? b.top(0) * (line / s0) : 0;
    }
    // last i with start(i) <= line
    let lo = 0, hi = n - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (b.start(mid) <= line) lo = mid; else hi = mid - 1;
    }
    const i = lo;
    const start = b.start(i), end = b.end(i), top = b.top(i), bottom = b.bottom(i);
    const hasNext = i + 1 < n;
    const nStart = hasNext ? b.start(i + 1) : Infinity;
    const nTop = hasNext ? b.top(i + 1) : bottom;
    const E = Math.min(end, nStart);
    if (line < E) {
      const yE = E === nStart ? nTop : bottom;
      return top + ((line - start) / (E - start)) * (yE - top);
    }
    // In the gap after this block (line >= end).
    if (!hasNext || nStart <= E) return bottom;
    const span = nStart - E;
    return bottom + Math.min(1, (line - E) / span) * (nTop - bottom);
  }

  /** Inverse of lineToOffset: fractional source line at vertical offset y. */
  function offsetToLine(b, y) {
    const n = b.count;
    if (n === 0) return 0;
    if (y <= 0) return 0;
    const top0 = b.top(0);
    if (y < top0) return top0 > 0 ? b.start(0) * (y / top0) : 0;
    let lo = 0, hi = n - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (b.top(mid) <= y) lo = mid; else hi = mid - 1;
    }
    const i = lo;
    const start = b.start(i), end = b.end(i), top = b.top(i), bottom = b.bottom(i);
    const hasNext = i + 1 < n;
    const nStart = hasNext ? b.start(i + 1) : Infinity;
    const nTop = hasNext ? b.top(i + 1) : bottom;
    const E = Math.min(end, nStart);
    const yE = E === nStart ? nTop : bottom;
    if (y <= yE || !hasNext || nStart <= E) {
      if (yE <= top || E <= start) return start;
      return start + (Math.min(y, yE) - top) / (yE - top) * (E - start);
    }
    // Gap between this block's bottom and the next block's top.
    if (nTop <= bottom) return E;
    return E + Math.min(1, (y - bottom) / (nTop - bottom)) * (nStart - E);
  }

  /**
   * Indices of entries whose start line keeps the sequence non-decreasing (running max). Elements
   * that markdown-it-footnote relocates to the page end keep their original (lower) start line and
   * would break the binary searches; they are dropped here.
   */
  function monotonicIndices(starts) {
    const out = [];
    let max = -Infinity;
    for (let i = 0; i < starts.length; i++) {
      if (starts[i] >= max) { out.push(i); max = starts[i]; }
    }
    return out;
  }

  /** Number of source lines in a document (a trailing newline does not add a line). */
  function countLines(src) {
    const s = String(src == null ? "" : src);
    if (s === "") return 0;
    const n = s.split("\n").length;
    return s.endsWith("\n") ? n - 1 : n;
  }

  /**
   * Line to report to the editor for preview scroll position `y`. At the very top: 0. At the very
   * bottom (within 2px of max scroll): totalLines, so the editor reaches its end too.
   */
  function reportLine(b, y, viewH, contentH, totalLines) {
    if (y <= 0) return 0;
    if (contentH > viewH && y + viewH >= contentH - 2) return totalLines;
    return offsetToLine(b, y);
  }

  /** Rewrite every URL candidate of a srcset attribute, keeping descriptors (1x, 480w). */
  function rewriteSrcset(value) {
    if (typeof value !== "string") return value;
    const out = [];
    let i = 0;
    const n = value.length;
    while (i < n) {
      while (i < n && (/\s/.test(value[i]) || value[i] === ",")) i++;
      if (i >= n) break;
      let j = i;
      while (j < n && !/\s/.test(value[j])) j++;
      let url = value.slice(i, j);
      i = j;
      let desc = "";
      if (url.endsWith(",")) {
        url = url.replace(/,+$/, "");
      } else {
        let k = i;
        while (k < n && value[k] !== ",") k++;
        desc = value.slice(i, k).trim();
        i = k;
      }
      if (url) out.push(desc ? rewriteUrl(url) + " " + desc : rewriteUrl(url));
    }
    return out.join(", ");
  }

  const core = { monotonicIndices, countLines, reportLine, rewriteSrcset, createRenderer, rewriteUrl, splitFrontMatter, slugify, lineToOffset, offsetToLine };
  if (typeof module === "object" && module && module.exports) module.exports = core;
  root.DiptychCore = core;

  // ---------------------------------------------------------------------------------------------
  // 2. Browser runtime
  // ---------------------------------------------------------------------------------------------
  if (typeof document === "undefined" || typeof window === "undefined") return;

  const post = (m) => {
    try { window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.diptych.postMessage(m); } catch (e) { /* not hosted */ }
  };

  // Relative URLs in the document resolve against the document folder (PLAN.md 3.3). Added only now,
  // after the page's own assets were requested, and only under the production scheme.
  if (location.protocol === "diptych:") {
    const base = document.createElement("base");
    base.href = "diptych://doc/";
    document.head.appendChild(base);
  }

  const content = document.getElementById("content");
  const scroller = () => document.scrollingElement || document.documentElement;

  // --- Sanitiser -------------------------------------------------------------------------------
  const URI_RE = /^(?:(?:(?:f|ht)tps?|mailto|tel|callto|sms|cid|xmpp|diptych|file):|[^a-z]|[a-z+.\-]+(?:[^a-z+.\-:]|$))/i;
  let purify = null;
  if (window.DOMPurify) {
    purify = window.DOMPurify;
    purify.addHook("afterSanitizeAttributes", function (node) {
      if (node.nodeName === "INPUT") {
        if ((node.getAttribute("type") || "").toLowerCase() !== "checkbox") { node.remove && node.remove(); return; }
        node.setAttribute("disabled", "");
      }
    });
  }
  const PURIFY_CFG = {
    ALLOWED_URI_REGEXP: URI_RE,
    FORBID_TAGS: ["style", "form", "textarea", "select", "button", "option", "base", "meta", "link"],
    FORBID_ATTR: ["srcdoc", "formaction"],
    ADD_ATTR: ["data-line-start", "data-line-end"],
  };
  // Sanitise straight to a DocumentFragment (built in DOMPurify's inert document) so the HTML is
  // parsed once, and URL rewriting can run on it before it is attached.
  function sanitizeFragment(html) {
    return purify.sanitize(html, Object.assign({ RETURN_DOM_FRAGMENT: true }, PURIFY_CFG));
  }
  function sanitize(html) {
    if (!purify) return "<pre>" + escapeHtml(html) + "</pre>"; // fail closed
    return purify.sanitize(html, PURIFY_CFG);
  }

  let renderer = null;
  try {
    renderer = createRenderer({
      markdownit: window.markdownit,
      footnote: window.markdownitFootnote,
      taskLists: window.markdownitTaskLists,
      anchor: window.markdownItAnchor,
      hljs: window.hljs,
      sanitize,
      sanitizeFragment: purify ? sanitizeFragment : null,
    });
  } catch (e) {
    renderer = null;
    console.error("Diptych: renderer setup failed", e);
  }

  // --- Block index -----------------------------------------------------------------------------
  let blockCache = null;
  const invalidate = () => { blockCache = null; };

  function blocks() {
    if (blockCache) return blockCache;
    const sc = scroller();
    const y0 = sc.scrollTop;
    const all = [];
    for (const el of content.querySelectorAll("[data-line-start]")) {
      if (el.closest("section.footnotes")) continue; // relocated to the end; lines are out of order
      if (el.getClientRects().length === 0) continue; // inside a closed <details>, etc.
      const s = Number(el.getAttribute("data-line-start"));
      const e = Number(el.getAttribute("data-line-end"));
      if (!Number.isFinite(s) || !Number.isFinite(e)) continue;
      all.push({ el, s, e });
    }
    const items = monotonicIndices(all.map((x) => x.s)).map((i) => all[i]);
    blockCache = {
      count: items.length,
      start: (i) => items[i].s,
      end: (i) => items[i].e,
      top: (i) => items[i].el.getBoundingClientRect().top + sc.scrollTop,
      bottom: (i) => items[i].el.getBoundingClientRect().bottom + sc.scrollTop,
      _y0: y0,
    };
    return blockCache;
  }

  // --- Programmatic scroll bookkeeping ---------------------------------------------------------
  let suppress = false;
  let expectedTop = 0;
  let lastTop = 0;
  let totalLines = 0;
  // Line last set by scrollToLine while the editor is driving; null once the user scrolls the preview.
  let drivenLine = null;

  function setScrollTop(y) {
    const sc = scroller();
    sc.scrollTop = Math.max(0, y);
    noteProgrammatic();
  }
  /** Call after any script-driven scrollTop change: swallow the scroll event it will cause. */
  function noteProgrammatic() {
    const now = scroller().scrollTop;
    if (Math.abs(now - lastTop) >= 0.5) {
      suppress = true;
      expectedTop = now;
      lastTop = now;
      // The scroll event fires before the next-next frame's rAF callbacks; clear defensively.
      requestAnimationFrame(() => requestAnimationFrame(() => { suppress = false; }));
    }
  }

  let ticking = false;
  window.addEventListener("scroll", function () {
    const sc = scroller();
    if (suppress && Math.abs(sc.scrollTop - expectedTop) < 1.5) {
      suppress = false;
      lastTop = sc.scrollTop;
      return;
    }
    lastTop = sc.scrollTop;
    drivenLine = null; // the user took over
    if (ticking) return;
    ticking = true;
    requestAnimationFrame(function () {
      ticking = false;
      try {
        const s2 = scroller();
        post({ type: "scroll", line: reportLine(blocks(), s2.scrollTop, s2.clientHeight, s2.scrollHeight, totalLines) });
      } catch (e) { console.error("Diptych: scroll report failed", e); }
    });
  }, { passive: true });

  // Layout-only changes (image loads, resizes, zoom, <details>) invalidate the block cache and, while
  // the editor is driving, re-apply the last scrollToLine so the preview does not drift.
  let realignTimer = 0;
  function layoutChanged() {
    invalidate();
    clearTimeout(realignTimer);
    realignTimer = setTimeout(function () {
      if (drivenLine !== null) {
        try { applyScrollToLine(drivenLine); } catch (e) { console.error("Diptych: realign failed", e); }
      }
    }, 100);
  }
  window.addEventListener("resize", layoutChanged);
  content.addEventListener("load", layoutChanged, true);      // images finishing loading
  content.addEventListener("toggle", layoutChanged, true);    // <details> opened/closed
  if (window.ResizeObserver) new ResizeObserver(layoutChanged).observe(content);

  // #anchor links scroll inside the preview. (With <base href="diptych://doc/"> a bare "#x" would
  // otherwise resolve to a navigation.)
  document.addEventListener("click", function (ev) {
    const a = ev.target && ev.target.closest ? ev.target.closest("a[href]") : null;
    if (!a) return;
    const href = a.getAttribute("href");
    if (!href || href[0] !== "#") return;
    ev.preventDefault();
    let id = href.slice(1);
    try { id = decodeURIComponent(id); } catch (e) { /* keep raw */ }
    if (id === "") { setScrollTop(0); post({ type: "scroll", line: 0 }); return; }
    const target = document.getElementById(id) || document.getElementsByName(id)[0];
    if (target) target.scrollIntoView({ block: "start" }); // user-initiated: reported as a scroll
  }, true);

  // --- DOM URL rewriting for raw HTML (markdown syntax is rewritten at token level) --------------
  function rewriteDom(root) {
    for (const el of root.querySelectorAll("[srcset]")) {
      if (el.nodeName !== "IMG" && el.nodeName !== "SOURCE") continue;
      const v = el.getAttribute("srcset");
      const r = rewriteSrcset(v);
      if (r !== v) el.setAttribute("srcset", r);
    }
    for (const el of root.querySelectorAll("[src], [poster], a[href]")) {
      for (const attr of ["src", "poster", "href"]) {
        if (!el.hasAttribute(attr)) continue;
        if (attr === "href" && el.nodeName !== "A") continue;
        const v = el.getAttribute(attr);
        const r = rewriteUrl(v);
        if (r !== v) el.setAttribute(attr, r);
      }
    }
  }

  function showError(prefix, err) {
    const msg = (err && err.stack) ? String(err.stack) : String(err);
    content.innerHTML = '<div class="render-error"><strong>' + escapeHtml(prefix) + "</strong>\n" + escapeHtml(msg) + "</div>";
    invalidate();
  }

  // --- Public API ------------------------------------------------------------------------------
  let lastMarkdown = null;

  /** Programmatic scroll to a source line (never posts a scroll message). */
  function applyScrollToLine(l) {
    const sc = scroller();
    if (totalLines > 0 && l >= totalLines) {
      setScrollTop(Math.max(0, sc.scrollHeight - sc.clientHeight)); // editor at its end: preview too
      return;
    }
    setScrollTop(lineToOffset(blocks(), l));
  }

  window.Diptych = {
    render(markdown) {
      try {
        if (!renderer) throw new Error("Renderer failed to initialise (a vendored library did not load).");
        const sc = scroller();
        const keepTop = sc.scrollTop;
        if (markdown !== lastMarkdown) {
          const src = String(markdown == null ? "" : markdown);
          let node = renderer.renderBody(src, { fragment: true });
          if (typeof node === "string") { // no DOMPurify fragment support: parse once via template
            const tpl = document.createElement("template");
            tpl.innerHTML = node;
            node = tpl.content;
          }
          rewriteDom(node);
          content.replaceChildren(node);
          totalLines = countLines(src);
          lastMarkdown = markdown;
          invalidate();
          // Keep the reading position (the browser may have clamped it while content was swapped).
          if (keepTop > 0) {
            lastTop = keepTop; // pretend we were here, so only a real change counts as programmatic
            sc.scrollTop = keepTop;
            noteProgrammatic();
          }
        }
      } catch (e) {
        lastMarkdown = null;
        console.error("Diptych.render failed", e);
        try { showError("Could not render this document.", e); } catch (e2) { /* nothing more to do */ }
      }
      post({ type: "rendered" });
    },

    scrollToLine(line) {
      try {
        const l = Number(line);
        if (!Number.isFinite(l)) return;
        drivenLine = l;
        applyScrollToLine(l);
      } catch (e) { console.error("Diptych.scrollToLine failed", e); }
    },

    renderForExport(markdown) {
      try {
        if (!renderer) throw new Error("Renderer failed to initialise.");
        return renderer.renderForExport(String(markdown == null ? "" : markdown));
      } catch (e) {
        console.error("Diptych.renderForExport failed", e);
        return '<div class="render-error"><strong>Could not render this document.</strong></div>';
      }
    },
  };

  post({ type: "ready" });
})(typeof window !== "undefined" ? window : globalThis);
