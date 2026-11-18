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

    function highlight(str, lang) {
      try {
        if (hljs) {
          if (lang && hljs.getLanguage(lang)) {
            return { html: hljs.highlight(str, { language: lang, ignoreIllegals: true }).value, lang, hl: true };
          }
          if (!lang && str.length < 20000) {
            const r = hljs.highlightAuto(str);
            if (r && r.language && r.relevance >= 5) return { html: r.value, lang: r.language, hl: true };
          }
        }
      } catch (e) { /* fall through to plain text */ }
      return { html: escapeHtml(str), lang: lang, hl: false };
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
      const r = token.type === "fence" ? highlight(token.content, lang) : { html: escapeHtml(token.content), lang: "", hl: false };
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
      const r = highlight(front, "yaml");
      const attrs = withLines ? ` data-line-start="0" data-line-end="${lines}"` : "";
      return `<div class="front-matter"${attrs}><pre><code class="${r.hl ? "hljs " : ""}language-yaml">${r.html}</code></pre></div>\n`;
    }

    function renderBody(markdown, opts) {
      const o = Object.assign({ lines: true, rewrite: true, frontMatter: true }, opts);
      const fm = splitFrontMatter(String(markdown));
      let html = md.render(fm.body, { lines: o.lines, rewrite: o.rewrite });
      if (o.frontMatter && fm.front !== null && fm.front.trim() !== "") {
        html = frontMatterHtml(fm.front, fm.lines, o.lines) + html;
      }
      return sanitize(html);
    }

    return {
      md,
      renderBody,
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

  const core = { createRenderer, rewriteUrl, splitFrontMatter, slugify, lineToOffset, offsetToLine };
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
  function sanitize(html) {
    if (!purify) return "<pre>" + escapeHtml(html) + "</pre>"; // fail closed
    return purify.sanitize(html, {
      ALLOWED_URI_REGEXP: URI_RE,
      FORBID_TAGS: ["style", "form", "textarea", "select", "button", "option", "base", "meta", "link"],
      FORBID_ATTR: ["srcdoc", "formaction"],
      ADD_ATTR: ["data-line-start", "data-line-end"],
    });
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
    const items = [];
    for (const el of content.querySelectorAll("[data-line-start]")) {
      if (el.getClientRects().length === 0) continue; // inside a closed <details>, etc.
      const s = Number(el.getAttribute("data-line-start"));
      const e = Number(el.getAttribute("data-line-end"));
      if (!Number.isFinite(s) || !Number.isFinite(e)) continue;
      items.push({ el, s, e });
    }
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
    if (ticking) return;
    ticking = true;
    requestAnimationFrame(function () {
      ticking = false;
      try {
        post({ type: "scroll", line: offsetToLine(blocks(), scroller().scrollTop) });
      } catch (e) { console.error("Diptych: scroll report failed", e); }
    });
  }, { passive: true });

  window.addEventListener("resize", invalidate);
  content.addEventListener("load", invalidate, true);          // images finishing loading
  content.addEventListener("toggle", invalidate, true);        // <details> opened/closed
  if (window.ResizeObserver) new ResizeObserver(invalidate).observe(content);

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

  window.Diptych = {
    render(markdown) {
      try {
        if (!renderer) throw new Error("Renderer failed to initialise (a vendored library did not load).");
        const sc = scroller();
        const keepTop = sc.scrollTop;
        if (markdown !== lastMarkdown) {
          const html = renderer.renderBody(String(markdown == null ? "" : markdown));
          const tpl = document.createElement("template");
          tpl.innerHTML = html;
          rewriteDom(tpl.content);
          content.innerHTML = tpl.innerHTML;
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
        const y = lineToOffset(blocks(), l);
        setScrollTop(y);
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
