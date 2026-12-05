/*
 * Diptych preview renderer. Implements the PLAN.md section 3.2 API:
 *   window.Diptych.render(markdown) / scrollToLine(line) / renderForExport(markdown)
 *   plus find(query, opts) / findStep(direction) / clearFind() / selectedText() (PLAN.md 10.3)
 * and posts {type: "ready" | "rendered" | "scroll" | "remote-content"} to window.webkit.messageHandlers.diptych.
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

  // --- Remote content (PLAN.md 11.2) -------------------------------------------------------------
  // The app blocks http(s) loads with a content rule list; the page only counts what it references
  // and, while blocked, shows images as their alt text.

  /** http: or https:. Protocol-relative URLs (//host/...) are not counted: under <base href="diptych://doc/">
   *  they resolve to diptych:// and never reach the network, so there is nothing to block or load. */
  function isRemoteUrl(url) {
    return typeof url === "string" && /^\s*https?:\/\//i.test(url);
  }

  /** The URLs of a srcset attribute, without their descriptors. */
  function srcsetUrls(value) {
    if (typeof value !== "string") return [];
    const urls = [];
    let i = 0;
    const n = value.length;
    while (i < n) {
      while (i < n && (/\s/.test(value[i]) || value[i] === ",")) i++;
      if (i >= n) break;
      let j = i;
      while (j < n && !/\s/.test(value[j])) j++;
      let url = value.slice(i, j);
      i = j;
      if (url.endsWith(",")) url = url.replace(/,+$/, "");
      else while (i < n && value[i] !== ",") i++;
      if (url) urls.push(url);
    }
    return urls;
  }

  const REMOTE_ATTRS = { IMG: ["src", "srcset"], SOURCE: ["src", "srcset"], VIDEO: ["poster", "src"], AUDIO: ["src"] };
  const REMOTE_SELECTOR = "img, source, video, audio";

  /** The remote URLs an element loads by itself (img/source src and srcset, video poster/src, audio src). */
  function remoteUrlsOf(el) {
    const attrs = el && REMOTE_ATTRS[String(el.nodeName).toUpperCase()];
    if (!attrs) return [];
    const out = [];
    for (const attr of attrs) {
      const v = el.getAttribute(attr);
      if (v == null) continue;
      for (const u of attr === "srcset" ? srcsetUrls(v) : [v]) if (isRemoteUrl(u)) out.push(u);
    }
    return out;
  }

  /** Number of remote URLs referenced under `root` (anything with querySelectorAll). */
  function countRemoteContent(root) {
    let count = 0;
    for (const el of root.querySelectorAll(REMOTE_SELECTOR)) count += remoteUrlsOf(el).length;
    return count;
  }

  /** The URLs in CSS text: url(...) values and @import strings (Marp backgrounds and deck styles). */
  function cssUrls(css) {
    if (typeof css !== "string" || (css.indexOf("url(") < 0 && css.indexOf("@import") < 0)) return [];
    const out = [];
    const re = /url\(\s*(?:"([^"]*)"|'([^']*)'|([^)\s]*))\s*\)|@import\s+(?:"([^"]*)"|'([^']*)')/gi;
    let m;
    while ((m = re.exec(css))) {
      const u = m[1] ?? m[2] ?? m[3] ?? m[4] ?? m[5] ?? "";
      if (u) out.push(u);
    }
    return out;
  }

  /** The remote (http/https) URLs in CSS text. */
  function cssRemoteUrls(css) {
    return cssUrls(css).filter(isRemoteUrl);
  }

  // ---------------------------------------------------------------------------------------------
  // Marp slides (issue #4). A document whose front matter says `marp: true` is rendered as a deck by
  // Marp (vendor/marp/marp.bundle.js, loaded lazily). Everything else is rendered as before.
  // ---------------------------------------------------------------------------------------------

  /** True when the front matter has a top-level `marp: true` (the only trigger, as in Marp CLI). */
  function isMarpDeck(src) {
    const fm = splitFrontMatter(String(src));
    return fm.front !== null && /^marp[ \t]*:[ \t]*(?:true|True|TRUE)[ \t]*(?:#.*)?\r?$/m.test(fm.front);
  }

  /** [start, end) source lines of each slide, from the start line of each slide and the line count. */
  function slideLineRanges(starts, totalLines) {
    return starts.map((s, i) => [s, i + 1 < starts.length ? starts[i + 1] : Math.max(s + 1, totalLines)]);
  }

  /** {width, height} of a slide from its <svg viewBox="0 0 W H"> (CSS pixels), or null. */
  function slideSizeOf(viewBox) {
    const p = String(viewBox == null ? "" : viewBox).trim().split(/[\s,]+/).map(Number);
    if (p.length !== 4 || !(p[2] > 0) || !(p[3] > 0)) return null;
    return { width: p[2], height: p[3] };
  }

  /**
   * Build a slide renderer. deps: { Marp, katexFontPath }. Returns { render(markdown) -> {html, css, starts} }
   * where `starts` holds the 0-based source line where each slide starts. Marp's own defaults are kept
   * (inline SVG, its HTML allowlist, MathJax), except what would need the network: emoji are native
   * (not Twemoji images), KaTeX fonts (`math: katex` decks) come from the app, and remote @import rules
   * (the web fonts of the gaia theme) are removed. The page runs Marp's browser runtime itself.
   */
  function createSlideRenderer(deps) {
    const marp = new deps.Marp({
      emoji: { shortcode: true, unicode: false },
      math: { lib: "mathjax", katexFontPath: deps.katexFontPath },
      script: false,
    });
    // Each slide's first line: the separator that opens it (the first slide starts at line 0).
    marp.markdown.core.ruler.push("diptych_slides", function (state) {
      const starts = [];
      for (const t of state.tokens) {
        if (t.type !== "marpit_slide_open") continue;
        starts.push(starts.length === 0 ? 0 : (t.map ? t.map[0] : starts[starts.length - 1]));
      }
      if (state.env) state.env.diptychSlideStarts = starts;
    });
    return {
      marp,
      render(markdown) {
        const env = {};
        const out = marp.render(String(markdown), env);
        const css = out.css.replace(/@import\s+(?:url\(\s*)?["']?https?:[^;]*;/gi, "");
        return { html: out.html, css, starts: env.diptychSlideStarts || [] };
      },
    };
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

  // --- Selection mirroring (Split view) ----------------------------------------------------------
  // The editor and the preview show each other's caret and selection. Positions travel as source
  // points {line, column} (0-based line, UTF-16 column, like the host's LineIndex). Blocks already
  // carry their source lines (data-line-start/-end, the scroll-sync mapping); within a block the
  // rendered text is aligned with the block's source text to get down to the character.

  /**
   * Line starts and content ends (UTF-16) of `src`. Lines end at \n, \r\n or \r, as in markdown-it and
   * the host's LineIndex, and a trailing terminator opens a final empty line.
   */
  function sourceLines(src) {
    const s = String(src == null ? "" : src);
    const starts = [0];
    const ends = [];
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      if (c === 10 || c === 13) {
        ends.push(i);
        if (c === 13 && s.charCodeAt(i + 1) === 10) i++;
        starts.push(i + 1);
      }
    }
    ends.push(s.length);
    return { starts, ends, length: s.length };
  }

  /** Absolute UTF-16 offset of a source point; line and column are clamped to the text. */
  function offsetOfPoint(lines, line, column) {
    const l = Math.min(Math.max(Math.floor(Number(line) || 0), 0), lines.starts.length - 1);
    const width = lines.ends[l] - lines.starts[l];
    return lines.starts[l] + Math.min(Math.max(Math.floor(Number(column) || 0), 0), width);
  }

  /** Source point {line, column} of an absolute UTF-16 offset (clamped). */
  function pointOfOffset(lines, offset) {
    const o = Math.min(Math.max(offset, 0), lines.length);
    let lo = 0, hi = lines.starts.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (lines.starts[mid] <= o) lo = mid; else hi = mid - 1;
    }
    return { line: lo, column: Math.min(o, lines.ends[lo]) - lines.starts[lo] };
  }

  /**
   * The lines of block [start, end) that belong to the block itself: nested blocks' line ranges
   * (`nested`: [[start, end]]) are left out. Returns sorted, disjoint [start, end] pairs.
   */
  function ownLineRanges(start, end, nested) {
    const cuts = (nested || []).map((r) => [Math.max(r[0], start), Math.min(r[1], end)])
      .filter((r) => r[0] < r[1]).sort((a, b) => a[0] - b[0]);
    const out = [];
    let at = start;
    for (const [s, e] of cuts) {
      if (s > at) out.push([at, s]);
      at = Math.max(at, e);
    }
    if (at < end) out.push([at, end]);
    if (out.length === 0) out.push([start, start + 1]); // nothing of its own (or zero height): its first line
    return out;
  }

  /**
   * The source text of some lines, joined by "\n", with `pos[i]` the absolute offset of character i
   * (and `pos[text.length]` the offset just after the last one).
   */
  function blockSourceText(src, lines, ranges) {
    const s = String(src == null ? "" : src);
    let text = "";
    const pos = [];
    const count = lines.starts.length;
    let prevLine = -1;
    for (const [a, b] of ranges) {
      for (let l = Math.max(a, 0); l < Math.min(b, count); l++) {
        // The joining "\n" stands for the previous line's terminator.
        if (prevLine >= 0) { text += "\n"; pos.push(lines.ends[prevLine]); }
        const from = lines.starts[l], to = lines.ends[l];
        text += s.slice(from, to);
        for (let o = from; o < to; o++) pos.push(o);
        prevLine = l;
      }
    }
    if (prevLine >= 0) pos.push(lines.ends[prevLine]);
    else {
      const l = Math.min(Math.max(ranges.length ? ranges[0][0] : 0, 0), count - 1);
      pos.push(lines.starts[l]);
    }
    return { text, pos };
  }

  const ALIGN_RUN = 8;      // longest run of rendered characters looked up in one go
  const ALIGN_ANCHOR = 4;   // runs at least this long anchor the alignment; the gaps are filled after
  const ALIGN_SKIP = 400;   // most source characters (markup) an anchor may skip

  // Source that never shows as itself: link destinations and titles, reference labels, HTML tags and
  // comments. Character references are masked too, but kept when trimming the source of unmatched
  // text, so an entity's rendered character maps to the whole entity.
  const ENTITY = /&(?:#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{1,31});/g;
  const INVISIBLE_MARKUP = [
    /\]\((?:<[^>\n]*>|(?:[^()\s\\]|\\.|\((?:[^()\\]|\\.)*\))*)(?:\s+(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\((?:[^()\\]|\\.)*\)))?\s*\)/g,
    /\]\[[^\][\n]*\]/g,
    /<!--[\s\S]*?-->/g,
    /<\/?[A-Za-z][A-Za-z0-9-]*(?:\s[^<>]*)?\/?>/g,
  ];

  const isAlignSpace = (c) => /\s/.test(c);
  const ASCII_PUNCT = /[!-\/:-@\[-`{-~]/;

  /**
   * Source characters markdown-it renders literally even though they look like markup: the contents of
   * code spans (a backtick run closed by a run of the same length) and backslash-escaped punctuation.
   * Returns a Uint8Array with 1 at each such character.
   */
  function literalMask(S) {
    const lit = new Uint8Array(S.length);
    let i = 0;
    while (i < S.length) {
      const c = S[i];
      if (c === "\\" && i + 1 < S.length && ASCII_PUNCT.test(S[i + 1])) { lit[i + 1] = 1; i += 2; continue; }
      if (c !== "`") { i++; continue; }
      let n = 1;
      while (S[i + n] === "`") n++;
      // The closing run: the next run of exactly n backticks (no escapes inside code spans).
      let close = -1;
      for (let j = i + n; j < S.length;) {
        if (S[j] !== "`") { j++; continue; }
        let m = 1;
        while (S[j + m] === "`") m++;
        if (m === n) { close = j; break; }
        j += m;
      }
      if (close < 0) { i += n; continue; } // an unmatched run is literal backticks
      lit.fill(1, i + n, close);
      i = close + n;
    }
    return lit;
  }

  /**
   * Masks (Uint8Array) over source that never shows as itself: 1 for link destinations and titles,
   * reference labels, HTML tags and comments; 2 for character references (kept when trimming the source
   * of unmatched text, so an entity's rendered character maps to the whole entity). Code spans and
   * escaped characters are literal: the patterns run over a copy in which they are blanked out.
   */
  function markupMask(S) {
    const lit = literalMask(S);
    let scan = S;
    if (lit.some((x) => x)) {
      let out = "";
      for (let i = 0; i < S.length; i++) out += lit[i] ? "\u0001" : S[i];
      scan = out;
    }
    const masked = new Uint8Array(S.length);
    for (const re of INVISIBLE_MARKUP.concat([ENTITY])) {
      const kind = re === ENTITY ? 2 : 1;
      re.lastIndex = 0;
      for (let m = re.exec(scan); m; m = re.exec(scan)) masked.fill(kind, m.index, m.index + m[0].length);
    }
    return masked;
  }

  /**
   * Align rendered text with the source text it came from. Rendered text is (nearly) a subsequence of
   * its source: markup characters drop out, and so do link targets, HTML tags and entities (masked up
   * front; code spans and escapes stay literal). Whitespace is ignored on both sides (soft breaks,
   * indentation and "> " prefixes differ). Code blocks (opts.code) are literal and go line by line.
   *
   * Two passes: runs of at least ALIGN_ANCHOR characters are matched greedily, in order, as anchors
   * (so stray letters of generated text cannot pull the alignment off course); then the rendered text
   * between two anchors is matched greedily within the source between them.
   *
   * Returns {src, a, b}, one entry per rendered character: src[i] is the source index of a matched
   * character (-1 otherwise; matched indices strictly increase), and [a[i], b[i]) the source it stands
   * for: itself when matched; for unmatched text (entities, generated labels) the source between its
   * matched neighbours, trimmed of whitespace and masked markup (maybe empty). Unmatched whitespace has
   * -1, -1.
   */
  function alignTexts(rendered, source, opts) {
    const R = String(rendered), S = String(source);
    if (opts && opts.code) return alignCode(R, S);
    const masked = markupMask(S);
    const rIdx = [], sIdx = [];
    let rStr = "", sStr = "";
    for (let i = 0; i < R.length; i++) if (!isAlignSpace(R[i])) { rIdx.push(i); rStr += R[i]; }
    for (let i = 0; i < S.length; i++) if (!masked[i] && !isAlignSpace(S[i])) { sIdx.push(i); sStr += S[i]; }

    const src = new Array(R.length).fill(-1);
    const take = (i, at, len) => { for (let t = 0; t < len; t++) src[rIdx[i + t]] = sIdx[at + t]; };

    // Greedy longest runs of rStr[i0, i1) within sStr[j0, j1); runs shorter than minRun are not taken.
    // Returns the anchors found as [i, at, len] (in order).
    function greedy(i0, i1, j0, j1, minRun, maxSkip) {
      const out = [];
      let i = i0, j = j0;
      while (i < i1 && j < j1) {
        const window = sStr.substring(j, Math.min(j1, j + maxSkip + ALIGN_RUN));
        let found = -1, len = 0;
        for (let k = Math.min(ALIGN_RUN, i1 - i); k >= minRun && found < 0; k--) {
          const at = window.indexOf(rStr.substr(i, k));
          if (at >= 0 && at <= maxSkip) { found = at; len = k; }
        }
        if (found < 0) { i++; continue; }
        out.push([i, j + found, len]);
        i += len;
        j += found + len;
      }
      return out;
    }

    const anchorRun = Math.max(1, Math.min(ALIGN_ANCHOR, rStr.length));
    const anchors = greedy(0, rStr.length, 0, sStr.length, anchorRun, ALIGN_SKIP);
    let ri = 0, sj = 0;
    for (const [i, at, len] of anchors.concat([[rStr.length, sStr.length, 0]])) {
      for (const [gi, gat, glen] of greedy(ri, i, sj, at, 1, Infinity)) take(gi, gat, glen);
      take(i, at, len);
      ri = i + len;
      sj = at + len;
    }
    return withIntervals(R, S, src, masked);
  }

  /**
   * Code blocks render their content verbatim, line for line: rendered line k is source line k, after
   * an opening fence line, less any indentation markdown-it removed. Linear, so even a huge block stays
   * cheap on every caret move.
   */
  function alignCode(R, S) {
    const lines = [];
    for (let p = 0; ;) {
      const e = S.indexOf("\n", p);
      if (e < 0) { lines.push([p, S.length]); break; }
      lines.push([p, e]);
      p = e + 1;
    }
    const first = /^[ \t]*(?:`{3,}|~{3,})/.test(S.slice(lines[0][0], lines[0][1])) ? 1 : 0;
    const src = new Array(R.length).fill(-1);
    for (let r = 0, k = 0; r <= R.length; k++) {
      let e = R.indexOf("\n", r);
      if (e < 0) e = R.length;
      const L = first + k;
      if (L < lines.length) {
        const [ls, le] = lines[L];
        const sl = S.slice(ls, le), rl = R.slice(r, e);
        const shift = sl.endsWith(rl) ? sl.length - rl.length : Math.max(0, sl.indexOf(rl));
        for (let t = 0; t < e - r && ls + shift + t < le; t++) src[r + t] = ls + shift + t;
      }
      if (e >= R.length) break;
      r = e + 1;
    }
    return withIntervals(R, S, src, null);
  }

  /** Source intervals; unmatched characters take the trimmed gap between their matched neighbours. */
  function withIntervals(R, S, src, masked) {
    const a = new Array(R.length).fill(-1), b = new Array(R.length).fill(-1);
    let prevEnd = 0; // just after the previous matched character
    for (let k = 0; k < R.length; k++) {
      if (src[k] >= 0) { a[k] = src[k]; b[k] = src[k] + 1; prevEnd = b[k]; continue; }
      if (isAlignSpace(R[k])) continue;
      let n = k + 1;
      while (n < R.length && src[n] < 0) n++;
      let lo = prevEnd, hi = n < R.length ? src[n] : S.length;
      while (lo < hi && (isAlignSpace(S[lo]) || (masked && masked[lo] === 1))) lo++;
      while (hi > lo && (isAlignSpace(S[hi - 1]) || (masked && masked[hi - 1] === 1))) hi--;
      for (let t = k; t < n; t++) if (!isAlignSpace(R[t])) { a[t] = lo; b[t] = hi; }
      k = n - 1;
    }
    return { src, a, b };
  }

  /**
   * Source index (into the aligned source text) of rendered boundary `r` (0...rendered.length). A start
   * or caret is the start of the character after it, or the end of the last non-space character before
   * it when whitespace follows; an end (exclusive) is the end of the last non-space character before it.
   */
  function renderedToSource(map, r, isEnd) {
    const { a, b } = map;
    const n = a.length;
    const at = Math.min(Math.max(r, 0), n);
    if (!isEnd && at < n && a[at] >= 0) return a[at];
    for (let k = at - 1; k >= 0; k--) if (a[k] >= 0) return b[k];
    for (let k = at; k < n; k++) if (a[k] >= 0) return a[k];
    return 0;
  }

  /**
   * Rendered boundary for source index `q` (into the aligned source text). A start or caret goes before
   * the first character whose source reaches past q (or just after the previous one when q is exactly
   * where that one ends); an end (exclusive) goes after the last character whose source starts before q.
   */
  function sourceToRendered(map, q, isEnd) {
    const { a, b } = map;
    const n = a.length;
    if (isEnd) {
      for (let k = n - 1; k >= 0; k--) if (a[k] >= 0 && a[k] < q) return k + 1;
      return 0;
    }
    let prev = -1, lastChar = -1;
    for (let k = 0; k < n; k++) {
      if (a[k] < 0) continue;
      lastChar = k;
      if (b[k] > q) {
        if (a[k] <= q) return k;
        return prev >= 0 && b[prev] === q ? prev + 1 : k;
      }
      prev = k;
    }
    for (let k = 0; k < n; k++) if (a[k] >= q) return k; // empty intervals at q
    return lastChar + 1;
  }

  /** Index into a block source text (see blockSourceText) of absolute offset `offset`. */
  function blockIndexOfOffset(pos, offset) {
    let lo = 0, hi = pos.length - 1;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (pos[mid] < offset) lo = mid + 1; else hi = mid;
    }
    return lo;
  }

  // --- Styles (PLAN.md 11.1) --------------------------------------------------------------------
  const BUILT_IN_STYLES = ["github", "academic", "book"];

  /** Same rule as StyleCatalog.isUserStyleFileName: a visible `*.css` file name with no folders. */
  function isUserStyleFileName(name) {
    return typeof name === "string" && name[0] !== "." && !/[/\\\0]/.test(name) && /^.+\.css$/i.test(name);
  }

  /**
   * The page side of a stored style ("github" | "academic" | "book" | "user:<file name>"): the value of
   * data-style on <html>, and for a user style its sheet's URL with a ?v= cache-buster. Anything unknown
   * or malformed is GitHub.
   */
  function styleInfo(style, version) {
    const s = typeof style === "string" ? style : "";
    if (BUILT_IN_STYLES.indexOf(s) >= 0) return { attr: s, href: null };
    if (s.slice(0, 5) === "user:" && isUserStyleFileName(s.slice(5))) {
      return { attr: "user", href: "diptych://style/" + encodeURIComponent(s.slice(5)) + "?v=" + (Number(version) || 0) };
    }
    return { attr: "github", href: null };
  }

  /**
   * Switches the page's style: data-style on <html>, plus, for a user style, <link id="dt-user-style">
   * last in <head>. A reload (the file was saved) adds a fresh link with a new ?v= and removes the old one
   * only once the new one has loaded or failed, so the page never flashes unstyled. A user style whose file
   * has gone fails to load, which leaves the GitHub look.
   *   env: {document, onLayoutChange(), setTimeout}
   */
  function createStyleSwitcher(env) {
    const doc = env.document;
    const later = env.setTimeout || setTimeout;
    const layoutChange = function () { if (env.onLayoutChange) env.onLayoutChange(); };
    let current = "github";
    let version = 0;
    let links = []; // the user style links this switcher added, oldest first; the last is the current one
    let loaded = Promise.resolve(true);

    function settle(link) {
      const i = links.indexOf(link);
      if (i < 0) return; // already replaced by a style switch
      for (const old of links.slice(0, i)) old.remove();
      links = links.slice(i);
      layoutChange();
    }

    function apply(style, reload) {
      current = typeof style === "string" ? style : "github";
      if (reload) version++;
      const info = styleInfo(current, version);
      doc.documentElement.setAttribute("data-style", info.attr);
      if (!info.href) {
        if (links.length) {
          for (const l of links) l.remove();
          links = [];
          layoutChange();
        }
        loaded = Promise.resolve(true);
        return;
      }
      const newest = links[links.length - 1];
      if (newest && newest.getAttribute("href") === info.href) return; // already there, or on its way
      const link = doc.createElement("link");
      link.setAttribute("rel", "stylesheet");
      link.setAttribute("href", info.href);
      if (newest) newest.removeAttribute("id");
      link.setAttribute("id", "dt-user-style");
      loaded = new Promise(function (resolve) {
        link.addEventListener("load", function () { settle(link); resolve(true); });
        link.addEventListener("error", function () { settle(link); resolve(false); });
      });
      links.push(link);
      doc.head.appendChild(link);
    }

    return {
      apply,
      /** Re-reads the current user style's file; nothing for built-in styles. */
      reload() { if (styleInfo(current, 0).href) apply(current, true); },
      /** Resolves true once the user style has loaded (or there is none), false if it failed or timed out. */
      whenLoaded(timeoutMs) {
        return Promise.race([loaded, new Promise(function (r) { later(function () { r(false); }, timeoutMs); })]);
      },
      get current() { return current; },
    };
  }

  const core = { literalMask, sourceLines, offsetOfPoint, pointOfOffset, ownLineRanges, blockSourceText, alignTexts, renderedToSource, sourceToRendered, blockIndexOfOffset,
    monotonicIndices, findInSegments, createFinder, countLines, reportLine, rewriteSrcset, createRenderer, rewriteUrl, splitFrontMatter, parseFrontMatter, slugify, lineToOffset, offsetToLine,
    isRemoteUrl, srcsetUrls, remoteUrlsOf, countRemoteContent, isUserStyleFileName, styleInfo, createStyleSwitcher,
    cssUrls, cssRemoteUrls, isMarpDeck, slideLineRanges, slideSizeOf, createSlideRenderer };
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
  // Marp slides: the same rules, plus what Marp's output is made of. Each slide is an <svg> holding a
  // <foreignObject>; Marp's runtime needs is="marp-h1" / is="marp-pre" (auto-scaling) and MathJax
  // writes <mjx-container>. Marp has already filtered the deck's own HTML through its allowlist.
  const PURIFY_SLIDES_CFG = Object.assign({}, PURIFY_CFG, {
    RETURN_DOM_FRAGMENT: true,
    ADD_TAGS: ["foreignObject"],
    ADD_ATTR: PURIFY_CFG.ADD_ATTR.concat(["is"]),
    CUSTOM_ELEMENT_HANDLING: {
      tagNameCheck: /^(marp|mjx)-/,
      attributeNameCheck: /^(jax|display|justify|width)$/,
      allowCustomizedBuiltInElements: true,
    },
  });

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
      el: (i) => items[i].el,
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
    if (mirrorRange) requestAnimationFrame(function () { try { placeCaret(); } catch (e) { /* repainted below */ } });
    clearTimeout(realignTimer);
    realignTimer = setTimeout(function () {
      if (drivenLine !== null) {
        try { applyScrollToLine(drivenLine); } catch (e) { console.error("Diptych: realign failed", e); }
      }
      if (mirrorRequest) safePaintMirror(); // diagrams and the like may have replaced the mapped nodes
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

  // --- Remote content blocking (PLAN.md 11.2) ----------------------------------------------------
  // The app sets data-remote-blocked on <html> while its content rule list is installed. Each blocked
  // image gets a placeholder before it that preview.css shows as the alt text in a dashed box (the
  // text is generated content, so find, selection and copy never see it) while the image is hidden.
  let remoteCount = 0;
  const remoteBlocked = () => document.documentElement.hasAttribute("data-remote-blocked");

  function markBlockedImages(root) {
    for (const img of root.querySelectorAll("img")) {
      const parent = img.parentNode;
      const picture = parent && parent.nodeName === "PICTURE" ? parent : null;
      const remote = remoteUrlsOf(img).length > 0
        || (picture && Array.from(picture.querySelectorAll("source")).some((s) => remoteUrlsOf(s).length > 0));
      if (!remote) continue;
      const alt = img.getAttribute("alt") || "";
      const box = document.createElement("span");
      box.className = "dt-remote-image";
      box.setAttribute("data-alt", alt);
      box.setAttribute("role", "img");
      box.setAttribute("aria-label", alt || "Blocked remote image");
      box.title = "Remote image blocked";
      const anchor = picture || img;
      anchor.parentNode.insertBefore(box, anchor);
      img.setAttribute("data-dt-remote", "");
    }
  }

  function showError(prefix, err) {
    const msg = (err && err.stack) ? String(err.stack) : String(err);
    content.innerHTML = '<div class="render-error"><strong>' + escapeHtml(prefix) + "</strong>\n" + escapeHtml(msg) + "</div>";
    invalidate();
    clearBlockInfo();
    try { clearMirrorMarks(); } catch (e) { /* nothing to clear */ }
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
    clearBlockInfo();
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
    font: ["auto", "system", "serif", "mono"], // auto: the style's own font (no font rule)
    width: ["narrow", "medium", "wide", "full"],
    theme: ["auto", "light", "dark", "sepia"],
  };

  // --- Marp slides (lazy; issue #4) ----------------------------------------------------------------
  // In slide mode #content loses .markdown-body, so Diptych's style, font, width and theme never reach
  // the slides (every rule of theirs is scoped to .markdown-body); Marp's CSS is scoped to div.marpit.
  // Each slide's <svg> carries data-line-start/end, so scroll sync and find work as for any block.
  let slideMode = false;
  let slideRenderer = null;
  let marpRuntime = null;
  let marpLoading = null;
  let marpStyle = null;

  function loadMarp() {
    if (window.MarpCore) return Promise.resolve(window.MarpCore);
    if (!marpLoading) {
      marpLoading = new Promise(function (resolve, reject) {
        const s = document.createElement("script");
        s.src = SCRIPT_BASE + "vendor/marp/marp.bundle.js";
        s.onload = function () { window.MarpCore ? resolve(window.MarpCore) : reject(new Error("Marp did not initialise.")); };
        s.onerror = function () { marpLoading = null; reject(new Error("Could not load Marp.")); };
        document.head.appendChild(s);
      });
    }
    return marpLoading;
  }

  function setSlideMode(on) {
    if (on === slideMode) return;
    slideMode = on;
    content.classList.toggle("markdown-body", !on);
    content.classList.toggle("dt-slides", on);
    if (on) document.documentElement.setAttribute("data-slides", "");
    else document.documentElement.removeAttribute("data-slides");
    if (!on && marpStyle) marpStyle.textContent = "";
    if (on) clearMirrorMarks();
  }

  /** The deck as a sanitised fragment, with each slide's source lines. Marp must be loaded. */
  function slides() {
    if (!slideRenderer) slideRenderer = createSlideRenderer({ Marp: window.MarpCore.Marp, katexFontPath: SCRIPT_BASE + "vendor/katex/fonts/" });
    if (!purify) throw new Error("The sanitiser did not load.");
    return slideRenderer;
  }

  function renderSlides(src) {
    const out = slides().render(src);
    if (!marpStyle) {
      marpStyle = document.createElement("style");
      marpStyle.id = "dt-marp-style";
      document.head.appendChild(marpStyle);
    }
    marpStyle.textContent = out.css;
    const node = purify.sanitize(out.html, PURIFY_SLIDES_CFG);
    const ranges = slideLineRanges(out.starts, countLines(src));
    node.querySelectorAll("svg[data-marpit-svg]").forEach(function (svg, i) {
      if (!ranges[i]) return;
      svg.setAttribute("data-line-start", String(ranges[i][0]));
      svg.setAttribute("data-line-end", String(ranges[i][1]));
    });
    return { node, remote: cssRemoteUrls(out.css).length };
  }

  /** After the slides are in the page: auto-scaling and the WebKit polyfill (Marp's runtime). */
  function updateMarpRuntime() {
    if (!window.MarpCore) return;
    if (!marpRuntime) marpRuntime = window.MarpCore.browser(content);
    else marpRuntime.update();
  }

  /** Inline style attributes that load remote images (Marp backgrounds). */
  function countRemoteStyles(root) {
    let count = 0;
    for (const el of root.querySelectorAll("[style]")) count += cssRemoteUrls(el.getAttribute("style")).length;
    return count;
  }

  /** Tell the host the slide size (null when not a deck): PDF and print use it as the paper size. */
  function reportSlideSize() {
    const svg = slideMode ? content.querySelector("svg[data-marpit-svg]") : null;
    const size = svg ? slideSizeOf(svg.getAttribute("viewBox")) : null;
    post(size ? { type: "slide-size", width: size.width, height: size.height } : { type: "slide-size" });
  }


  /**
   * Printing a deck: lay the slides out on screen at the printed page's width, so Marp's WebKit polyfill,
   * which scales each slide from its size on screen, computes the scale the page needs. The paper is the
   * slide at 0.75 pt per CSS pixel, with no margins, and WebKit lays a printed page out at 1.25 CSS px per
   * pt (its minimum shrink factor): a 1280 px slide prints 1200 px wide. Resolves once the polyfill has run.
   */
  function setSlidePrintLayout(on) {
    const root = document.documentElement;
    if (!on) {
      root.removeAttribute("data-slide-print");
      root.style.removeProperty("--dt-slide-print-width");
      return Promise.resolve();
    }
    const svg = content.querySelector("svg[data-marpit-svg]");
    const size = svg ? slideSizeOf(svg.getAttribute("viewBox")) : null;
    if (!size) return Promise.resolve();
    root.style.setProperty("--dt-slide-print-width", (size.width * 0.75 * 1.25) + "px");  
    root.setAttribute("data-slide-print", "");
    if (marpRuntime) marpRuntime.update();
    const frames = new Promise(function (r) { requestAnimationFrame(function () { requestAnimationFrame(r); }); });
    return Promise.race([frames, new Promise(function (r) { setTimeout(r, 300); })]);
  }

  /** Printing: wait (at most timeoutMs) for the slides' background images, which are CSS, not <img>. */
  function slideBackgroundsLoaded(timeoutMs) {
    const urls = new Set();
    for (const el of content.querySelectorAll("[style]")) for (const u of cssUrls(el.getAttribute("style"))) urls.add(u);
    if (urls.size === 0) return Promise.resolve(true);
    const all = Promise.all(Array.from(urls, function (u) {
      return new Promise(function (resolve) { const i = new Image(); i.onload = i.onerror = resolve; i.src = u; });
    }));
    return Promise.race([all, new Promise(function (r) { setTimeout(r, timeoutMs); })]);
  }

  // The style (PLAN.md 11.1): data-style on <html> and, for a user style, its <link>.
  const styles = createStyleSwitcher({ document, onLayoutChange: function () { layoutChanged(); } });
  function applyReadingSettings(s) {
    const root = document.documentElement;
    const prevTheme = mermaidTheme();
    for (const k of ["font", "width", "theme"]) {
      const v = s && READING[k].includes(s[k]) ? s[k] : READING[k][k === "width" ? 1 : 0];
      root.setAttribute("data-" + k, v);
    }
    styles.apply(s && s.style, false);
    if (mermaidTheme() !== prevTheme) rethemeMermaid();
    layoutChanged();
  }

  // --- Public API ------------------------------------------------------------------------------
  let lastMarkdown = null;
  let pendingDeck = null; // the latest deck to render once Marp has loaded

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

  // --- Selection mirroring (Split view) ----------------------------------------------------------
  // The user's own selection here is reported as {type: "selection", start, end} (source points); the
  // host only acts on it while the preview has focus. The editor's selection arrives through
  // Diptych.mirrorSelection and is drawn without touching the page's selection or focus: a custom
  // highlight for a range, an overlay bar for a caret. Neither changes the DOM inside #content.
  const MIRROR = "dt-mirror";
  // Generated text with no counterpart in the source (maths, diagrams, callout titles).
  const MIRROR_SKIP_CLASSES = ["katex", "callout-title", "mermaid-error", "eqno", "footnote-backref"];
  let mirrorRequest = null;   // the editor's selection, re-applied after renders and layout changes
  let mirrorRange = null;     // the caret's live range, for repositioning
  let caretEl = null;
  let lastReported = "";
  let sourceCache = { md: null, lines: null };
  let blockInfoCache = new WeakMap();
  const clearBlockInfo = () => { blockInfoCache = new WeakMap(); };

  function sourceInfo() {
    if (lastMarkdown === null) return null;
    if (sourceCache.md !== lastMarkdown) sourceCache = { md: lastMarkdown, lines: sourceLines(lastMarkdown) };
    return sourceCache;
  }

  function skipsMirrorText(el) {
    const tag = String(el.tagName).toUpperCase();
    if (tag === "SVG" || tag === "MATH" || FIND_SKIP_TAGS.has(tag)) return true;
    if (el.hasAttribute && el.hasAttribute("hidden")) return true;
    return !!el.classList && MIRROR_SKIP_CLASSES.some((c) => el.classList.contains(c));
  }

  /** A block's own text nodes (nested blocks left out), its source text, and their alignment. */
  function blockInfo(el) {
    const cached = blockInfoCache.get(el);
    if (cached && (cached.nodes.length === 0 || cached.nodes[0].isConnected)) return cached;
    const si = sourceInfo();
    if (!si) return null;
    const start = Number(el.getAttribute("data-line-start"));
    const end = Number(el.getAttribute("data-line-end"));
    if (!Number.isFinite(start) || !Number.isFinite(end)) return null;
    const nodes = [], starts = [], nested = [];
    let text = "";
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
      acceptNode(n) {
        if (n.nodeType !== 1) return NodeFilter.FILTER_ACCEPT;
        if (n.hasAttribute("data-line-start")) {
          nested.push([Number(n.getAttribute("data-line-start")), Number(n.getAttribute("data-line-end"))]);
          return NodeFilter.FILTER_REJECT;
        }
        return skipsMirrorText(n) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP;
      },
    });
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      if (!n.data) continue;
      nodes.push(n);
      starts.push(text.length);
      text += n.data;
    }
    const source = blockSourceText(si.md, si.lines, ownLineRanges(start, end, nested));
    // Code blocks are literal: nothing in them is markup to mask.
    const code = String(el.tagName).toUpperCase() === "PRE";
    const info = { el, start, end, nodes, starts, text, source, map: cachedAlignment(text, source.text, code) };
    blockInfoCache.set(el, info);
    return info;
  }

  // Alignments by text, so they survive renders (every render makes new elements, and the layout repaint
  // after it maps the same blocks again). A block being typed in misses, but code blocks align linearly.
  const ALIGN_CACHE_MAX = 32;
  const alignCache = new Map();
  function cachedAlignment(text, source, code) {
    const key = (code ? "c" : "t") + text.length + "\u0000" + text + "\u0000" + source;
    let map = alignCache.get(key);
    if (map) { alignCache.delete(key); alignCache.set(key, map); return map; } // most recently used last
    map = alignTexts(text, source, { code });
    if (alignCache.size >= ALIGN_CACHE_MAX) alignCache.delete(alignCache.keys().next().value);
    alignCache.set(key, map);
    return map;
  }

  /** Rendered offset (into blockInfo's text) of a DOM point inside the block. */
  function renderedOffsetIn(info, node, offset) {
    const at = document.createRange();
    at.setStart(node, offset);
    let r = 0;
    for (let k = 0; k < info.nodes.length; k++) {
      const t = info.nodes[k];
      if (t === node) return r + Math.min(offset, t.data.length);
      if (at.comparePoint(t, t.data.length) <= 0) { r += t.data.length; continue; } // wholly before the point
      break;
    }
    return r;
  }

  /** Source point of a DOM point, or null outside the rendered document. */
  function sourcePointOf(node, offset, isEnd) {
    const si = sourceInfo();
    if (!si || !node || !content.contains(node) || node === content) return null;
    const el = (node.nodeType === 1 ? node : node.parentNode).closest("[data-line-start]");
    if (el && content.contains(el)) {
      const info = blockInfo(el);
      if (info) {
        const q = renderedToSource(info.map, renderedOffsetIn(info, node, offset), isEnd);
        return pointOfOffset(si.lines, info.source.pos[q]);
      }
    }
    // Raw HTML and the like: fall back to the scroll mapping's line at the point's height.
    const range = document.createRange();
    range.setStart(node, offset);
    const rect = range.getBoundingClientRect();
    const element = node.nodeType === 1 ? node : node.parentNode;
    const top = (rect.height > 0 ? rect.top : element.getBoundingClientRect().top) + scroller().scrollTop;
    return { line: Math.min(Math.floor(offsetToLine(blocks(), top)), si.lines.starts.length - 1), column: 0 };
  }

  /** DOM point for rendered offset `r` of a block (between two nodes: the end of one for an end, else the next's start). */
  function domPointIn(info, r, isEnd) {
    if (info.nodes.length === 0) return { node: info.el, offset: isEnd ? info.el.childNodes.length : 0 };
    for (let k = 0; k < info.nodes.length; k++) {
      const s = info.starts[k], len = info.nodes[k].data.length;
      if (r < s + len || (r === s + len && (isEnd || k === info.nodes.length - 1))) {
        return { node: info.nodes[k], offset: Math.max(0, r - s) };
      }
    }
    const lastNode = info.nodes[info.nodes.length - 1];
    return { node: lastNode, offset: lastNode.data.length };
  }

  /** DOM point for a source point, via the innermost block holding its line (or the block before it). */
  function domPointOf(point, isEnd) {
    const si = sourceInfo();
    if (!si) return null;
    const b = blocks();
    if (b.count === 0) return { node: content, offset: 0 };
    const line = Math.min(Math.max(Math.floor(Number(point.line) || 0), 0), si.lines.starts.length - 1);
    let lo = 0, hi = b.count - 1;
    if (b.start(0) > line) return domPointIn(blockInfo(b.el(0)) || { el: b.el(0), nodes: [] }, 0, false);
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (b.start(mid) <= line) lo = mid; else hi = mid - 1;
    }
    const info = blockInfo(b.el(lo));
    if (!info) return null;
    if (line >= Math.max(info.end, info.start + 1)) return domPointIn(info, info.text.length, true); // a gap after the block
    const q = blockIndexOfOffset(info.source.pos, offsetOfPoint(si.lines, point.line, point.column));
    return domPointIn(info, sourceToRendered(info.map, q, isEnd), isEnd);
  }

  /** Viewport rect {left, top, height} for a caret at a collapsed range. */
  function caretRect(range) {
    const usable = (r) => r && r.height > 0;
    let r = range.getClientRects()[0];
    if (usable(r)) return { left: r.left, top: r.top, height: r.height };
    const node = range.startContainer, off = range.startOffset;
    if (node.nodeType === 3) {
      const probe = document.createRange();
      if (off < node.data.length) {
        probe.setStart(node, off); probe.setEnd(node, off + 1);
        r = probe.getClientRects()[0];
        if (usable(r)) return { left: r.left, top: r.top, height: r.height };
      }
      if (off > 0) {
        probe.setStart(node, off - 1); probe.setEnd(node, off);
        const rects = probe.getClientRects();
        r = rects[rects.length - 1];
        if (usable(r)) return { left: r.right, top: r.top, height: r.height };
      }
    }
    const el = node.nodeType === 1 ? (node.childNodes[off] && node.childNodes[off].nodeType === 1 ? node.childNodes[off] : node) : node.parentNode;
    const box = el.getBoundingClientRect();
    const lineHeight = parseFloat(getComputedStyle(el).fontSize) * 1.4 || 20;
    return { left: box.left, top: box.top, height: Math.min(box.height || lineHeight, lineHeight) };
  }

  function placeCaret() {
    if (!mirrorRange || !mirrorRange.startContainer.isConnected) { if (caretEl) caretEl.hidden = true; return; }
    if (!caretEl) {
      caretEl = document.createElement("div");
      caretEl.id = "dt-mirror-caret";
      caretEl.setAttribute("aria-hidden", "true");
      document.body.appendChild(caretEl); // outside #content: never exported, copied or searched
    }
    const r = caretRect(mirrorRange);
    const sc = scroller();
    caretEl.style.left = (r.left + sc.scrollLeft) + "px";
    caretEl.style.top = (r.top + sc.scrollTop) + "px";
    caretEl.style.height = r.height + "px";
    caretEl.hidden = false;
  }

  function clearMirrorMarks() {
    if (window.CSS && CSS.highlights) CSS.highlights.delete(MIRROR);
    mirrorRange = null;
    if (caretEl) caretEl.hidden = true;
  }

  /** Draw the editor's selection (mirrorRequest) on the current DOM. */
  function paintMirror() {
    clearMirrorMarks();
    if (!mirrorRequest || slideMode) return; // slides: no mirrored selection (text is laid out by Marp)
    // The page's own selection would compete with the mirror; drop it (the editor is the active pane).
    const sel = window.getSelection && window.getSelection();
    // Its selectionchange is not reported: an empty selection never is. A selection whose report is
    // still pending is the user's, just made: leave it (its report drops this mirror).
    if (sel && sel.rangeCount && !selectionTicking) sel.removeAllRanges();
    const { start, end } = mirrorRequest;
    const caret = start.line === end.line && start.column === end.column;
    const a = domPointOf(start, false);
    const b = caret ? a : domPointOf(end, true);
    if (!a || !b) return;
    const range = document.createRange();
    range.setStart(a.node, a.offset);
    range.setEnd(b.node, b.offset); // an end before the start collapses the range onto it
    if (caret || range.collapsed) {
      range.collapse(true);
      mirrorRange = range;
      placeCaret();
    } else if (window.CSS && CSS.highlights && window.Highlight) {
      const h = new Highlight(range);
      h.priority = -1; // under find highlights
      CSS.highlights.set(MIRROR, h);
    }
  }

  function safePaintMirror() {
    try { paintMirror(); } catch (e) { console.error("Diptych: selection mirror failed", e); }
  }

  let selectionTicking = false;
  document.addEventListener("selectionchange", function () {
    if (selectionTicking) return;
    selectionTicking = true;
    requestAnimationFrame(function () {
      selectionTicking = false;
      try { reportSelection(); } catch (e) { console.error("Diptych: selection report failed", e); }
    });
  });

  /**
   * A selection boundary moved into the document's text: unchanged inside #content, else the first text
   * at or after it (a start) or the last text at or before it (an end), so ⌘A (which starts at <body>)
   * and drags from the margin count. Null when there is no such text.
   */
  function clampToContent(node, offset, isEnd) {
    if (!node) return null;
    if (node !== content && content.contains(node)) return { node, offset };
    const walker = document.createTreeWalker(content, NodeFilter.SHOW_TEXT);
    const first = () => { walker.currentNode = content; return walker.nextNode(); };
    const last = () => { walker.currentNode = content; let n = null; while (walker.lastChild()) n = walker.currentNode; return n; };
    let t;
    if (node === content) {
      if (isEnd) {
        const after = content.childNodes[offset];
        if (after) { walker.currentNode = after; t = walker.previousNode(); } else t = last();
      } else {
        const at = content.childNodes[offset];
        if (!at) return null;
        walker.currentNode = at;
        t = at.nodeType === 3 ? at : walker.nextNode();
      }
    } else {
      const whole = document.createRange();
      whole.selectNodeContents(content);
      let side;
      try { side = whole.comparePoint(node, offset); } catch (e) { return null; }
      if (side < 0) t = isEnd ? null : first();
      else t = isEnd ? last() : null;
    }
    return t ? { node: t, offset: isEnd ? t.data.length : 0 } : null;
  }

  /** The user selected (or clicked) in the page: report it, and stop showing the editor's selection. */
  function reportSelection() {
    if (slideMode) return; // slides: no mirrored selection
    const sel = window.getSelection && window.getSelection();
    if (!sel || sel.rangeCount === 0) return;
    const range = sel.getRangeAt(0);
    // A selection of the page's own makes the page the active pane: the editor's mirror goes, even if
    // the selection cannot be mapped (so a later repaint never wipes it).
    if (!range.collapsed && mirrorRequest) { mirrorRequest = null; clearMirrorMarks(); }
    // A caret outside the text (a click in the margin, WebKit's caret when the page takes focus) says
    // nothing about the source; only a real selection that starts or ends outside it is clamped.
    const inText = (n) => !!n && n !== content && content.contains(n);
    if (range.collapsed && !inText(range.startContainer)) return;
    const a = clampToContent(range.startContainer, range.startOffset, false);
    const b = range.collapsed ? a : clampToContent(range.endContainer, range.endOffset, true);
    if (!a || !b) return;
    const start = sourcePointOf(a.node, a.offset, false);
    if (!start) return;
    let end = range.collapsed ? start : sourcePointOf(b.node, b.offset, true);
    if (!end || end.line < start.line || (end.line === start.line && end.column < start.column)) end = start;
    if (mirrorRequest) { mirrorRequest = null; clearMirrorMarks(); }
    const key = start.line + ":" + start.column + "-" + end.line + ":" + end.column;
    if (key === lastReported) return;
    lastReported = key;
    post({ type: "selection", start, end });
  }

  window.Diptych = {
    render(markdown) {
      try {
        if (!renderer) throw new Error("Renderer failed to initialise (a vendored library did not load).");
        const sc = scroller();
        const keepTop = sc.scrollTop;
        if (markdown !== lastMarkdown) {
          const src = String(markdown == null ? "" : markdown);
          const deck = isMarpDeck(src);
          if (deck && !window.MarpCore) {
            // First deck in this page: load Marp, then render again. The page keeps what it shows.
            pendingDeck = markdown;
            loadMarp().then(function () {
              const md = pendingDeck;
              pendingDeck = null;
              if (md !== null) Diptych.render(md);
            }, function (e) {
              pendingDeck = null;
              showError("Could not load the slide renderer.", e);
              post({ type: "rendered" });
            });
            // No "rendered" yet: it comes with the slides (an off-screen copy waits for it before printing).
            return;
          }
          pendingDeck = null;
          let node;
          let extraRemote = 0;
          if (deck) {
            const slides = renderSlides(src);
            node = slides.node;
            extraRemote = slides.remote;
          } else {
            node = renderer.renderBody(src, { fragment: true });
            if (typeof node === "string") { // no DOMPurify fragment support: parse once via template
              const tpl = document.createElement("template");
              tpl.innerHTML = node;
              node = tpl.content;
            }
          }
          setSlideMode(deck);
          rewriteDom(node);
          remoteCount = countRemoteContent(node) + (deck ? extraRemote + countRemoteStyles(node) : 0);
          if (remoteCount > 0 && remoteBlocked()) markBlockedImages(node);
          processMermaid(node); // cached diagrams are filled in now; the rest finish asynchronously
          // A selection inside the old content collapses onto #content when it is replaced; that is not the
          // user's doing, so drop it instead of letting its selectionchange be reported as a click.
          const sel = window.getSelection && window.getSelection();
          const inside = (n) => !!n && n !== content && content.contains(n);
          const hadPageSelection = !!(sel && sel.rangeCount && (inside(sel.anchorNode) || inside(sel.focusNode)));
          content.replaceChildren(node);
          if (deck) updateMarpRuntime();
          if (hadPageSelection) sel.removeAllRanges();
          totalLines = countLines(src);
          lastMarkdown = markdown;
          invalidate();
          clearBlockInfo();
          safePaintMirror();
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
        remoteCount = 0;
      }
      post({ type: "remote-content", count: remoteCount });
      try { reportSlideSize(); } catch (e) { console.error("Diptych: slide size failed", e); }
      post({ type: "rendered" });
    },

    /**
     * Remote content blocking (PLAN.md 11.2). The app's content rule list does the blocking; this only
     * marks the page so blocked images show their alt text. Takes effect at the next render, which
     * rebuilds the content so images are requested again.
     */
    setRemoteContentBlocked(blocked) {
      const root = document.documentElement;
      if (!!blocked === root.hasAttribute("data-remote-blocked")) return;
      if (blocked) root.setAttribute("data-remote-blocked", ""); else root.removeAttribute("data-remote-blocked");
      lastMarkdown = null;
    },

    /** Reading settings: {font, width, theme, style}. Attributes on <html> that preview.css keys off. */
    setReadingSettings(settings) {
      try { applyReadingSettings(settings); } catch (e) { console.error("Diptych.setReadingSettings failed", e); }
    },
    /** The chosen user style's file was saved: load it again (the document is not re-rendered). */
    reloadUserStyle() {
      try { styles.reload(); } catch (e) { console.error("Diptych.reloadUserStyle failed", e); }
    },
    /** Resolves once the user style sheet has loaded or failed (or after 5 s), for printing. */
    styleLoaded() {
      return styles.whenLoaded(5000);
    },

    /** Printing is always light: re-render diagrams with the light theme, then restore afterwards. */
    async preparePrint() {
      printMode = true;
      finder.suspend(); // no find highlights on paper
      try { await rethemeMermaid(); } catch (e) { console.error("Diptych.preparePrint failed", e); }
      if (slideMode) {
        try { await setSlidePrintLayout(true); } catch (e) { console.error("Diptych.preparePrint: slide layout failed", e); }
        try { await slideBackgroundsLoaded(8000); } catch (e) { /* print what there is */ }
      }
      return true;
    },
    endPrint() {
      printMode = false;
      if (document.documentElement.hasAttribute("data-slide-print")) {
        setSlidePrintLayout(false);
        layoutChanged();
      }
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

    /**
     * Split view: show the editor's selection, {start, end} as source points {line, column} (equal for
     * a caret), or clear it with null. Drawn over the page; never scrolls, focuses or posts anything.
     */
    mirrorSelection(selection) {
      try {
        const point = (p) => ({ line: Number(p.line) || 0, column: Number(p.column) || 0 });
        mirrorRequest = selection && selection.start && selection.end
          ? { start: point(selection.start), end: point(selection.end) } : null;
        lastReported = ""; // a later click on the same spot in the page is news again
        paintMirror();
      } catch (e) { console.error("Diptych.mirrorSelection failed", e); }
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

    /**
     * Marp decks (issue #4): a Promise of {html, css} for a standalone deck (sanitised slides with original
     * URLs, and Marp's CSS), or of null when `markdown` is not a deck (or Marp failed: the host then exports
     * the document as usual).
     */
    async slideDeckForExport(markdown) {
      try {
        const src = String(markdown == null ? "" : markdown);
        if (!isMarpDeck(src)) return null;
        await loadMarp();
        const out = slides().render(src);
        const html = purify.sanitize(out.html, Object.assign({}, PURIFY_SLIDES_CFG, { RETURN_DOM_FRAGMENT: false }));
        return { html: String(html), css: out.css };
      } catch (e) {
        console.error("Diptych.slideDeckForExport failed", e);
        return null;
      }
    },
  };

  post({ type: "ready" });
})(typeof window !== "undefined" ? window : globalThis);
