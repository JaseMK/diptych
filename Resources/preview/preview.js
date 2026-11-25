/*
 * Diptych preview renderer. Implements the PLAN.md section 3.2 API:
 *   window.Diptych.render(markdown) / scrollToLine(line) / renderForExport(markdown)
 *   plus find(query, opts) / findStep(direction) / clearFind() / selectedText() (PLAN.md 10.3)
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

  // ---------------------------------------------------------------------------------------------
  // YAML front matter (a deliberately small subset)
  // ---------------------------------------------------------------------------------------------

  /** Unquote a YAML scalar. Returns undefined when it cannot be understood. */
  function yamlScalar(raw) {
    let v = raw.trim();
    if (v === "") return "";
    const q = v[0];
    if (q === '"') {
      const m = /^"((?:[^"\\]|\\.)*)"\s*(?:#.*)?$/.exec(v);
      if (!m) return undefined;
      return m[1].replace(/\\(["\\\/nt]|u[0-9a-fA-F]{4})/g, (_, c) =>
        c === "n" ? "\n" : c === "t" ? "\t" : c[0] === "u" ? String.fromCharCode(parseInt(c.slice(1), 16)) : c);
    }
    if (q === "'") {
      const m = /^'((?:[^']|'')*)'\s*(?:#.*)?$/.exec(v);
      return m ? m[1].replace(/''/g, "'") : undefined;
    }
    if (/^[&*!%@`|>{\[]/.test(v)) return undefined; // anchors, tags, flow collections, block scalars
    v = v.replace(/\s+#.*$/, "");
    return v.trim();
  }

  /** `[a, "b c", 'd']` -> array of scalars, or undefined. */
  function yamlFlowList(raw) {
    const v = raw.trim().replace(/\s+#.*$/, "");
    if (v[0] !== "[" || v[v.length - 1] !== "]") return undefined;
    const inner = v.slice(1, -1);
    const items = [];
    let cur = "", quote = "";
    for (let i = 0; i < inner.length; i++) {
      const c = inner[i];
      if (quote) {
        cur += c;
        if (c === "\\" && quote === '"') { cur += inner[++i] || ""; } else if (c === quote) quote = "";
      } else if (c === '"' || c === "'") { quote = c; cur += c; }
      else if (c === "[" || c === "{") return undefined;
      else if (c === ",") { items.push(cur); cur = ""; }
      else cur += c;
    }
    if (quote) return undefined;
    if (cur.trim() !== "" || items.length) items.push(cur);
    const out = [];
    for (const it of items) {
      if (it.trim() === "" && items.length === 1) continue;
      const s = yamlScalar(it);
      if (s === undefined) return undefined;
      out.push(s);
    }
    return out;
  }

  const YAML_KEY_RE = /^((?:"(?:[^"\\]|\\.)*"|'(?:[^']|'')*'|[A-Za-z0-9_$@][^:#\n]*?))[ \t]*:(?:[ \t]+(.*))?$/;

  /**
   * Parse the supported subset of YAML: `key: scalar`, quoted strings, `key: [a, b]`, block lists
   * (`- item`), block scalars (`|`, `>`), and one level of nested `key: value` maps. Returns
   * `[{key, value}]` where value is a string, `{list: [...]}` or `{map: [{key, value}]}`, or null when
   * anything else is met (the caller falls back to the highlighted source).
   */
  function parseFrontMatter(text) {
    const lines = String(text).split(/\r?\n/);
    if (lines.some((l) => /^ *\t/.test(l))) return null;
    const blank = (l) => /^\s*(#.*)?$/.test(l);
    const empty = (l) => !/\S/.test(l);
    const indentOf = (l) => /^ */.exec(l)[0].length;
    const isItem = (l, ind) => /^-(\s|$)/.test(l.slice(ind));

    // Parses the value of a key whose line has just been read; `i` is the next line's index and
    // `baseIndent` the key's own indent. Returns {value, next} or null.
    function parseValue(rest, i, baseIndent, nested) {
      const t = rest === undefined ? "" : rest.trim();
      if (t !== "" && t[0] !== "#") {
        if (/^[|>][+-]?\s*(#.*)?$/.test(t)) {
          const folded = t[0] === ">";
          const chunk = [];
          let j = i, bi = -1;
          while (j < lines.length && (empty(lines[j]) || indentOf(lines[j]) > baseIndent)) {
            if (!empty(lines[j]) && bi < 0) bi = indentOf(lines[j]);
            chunk.push(empty(lines[j]) ? "" : lines[j].slice(Math.min(bi, indentOf(lines[j]))));
            j++;
          }
          while (chunk.length && chunk[chunk.length - 1] === "") chunk.pop();
          const value = folded ? chunk.join("\n").replace(/([^\n])\n(?=[^\n])/g, "$1 ").replace(/\n\n/g, "\n") : chunk.join("\n");
          return { value, next: j };
        }
        if (t[0] === "[") {
          const l = yamlFlowList(t);
          return l === undefined ? null : { value: { list: l }, next: i };
        }
        const s = yamlScalar(rest);
        return s === undefined ? null : { value: s, next: i };
      }
      // No inline value: children follow (indented deeper, or "- " items at the key's own indent).
      let j = i;
      while (j < lines.length && blank(lines[j])) j++;
      if (j >= lines.length) return { value: "", next: i };
      const ind = indentOf(lines[j]);
      const item = isItem(lines[j], ind);
      if (!(ind > baseIndent || (item && ind === baseIndent && !nested))) return { value: "", next: i };
      if (item) {
        const list = [];
        while (j < lines.length) {
          if (blank(lines[j])) { j++; continue; }
          if (indentOf(lines[j]) !== ind || !isItem(lines[j], ind)) break;
          const text = lines[j].slice(ind + 1).trim();
          const s = yamlScalar(text);
          if (s === undefined || (!/^["']/.test(text) && YAML_KEY_RE.test(text))) return null;
          list.push(s);
          j++;
        }
        return { value: { list }, next: j };
      }
      if (nested) return null; // only one level of nesting
      const map = [];
      while (j < lines.length) {
        if (blank(lines[j])) { j++; continue; }
        if (indentOf(lines[j]) !== ind) break;
        const m = YAML_KEY_RE.exec(lines[j].slice(ind));
        if (!m) return null;
        const key = yamlScalar(m[1]);
        if (key === undefined) return null;
        const r = parseValue(m[2], j + 1, ind, true);
        if (!r) return null;
        map.push({ key, value: r.value });
        j = r.next;
      }
      return map.length ? { value: { map }, next: j } : null;
    }

    const out = [];
    let i = 0;
    while (i < lines.length) {
      if (blank(lines[i])) { i++; continue; }
      if (indentOf(lines[i]) !== 0) return null;
      const m = YAML_KEY_RE.exec(lines[i]);
      if (!m) return null;
      const key = yamlScalar(m[1]);
      if (key === undefined) return null;
      const r = parseValue(m[2], i + 1, 0, false);
      if (!r) return null;
      out.push({ key, value: r.value });
      i = r.next;
    }
    return out.length ? out : null;
  }

  function frontMatterValueHtml(v) {
    if (typeof v === "string") return escapeHtml(v);
    if (v.list) return v.list.map((x) => `<span class="fm-tag">${escapeHtml(x)}</span>`).join(" ");
    return `<table class="fm-nested"><tbody>${v.map.map((e) => `<tr><th scope="row">${escapeHtml(e.key)}</th><td>${frontMatterValueHtml(e.value)}</td></tr>`).join("")}</tbody></table>`;
  }

  function frontMatterTableHtml(rows) {
    const body = rows.map((e) => `<tr><th scope="row">${escapeHtml(e.key)}</th><td>${frontMatterValueHtml(e.value)}</td></tr>`).join("");
    return `<table class="front-matter-table"><tbody>${body}</tbody></table>`;
  }

  // GitHub's Octicons (16px) for the callout titles.
  const CALLOUT_ICONS = {
    note: "M0 8a8 8 0 1 1 16 0A8 8 0 0 1 0 8Zm8-6.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 0 0 0-13ZM6.5 7.75A.75.75 0 0 1 7.25 7h1a.75.75 0 0 1 .75.75v2.75h.25a.75.75 0 0 1 0 1.5h-2a.75.75 0 0 1 0-1.5h.25v-2h-.25a.75.75 0 0 1-.75-.75ZM8 6a1 1 0 1 1 0-2 1 1 0 0 1 0 2Z",
    tip: "M8 1.5c-2.363 0-4 1.69-4 3.75 0 .984.424 1.625.984 2.304l.214.253c.223.264.47.556.673.848.284.411.537.896.621 1.49a.75.75 0 0 1-1.484.211c-.04-.282-.163-.547-.37-.847a8.456 8.456 0 0 0-.542-.68c-.084-.1-.173-.205-.268-.32C3.201 7.75 2.5 6.766 2.5 5.25 2.5 2.31 4.863 0 8 0s5.5 2.31 5.5 5.25c0 1.516-.701 2.5-1.328 3.259-.095.115-.184.22-.268.319-.207.245-.383.453-.541.681-.208.3-.33.565-.37.847a.751.751 0 0 1-1.485-.212c.084-.593.337-1.078.621-1.489.203-.292.45-.584.673-.848.075-.088.147-.173.213-.253.561-.679.985-1.32.985-2.304 0-2.06-1.637-3.75-4-3.75ZM5.75 12h4.5a.75.75 0 0 1 0 1.5h-4.5a.75.75 0 0 1 0-1.5ZM6 15.25a.75.75 0 0 1 .75-.75h2.5a.75.75 0 0 1 0 1.5h-2.5a.75.75 0 0 1-.75-.75Z",
    important: "M0 1.75C0 .784.784 0 1.75 0h12.5C15.216 0 16 .784 16 1.75v9.5A1.75 1.75 0 0 1 14.25 13H8.06l-2.573 2.573A1.458 1.458 0 0 1 3 14.543V13H1.75A1.75 1.75 0 0 1 0 11.25Zm1.75-.25a.25.25 0 0 0-.25.25v9.5c0 .138.112.25.25.25h2a.75.75 0 0 1 .75.75v2.19l2.72-2.72a.749.749 0 0 1 .53-.22h6.5a.25.25 0 0 0 .25-.25v-9.5a.25.25 0 0 0-.25-.25Zm7 2.25v2.5a.75.75 0 0 1-1.5 0v-2.5a.75.75 0 0 1 1.5 0ZM9 9a1 1 0 1 1-2 0 1 1 0 0 1 2 0Z",
    warning: "M6.457 1.047c.659-1.234 2.427-1.234 3.086 0l6.082 11.378A1.75 1.75 0 0 1 14.082 15H1.918a1.75 1.75 0 0 1-1.543-2.575Zm1.763.707a.25.25 0 0 0-.44 0L1.698 13.132a.25.25 0 0 0 .22.368h12.164a.25.25 0 0 0 .22-.368Zm.53 3.996v2.5a.75.75 0 0 1-1.5 0v-2.5a.75.75 0 0 1 1.5 0ZM9 11a1 1 0 1 1-2 0 1 1 0 0 1 2 0Z",
    caution: "M4.47.22A.749.749 0 0 1 5 0h6c.199 0 .389.079.53.22l4.25 4.25c.141.14.22.331.22.53v6a.749.749 0 0 1-.22.53l-4.25 4.25A.749.749 0 0 1 11 16H5a.749.749 0 0 1-.53-.22L.22 11.53A.749.749 0 0 1 0 11V5c0-.199.079-.389.22-.53Zm.84 1.28L1.5 5.31v5.38l3.81 3.81h5.38l3.81-3.81V5.31L10.69 1.5ZM8 4a.75.75 0 0 1 .75.75v3.5a.75.75 0 0 1-1.5 0v-3.5A.75.75 0 0 1 8 4Zm0 8a1 1 0 1 1 0-2 1 1 0 0 1 0 2Z",
  };
  const CALLOUT_TITLES = { note: "Note", tip: "Tip", important: "Important", warning: "Warning", caution: "Caution" };

  /**
   * Build a renderer. All dependencies are injected so this works in Node (vm-loaded UMD files)
   * and in the browser.
   *   deps: { markdownit, footnote, taskLists, anchor, hljs, katex?, texmath?, sanitize? }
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

    // --- Maths (KaTeX through markdown-it-texmath; rendering is ours) ---------------------------
    const katex = deps.katex && (deps.katex.renderToString ? deps.katex : (deps.katex.default || null));
    // "htmlAndMathml" for the live preview (needs katex.css + fonts); "mathml" for export.
    let mathOutput = "htmlAndMathml";
    const mathEngine = {
      renderToString(tex, o) {
        const out = katex.renderToString(tex, Object.assign({}, o, { output: mathOutput, throwOnError: false, strict: "ignore", trust: false }));
        // The TeX source annotation is dropped: the sanitiser removes <semantics>/<annotation> but would
        // leave the TeX as stray text inside <math>.
        return out.indexOf("<annotation") < 0 ? out : out.replace(/<annotation[^>]*>[\s\S]*?<\/annotation>/g, "").replace(/<\/?semantics>/g, "");
      },
    };
    function renderMath(tex, display) {
      try { return mathEngine.renderToString(tex, { displayMode: display }); } catch (e) { return escapeHtml(tex); }
    }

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
    const texmath = deps.texmath ? pick(deps.texmath) : null;
    if (katex && texmath) {
      texmath.katex = mathEngine;
      md.use(texmath, { engine: mathEngine, delimiters: ["dollars"] });
      const R = md.renderer.rules;
      R.math_inline = (t, i) => renderMath(t[i].content, false);
      R.math_inline_double = (t, i) => renderMath(t[i].content, true);
      R.math_block = (t, i, o, e, slf) => `<div class="math-block"${slf.renderAttrs(t[i])}>${renderMath(t[i].content, true)}</div>\n`;
      R.math_block_eqno = (t, i, o, e, slf) =>
        `<div class="math-block"${slf.renderAttrs(t[i])}>${renderMath(t[i].content, true)}<span class="eqno">(${escapeHtml(t[i].info || "")})</span></div>\n`;
    }

    // --- GitHub-style callouts: > [!NOTE] ... --------------------------------------------------
    // An unknown [!X] stays an ordinary blockquote. The marker must be alone on the first line.
    md.core.ruler.push("diptych_callouts", function (state) {
      const toks = state.tokens;
      for (let i = 0; i < toks.length - 2; i++) {
        const bq = toks[i];
        if (bq.type !== "blockquote_open") continue;
        const p = toks[i + 1], inl = toks[i + 2];
        if (p.type !== "paragraph_open" || inl.type !== "inline" || !inl.children || !inl.children.length) continue;
        const m = /^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]/i.exec(inl.content);
        if (!m) continue;
        const rest = inl.content.slice(m[0].length);
        if (!/^[ \t]*(?:\n|$)/.test(rest)) continue;
        const ch = inl.children;
        let k = 0;
        while (k < ch.length && ch[k].type !== "softbreak" && ch[k].type !== "hardbreak") k++;
        if (!ch.slice(0, k).every((c) => c.type === "text")) continue;
        const type = m[1].toLowerCase();
        ch.splice(0, k + 1);
        inl.content = rest.replace(/^[ \t]*\n?/, "");
        bq.attrJoin("class", "callout callout-" + type);
        bq.attrSet("data-callout", type);
        const title = new state.Token("html_block", "", 0);
        title.block = true;
        title.content = `<p class="callout-title"><svg class="callout-icon" viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><path d="${CALLOUT_ICONS[type]}"></path></svg>${CALLOUT_TITLES[type]}</p>\n`;
        if (ch.length === 0 && toks[i + 3] && toks[i + 3].type === "paragraph_close") toks.splice(i + 1, 3, title);
        else {
          // The marker line was consumed: the body paragraph starts on the next source line.
          if (p.map && p.map[0] + 1 < p.map[1]) {
            p.map[0] += 1;
            if (p.attrGet("data-line-start") !== null) p.attrSet("data-line-start", String(p.map[0]));
          }
          toks.splice(i + 1, 0, title);
        }
      }
    });

    // Fenced / indented code: render our own <pre> so line attributes and hljs classes land on it.
    function renderFence(tokens, idx, options, env, slf) {
      const token = tokens[idx];
      const info = token.type === "fence" ? token.info.trim() : "";
      const lang = info.split(/\s+/g)[0] || "";
      if (token.type === "fence" && lang.toLowerCase() === "mermaid") {
        // Placeholder: the browser runtime swaps in the rendered SVG (or leaves this source visible).
        return `<div class="mermaid-block"${slf.renderAttrs(token)}><pre class="mermaid-source"><code>${escapeHtml(token.content)}</code></pre></div>\n`;
      }
      if (token.type === "fence" && lang.toLowerCase() === "math" && katex) {
        return `<div class="math-block"${slf.renderAttrs(token)}>${renderMath(token.content, true)}</div>\n`;
      }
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
      const attrs = withLines ? ` data-line-start="0" data-line-end="${lines}"` : "";
      let rows = null;
      try { rows = parseFrontMatter(front); } catch (e) { rows = null; }
      if (rows) return `<div class="front-matter front-matter-parsed"${attrs}>${frontMatterTableHtml(rows)}</div>\n`;
      const r = highlight(front, "yaml", true);
      return `<div class="front-matter"${attrs}><pre><code class="${r.hl ? "hljs " : ""}language-yaml">${r.html}</code></pre></div>\n`;
    }

    function renderBody(markdown, opts) {
      const o = Object.assign({ lines: true, rewrite: true, frontMatter: true }, opts);
      mathOutput = o.mathml ? "mathml" : "htmlAndMathml";
      if (texmath) texmath.katex = mathEngine; // the engine is module-global in markdown-it-texmath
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
        return renderBody(markdown, { lines: false, rewrite: false, frontMatter: false, mathml: true });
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

  // --- Find in the preview -----------------------------------------------------------------------
  // Pure matching (findInSegments) plus a small DOM layer (createFinder). The DOM layer only needs
  // a document with createTreeWalker/createRange, so Tests/js/find.test.js drives it with a fake.

  const FIND_LIMIT = 10000;
  const FIND_SKIP_TAGS = new Set(["SCRIPT", "STYLE", "TEMPLATE", "NOSCRIPT", "HEAD", "TITLE"]);
  // A match never spans two of these (a heading and the next paragraph, two table cells, ...).
  // Inline elements (strong, em, a, code, span, ...) are transparent, and so is a soft line break.
  const FIND_BLOCK_TAGS = new Set([
    "ADDRESS", "ARTICLE", "ASIDE", "BLOCKQUOTE", "BR", "CAPTION", "DD", "DETAILS", "DIV", "DL", "DT",
    "FIELDSET", "FIGCAPTION", "FIGURE", "FOOTER", "H1", "H2", "H3", "H4", "H5", "H6", "HEADER", "HR",
    "LI", "MAIN", "NAV", "OL", "P", "PRE", "SECTION", "SUMMARY", "TABLE", "TBODY", "TD", "TFOOT", "TH",
    "THEAD", "TR", "UL",
  ]);

  const isFindSpace = (c) => /\s/.test(c);
  function foldChar(c, caseSensitive) {
    if (caseSensitive) return c;
    const lower = c.toLowerCase();
    return lower.length === 1 ? lower : c; // one UTF-16 unit in, one out, so offsets stay valid
  }

  /** Normalise a query: whitespace runs become one space, ends are trimmed, case folded. */
  function normaliseQuery(query, caseSensitive) {
    let out = "";
    let pendingSpace = false;
    for (const c of String(query == null ? "" : query)) {
      if (isFindSpace(c)) { pendingSpace = out.length > 0; continue; }
      if (pendingSpace) { out += " "; pendingSpace = false; }
      for (let i = 0; i < c.length; i++) out += foldChar(c[i], caseSensitive);
    }
    return out;
  }

  /**
   * Find `query` in text split into segments (the text nodes of a document, in order).
   * `segments` is [{text, group}]: matches may span consecutive segments that share a `group`
   * (inline markup inside one block) but never cross groups. Whitespace runs match any whitespace,
   * so a soft line break matches a space. Returns non-overlapping matches in document order as
   * {s0, o0, s1, o1}: start segment index and offset, end segment index and (exclusive) offset.
   */
  function findInSegments(segments, query, opts) {
    const caseSensitive = !!(opts && opts.caseSensitive);
    const limit = (opts && opts.limit) || FIND_LIMIT;
    const q = normaliseQuery(query, caseSensitive);
    const matches = [];
    if (!q) return matches;
    let i = 0;
    while (i < segments.length && matches.length < limit) {
      let j = i + 1;
      while (j < segments.length && segments[j].group === segments[i].group) j++;
      // Fold the group's text into one string, remembering where each character came from.
      let hay = "";
      const seg = [];
      const off = [];
      let prevSpace = true; // drops leading whitespace
      for (let k = i; k < j; k++) {
        const text = segments[k].text;
        for (let o = 0; o < text.length; o++) {
          let c = text[o];
          if (isFindSpace(c)) {
            if (prevSpace) continue;
            c = " ";
            prevSpace = true;
          } else {
            prevSpace = false;
            c = foldChar(c, caseSensitive);
          }
          hay += c;
          seg.push(k);
          off.push(o);
        }
      }
      let from = 0;
      for (;;) {
        const at = hay.indexOf(q, from);
        if (at < 0) break;
        const last = at + q.length - 1;
        matches.push({ s0: seg[at], o0: off[at], s1: seg[last], o1: off[last] + 1 });
        if (matches.length >= limit) break;
        from = at + q.length;
      }
      i = j;
    }
    return matches;
  }

  /**
   * Find-in-page for a DOM subtree, drawn with the CSS Custom Highlight API (nothing is added to the
   * DOM, so exports and copies never contain highlights).
   * env: {document, root, highlights, Highlight, scrollToRange(range), isBelowViewportTop(range)?,
   *       onRefresh(status)?}
   */
  function createFinder(env) {
    const ALL = "dt-find";
    const CURRENT = "dt-find-current";
    let query = "";
    let caseSensitive = false;
    let highlightOnly = false;
    let suspended = false;
    let ranges = [];
    let current = -1;
    let capped = false;

    const status = () => ({ index: current, count: ranges.length, capped });

    function blockOf(node) {
      let el = node.parentNode;
      while (el && el !== env.root) {
        if (el.tagName && FIND_BLOCK_TAGS.has(String(el.tagName).toUpperCase())) return el;
        el = el.parentNode;
      }
      return env.root;
    }

    /** Text nodes under root as segments; a <br> and a block boundary both end a group. */
    function collect() {
      const walker = env.document.createTreeWalker(env.root, 1 | 4, {
        acceptNode(n) {
          if (n.nodeType !== 1) return 1;
          const tag = String(n.tagName).toUpperCase();
          if (FIND_SKIP_TAGS.has(tag)) return 2; // skip the whole subtree
          if (n.hasAttribute && n.hasAttribute("hidden")) return 2;
          if (typeof n.className === "string" && /(^|\s)katex-mathml(\s|$)/.test(n.className)) return 2;
          return 1;
        },
      });
      const segments = [];
      const nodes = [];
      let breaks = 0;
      const keys = new Map(); // block element -> (<br> count -> group key)
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        if (n.nodeType === 1) {
          if (String(n.tagName).toUpperCase() === "BR") breaks++;
          continue;
        }
        if (!n.data) continue;
        const block = blockOf(n);
        let byBreak = keys.get(block);
        if (!byBreak) { byBreak = new Map(); keys.set(block, byBreak); }
        if (!byBreak.has(breaks)) byBreak.set(breaks, {});
        segments.push({ text: n.data, group: byBreak.get(breaks) });
        nodes.push(n);
      }
      return { segments, nodes };
    }

    /** Recompute `ranges` from the DOM. */
    function compute() {
      const { segments, nodes } = collect();
      const found = findInSegments(segments, query, { caseSensitive });
      capped = found.length >= FIND_LIMIT;
      ranges = found.map((m) => {
        const r = env.document.createRange();
        r.setStart(nodes[m.s0], m.o0);
        r.setEnd(nodes[m.s1], m.o1);
        return r;
      });
      return { found, nodes };
    }

    // The current match is drawn from its own highlight and left out of the all-matches one: WebKit
    // does not let a higher-priority highlight override a lower one where they overlap, so the two
    // must not overlap.
    function paint() {
      const hl = env.highlights;
      if (!hl || !env.Highlight) return;
      if (suspended || ranges.length === 0) {
        hl.delete(ALL);
        hl.delete(CURRENT);
        return;
      }
      const all = new env.Highlight();
      for (let i = 0; i < ranges.length; i++) if (i !== current) all.add(ranges[i]);
      hl.set(ALL, all);
      if (current >= 0 && ranges[current]) hl.set(CURRENT, new env.Highlight(ranges[current]));
      else hl.delete(CURRENT);
    }

    function reveal(index) {
      const r = ranges[index];
      if (!r) return;
      // A match inside a closed <details> is not rendered: open it.
      for (let n = r.startContainer; n; n = n.parentNode) {
        if (n.tagName && String(n.tagName).toUpperCase() === "DETAILS" && !n.open) n.open = true;
      }
      env.scrollToRange(r);
    }

    /** First match not before the anchor (a text node and offset), or null if the anchor is gone. */
    function indexAtAnchor(found, nodes, anchor) {
      const at = nodes.indexOf(anchor.node);
      if (at < 0) return null;
      for (let i = 0; i < found.length; i++) {
        if (found[i].s0 > at || (found[i].s0 === at && found[i].o0 >= anchor.offset)) return i;
      }
      return 0;
    }

    return {
      /**
       * Highlight every match of `query`. By default the first match from the previous current match
       * (or from the top of the viewport) becomes current and is scrolled into view. With
       * {highlightOnly: true} all matches are highlighted and none is current (split view mirror).
       */
      find(q, opts) {
        opts = opts || {};
        const previous = current >= 0 && ranges[current]
          ? { node: ranges[current].startContainer, offset: ranges[current].startOffset } : null;
        query = String(q == null ? "" : q);
        caseSensitive = !!opts.caseSensitive;
        highlightOnly = !!opts.highlightOnly;
        suspended = false;
        const { found, nodes } = compute();
        current = -1;
        if (!highlightOnly && ranges.length) {
          let idx = previous ? indexAtAnchor(found, nodes, previous) : null;
          if (idx == null) {
            idx = ranges.findIndex((r) => (env.isBelowViewportTop ? env.isBelowViewportTop(r) : true));
            if (idx < 0) idx = 0;
          }
          current = idx;
        }
        paint();
        if (current >= 0 && opts.scroll !== false) reveal(current);
        return status();
      },

      /** Move the current match (direction > 0 next, otherwise previous), wrapping around. */
      step(direction) {
        if (ranges.length === 0) return status();
        const n = ranges.length;
        const delta = direction > 0 ? 1 : -1;
        current = current < 0 ? (delta > 0 ? 0 : n - 1) : (((current + delta) % n) + n) % n;
        highlightOnly = false;
        paint();
        reveal(current);
        return status();
      },

      /** Remove all highlights and forget the search. */
      clear() {
        query = "";
        ranges = [];
        current = -1;
        capped = false;
        suspended = false;
        if (env.highlights) { env.highlights.delete(ALL); env.highlights.delete(CURRENT); }
        return status();
      },

      /** The document changed: search again, keeping the current match number and the scroll position. */
      refresh() {
        if (!query) return status();
        const keep = current;
        compute();
        current = highlightOnly || ranges.length === 0 ? -1 : Math.min(Math.max(keep, 0), ranges.length - 1);
        paint();
        const s = status();
        if (env.onRefresh) env.onRefresh(s);
        return s;
      },

      /** Hide highlights without forgetting the search (printing), and bring them back. */
      suspend() { suspended = true; paint(); },
      resume() { if (suspended) { suspended = false; if (query) this.refresh(); } },

      get active() { return query !== ""; },
      status,
    };
  }

  const core = { monotonicIndices, findInSegments, createFinder, countLines, reportLine, rewriteSrcset, createRenderer, rewriteUrl, splitFrontMatter, parseFrontMatter, slugify, lineToOffset, offsetToLine };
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

  // Absolute URL of this script's folder: lazy assets must not resolve against <base href="diptych://doc/">.
  // Lazily loaded scripts must resolve against the page's own location (diptych://app/ or the file://
  // stub host), never against the <base href="diptych://doc/"> added for document resources.
  const SCRIPT_BASE = window.location.href.replace(/[?#].*$/, "").replace(/[^/]*$/, "");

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
      katex: window.katex,
      texmath: window.texmath,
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
    // The old matches point at nodes that were just removed: recount against the error message.
    try { if (finder.active) finder.refresh(); } catch (e) { console.error("Diptych: find refresh failed", e); }
  }

  // --- Mermaid (lazy) ----------------------------------------------------------------------------
  // The page only loads vendor/mermaid.min.js when a document has a ```mermaid fence. Rendered SVG is
  // cached by theme + source, so typing elsewhere never re-renders a diagram, and cached diagrams are
  // swapped in synchronously (no height jump). Jobs run one at a time and skip stale blocks.
  const darkQuery = window.matchMedia ? window.matchMedia("(prefers-color-scheme: dark)") : null;
  let printMode = false;

  function mermaidTheme() {
    if (printMode) return "default";
    const t = document.documentElement.getAttribute("data-theme");
    if (t === "sepia") return "neutral";
    if (t === "light") return "default";
    if (t === "dark") return "dark";
    return darkQuery && darkQuery.matches ? "dark" : "default";
  }

  let mermaidLoading = null;
  function loadMermaid() {
    if (window.mermaid) return Promise.resolve(window.mermaid);
    if (!mermaidLoading) {
      mermaidLoading = new Promise(function (resolve, reject) {
        const s = document.createElement("script");
        s.src = SCRIPT_BASE + "vendor/mermaid.min.js";
        s.onload = function () { window.mermaid ? resolve(window.mermaid) : reject(new Error("Mermaid did not initialise.")); };
        s.onerror = function () { mermaidLoading = null; reject(new Error("Could not load Mermaid.")); };
        document.head.appendChild(s);
      });
    }
    return mermaidLoading;
  }

  const SVG_CACHE_MAX = 300;
  const svgCache = new Map(); // key -> { svg } | { error }
  let mermaidCfg = "";
  let mermaidSeq = 0;
  let mermaidQueue = Promise.resolve();

  /** Remove anything executable from mermaid's SVG (it already sanitises labels in "strict" mode). */
  function scrubSvg(svg) {
    // DOMPurify first (exported HTML has no CSP to fall back on), then a belt-and-braces pass.
    if (root.DOMPurify && root.DOMPurify.sanitize) {
      svg = root.DOMPurify.sanitize(svg, {
        USE_PROFILES: { svg: true, svgFilters: true, html: true },
        ADD_TAGS: ["style", "foreignObject"],
        FORBID_TAGS: ["animate", "set", "animateMotion", "animateTransform", "script"],
      });
    }
    const tpl = document.createElement("template");
    tpl.innerHTML = svg;
    for (const el of tpl.content.querySelectorAll("script, iframe, object, embed, animate, set")) el.remove();
    for (const el of tpl.content.querySelectorAll("*")) {
      for (const a of Array.from(el.attributes)) {
        const n = a.name.toLowerCase();
        if (n.startsWith("on") || ((n === "href" || n === "xlink:href") && /^\s*(javascript|data|vbscript):/i.test(a.value))) el.removeAttribute(a.name);
      }
    }
    return tpl.innerHTML;
  }

  /** Render `src` to an SVG string. Serialised; resolves { svg } or { error }. */
  function mermaidSvg(src, theme, htmlLabels, isStale) {
    const key = theme + "\u0000" + (htmlLabels ? "h" : "s") + "\u0000" + src;
    const hit = svgCache.get(key);
    if (hit) return Promise.resolve(hit);
    const job = mermaidQueue.then(async function () {
      const again = svgCache.get(key);
      if (again) return again;
      if (isStale && isStale()) return null;
      const mermaid = await loadMermaid();
      const cfg = theme + "|" + htmlLabels;
      if (cfg !== mermaidCfg) {
        mermaid.initialize({
          startOnLoad: false, securityLevel: "strict", theme, suppressErrorRendering: true,
          htmlLabels, flowchart: { htmlLabels }, fontFamily: '-apple-system, BlinkMacSystemFont, "Helvetica Neue", Arial, sans-serif',
        });
        mermaidCfg = cfg;
      }
      const id = "dt-mmd-" + (++mermaidSeq);
      let res;
      try {
        const out = await mermaid.render(id, src);
        res = { svg: scrubSvg(out.svg) };
      } catch (e) {
        res = { error: String((e && (e.message || e.str)) || e).replace(/^\s+|\s+$/g, "") };
      }
      for (const stray of [document.getElementById(id), document.getElementById("d" + id)]) if (stray) stray.remove();
      if (svgCache.size >= SVG_CACHE_MAX) svgCache.clear();
      svgCache.set(key, res);
      return res;
    });
    mermaidQueue = job.catch(function () { /* keep the chain alive */ });
    return job;
  }

  function mermaidBlockHtml(res) {
    if (res.svg) return res.svg;
    return '<div class="mermaid-error"><strong>Mermaid diagram error</strong><pre>' + escapeHtml(res.error) + "</pre></div>";
  }

  /** Apply rendered output to a block element. */
  function fillMermaidBlock(el, res) {
    el.classList.remove("mermaid-pending");
    el.classList.toggle("mermaid-failed", !res.svg);
    el.classList.add("mermaid-rendered");
    el.innerHTML = mermaidBlockHtml(res);
    refreshFindSoon();
  }

  /**
   * Render the diagrams under `root` (a fragment before it is attached, or the live content).
   * Cached ones are filled in synchronously; the rest asynchronously. Returns a promise that
   * settles when all are done.
   */
  function processMermaid(root) {
    const els = Array.from(root.querySelectorAll(".mermaid-block"));
    if (!els.length) return Promise.resolve();
    const theme = mermaidTheme();
    const pending = [];
    for (const el of els) {
      if (el.__mermaidSrc === undefined) {
        const code = el.querySelector("pre");
        el.__mermaidSrc = code ? code.textContent.replace(/\n$/, "") : "";
      }
      const src = el.__mermaidSrc;
      const hit = svgCache.get(theme + "\u0000h\u0000" + src);
      if (hit) { fillMermaidBlock(el, hit); continue; }
      el.classList.add("mermaid-pending");
      pending.push(el);
    }
    return Promise.all(pending.map(function (el) {
      const src = el.__mermaidSrc;
      return mermaidSvg(src, theme, true, function () { return !el.isConnected || el.__mermaidSrc !== src; })
        .then(function (res) {
          if (!res || !el.isConnected || el.__mermaidSrc !== src || mermaidTheme() !== theme) return;
          fillMermaidBlock(el, res);
          layoutChanged();
        }, function (err) {
          if (!el.isConnected) return;
          fillMermaidBlock(el, { error: String(err && err.message || err) });
          layoutChanged();
        });
    }));
  }

  /** Re-render every diagram in the page (theme change, print preparation). */
  function rethemeMermaid() {
    return processMermaid(content);
  }
  if (darkQuery) {
    const onScheme = function () { rethemeMermaid(); };
    darkQuery.addEventListener ? darkQuery.addEventListener("change", onScheme) : darkQuery.addListener(onScheme);
  }

  /** Self-contained export: diagrams become inline SVG (light theme, no foreignObject). */
  async function inlineMermaidForExport(html) {
    const tpl = document.createElement("template");
    tpl.innerHTML = html;
    const els = Array.from(tpl.content.querySelectorAll(".mermaid-block"));
    for (const el of els) {
      const pre = el.querySelector("pre");
      const src = pre ? pre.textContent.replace(/\n$/, "") : "";
      let res;
      try { res = await mermaidSvg(src, "default", false, null); } catch (e) { res = { error: String(e && e.message || e) }; }
      if (!res) continue;
      el.classList.add("mermaid-rendered", "mermaid-static");
      el.innerHTML = mermaidBlockHtml(res);
    }
    return tpl.innerHTML;
  }

  // --- Reading settings --------------------------------------------------------------------------
  const READING = {
    font: ["system", "serif", "mono"],
    width: ["narrow", "medium", "wide", "full"],
    theme: ["auto", "light", "dark", "sepia"],
  };
  function applyReadingSettings(s) {
    const root = document.documentElement;
    const prevTheme = mermaidTheme();
    for (const k of ["font", "width", "theme"]) {
      const v = s && READING[k].includes(s[k]) ? s[k] : READING[k][k === "width" ? 1 : 0];
      root.setAttribute("data-" + k, v);
    }
    if (mermaidTheme() !== prevTheme) rethemeMermaid();
    layoutChanged();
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

  // --- Find ------------------------------------------------------------------------------------
  const finder = createFinder({
    document,
    root: content,
    highlights: window.CSS && window.CSS.highlights,
    Highlight: window.Highlight,
    scrollToRange(range) {
      const r = range.getBoundingClientRect();
      const vh = window.innerHeight;
      if (r.top >= 48 && r.bottom <= vh - 48) return; // already comfortably in view
      drivenLine = null; // the search, not the editor, is driving now
      setScrollTop(r.top + scroller().scrollTop - vh * 0.3);
    },
    isBelowViewportTop(range) {
      const r = range.getBoundingClientRect();
      return (r.width > 0 || r.height > 0) && r.top >= 0;
    },
    // The document re-rendered under an active search: tell the host the new match count.
    onRefresh(status) { post({ type: "find-status", index: status.index, count: status.count, capped: status.capped }); },
  });
  let findRefreshTimer = 0;
  /** Diagrams finish rendering after the text did and replace their placeholders' text nodes. */
  function refreshFindSoon() {
    if (!finder.active) return;
    clearTimeout(findRefreshTimer);
    findRefreshTimer = setTimeout(function () {
      try { finder.refresh(); } catch (e) { console.error("Diptych: find refresh failed", e); }
    }, 150);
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
          processMermaid(node); // cached diagrams are filled in now; the rest finish asynchronously
          content.replaceChildren(node);
          totalLines = countLines(src);
          lastMarkdown = markdown;
          invalidate();
          if (finder.active) { try { finder.refresh(); } catch (e) { console.error("Diptych: find refresh failed", e); } }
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

    /** Reading settings: {font, width, theme}. Attributes on <html> that preview.css keys off. */
    setReadingSettings(settings) {
      try { applyReadingSettings(settings); } catch (e) { console.error("Diptych.setReadingSettings failed", e); }
    },

    /** Printing is always light: re-render diagrams with the light theme, then restore afterwards. */
    async preparePrint() {
      printMode = true;
      finder.suspend(); // no find highlights on paper
      try { await rethemeMermaid(); } catch (e) { console.error("Diptych.preparePrint failed", e); }
      return true;
    },
    endPrint() {
      printMode = false;
      try { finder.resume(); } catch (e) { console.error("Diptych.endPrint: find resume failed", e); }
      try { rethemeMermaid(); } catch (e) { console.error("Diptych.endPrint failed", e); }
    },

    /**
     * Find in the preview: highlight every match of `query` (case-insensitive unless
     * {caseSensitive: true}); the first match from the current one or the viewport top becomes
     * current and is scrolled into view. {highlightOnly: true} highlights without a current match
     * or scrolling. Returns {index, count, capped}; index is the 0-based current match, -1 for none.
     */
    find(query, opts) {
      try { return finder.find(query, opts); } catch (e) {
        console.error("Diptych.find failed", e);
        return { index: -1, count: 0, capped: false };
      }
    },
    /** Move to the next (direction > 0) or previous match, wrapping. Returns {index, count, capped}. */
    findStep(direction) {
      try { return finder.step(direction); } catch (e) {
        console.error("Diptych.findStep failed", e);
        return { index: -1, count: 0, capped: false };
      }
    },
    /** Remove all find highlights and forget the search. */
    clearFind() {
      try { finder.clear(); } catch (e) { console.error("Diptych.clearFind failed", e); }
    },
    /** The selected text in the page ("" when none), for Use Selection for Find. */
    selectedText() {
      const sel = window.getSelection && window.getSelection();
      return sel ? String(sel) : "";
    },

    scrollToLine(line) {
      try {
        const l = Number(line);
        if (!Number.isFinite(l)) return;
        drivenLine = l;
        applyScrollToLine(l);
      } catch (e) { console.error("Diptych.scrollToLine failed", e); }
    },

    /** Self-contained body HTML. A string, or a Promise of one when the document has diagrams. */
    renderForExport(markdown) {
      try {
        if (!renderer) throw new Error("Renderer failed to initialise.");
        const html = renderer.renderForExport(String(markdown == null ? "" : markdown));
        if (html.indexOf("mermaid-block") < 0) return html;
        return inlineMermaidForExport(html).catch(function (e) { console.error("Diptych: diagram export failed", e); return html; });
      } catch (e) {
        console.error("Diptych.renderForExport failed", e);
        return '<div class="render-error"><strong>Could not render this document.</strong></div>';
      }
    },
  };

  post({ type: "ready" });
})(typeof window !== "undefined" ? window : globalThis);
