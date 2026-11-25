// The live demo in the hero: a tiny Markdown renderer, raw-side syntax colouring,
// view-mode buttons and scroll sync. It covers the common subset only; the app itself
// uses a full GitHub-flavoured renderer.
(() => {
  const source = document.getElementById("source");
  const highlight = document.getElementById("highlight");
  const rendered = document.getElementById("rendered");
  const panes = document.querySelector(".demo__panes");
  const buttons = document.querySelectorAll(".segmented button");
  if (!source || !rendered) return;

  const escape = (s) =>
    s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

  const safeUrl = (url) => (/^(https?:|mailto:|#|\.{0,2}\/|[\w-]+(\.\w+)?$)/i.test(url) ? url : "#");

  // ---------- Inline ----------
  function inline(text) {
    const codes = [];
    let s = escape(text).replace(/`([^`]+)`/g, (_, c) => `\u0000${codes.push(c) - 1}\u0000`);
    s = s
      .replace(/\[([^\]]+)\]\(([^)\s]+)\)/g, (_, t, u) => `<a href="${safeUrl(u)}">${t}</a>`)
      .replace(/(^|[\s(])(https?:\/\/[^\s<)]+)/g, '$1<a href="$2">$2</a>')
      .replace(/\*\*\*(.+?)\*\*\*/g, "<strong><em>$1</em></strong>")
      .replace(/\*\*(.+?)\*\*|__(.+?)__/g, (_, a, b) => `<strong>${a ?? b}</strong>`)
      .replace(/(^|[^\w*])\*(?!\s)(.+?)\*(?!\w)/g, "$1<em>$2</em>")
      .replace(/(^|\W)_(?!\s)(.+?)_(?!\w)/g, "$1<em>$2</em>")
      .replace(/~~(.+?)~~/g, "<del>$1</del>");
    return s.replace(/\u0000(\d+)\u0000/g, (_, i) => `<code>${codes[i]}</code>`);
  }

  // ---------- Blocks ----------
  const isTableSep = (l) => /^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$/.test(l);
  const cells = (l) => l.trim().replace(/^\||\|$/g, "").split("|").map((c) => c.trim());
  const listItem = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/;

  function render(md) {
    const lines = md.replace(/\r\n?/g, "\n").split("\n");
    const out = [];
    let i = 0;

    while (i < lines.length) {
      const line = lines[i];

      if (!line.trim()) { i++; continue; }

      const fence = line.match(/^\s*(```|~~~)\s*([\w-]*)/);
      if (fence) {
        const body = [];
        i++;
        while (i < lines.length && !lines[i].trim().startsWith(fence[1])) body.push(lines[i++]);
        i++;
        out.push(`<pre><code>${escape(body.join("\n"))}</code></pre>`);
        continue;
      }

      const heading = line.match(/^(#{1,6})\s+(.*?)\s*#*\s*$/);
      if (heading) {
        const n = heading[1].length;
        out.push(`<h${n}>${inline(heading[2])}</h${n}>`);
        i++;
        continue;
      }

      if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) { out.push("<hr>"); i++; continue; }

      if (line.includes("|") && i + 1 < lines.length && isTableSep(lines[i + 1])) {
        const head = cells(line);
        i += 2;
        const rows = [];
        while (i < lines.length && lines[i].includes("|") && lines[i].trim()) rows.push(cells(lines[i++]));
        out.push(
          "<table><thead><tr>" + head.map((c) => `<th>${inline(c)}</th>`).join("") + "</tr></thead><tbody>" +
          rows.map((r) => "<tr>" + head.map((_, k) => `<td>${inline(r[k] ?? "")}</td>`).join("") + "</tr>").join("") +
          "</tbody></table>"
        );
        continue;
      }

      if (/^\s*>/.test(line)) {
        const body = [];
        while (i < lines.length && /^\s*>/.test(lines[i])) body.push(lines[i++].replace(/^\s*>\s?/, ""));
        const callout = body[0]?.match(/^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*$/i);
        if (callout) {
          const title = callout[1][0].toUpperCase() + callout[1].slice(1).toLowerCase();
          out.push(`<blockquote class="callout"><p class="callout__title">${title}</p>${render(body.slice(1).join("\n"))}</blockquote>`);
        } else {
          out.push(`<blockquote>${render(body.join("\n"))}</blockquote>`);
        }
        continue;
      }

      const first = line.match(listItem);
      if (first) {
        const ordered = /\d/.test(first[2]);
        const items = [];
        while (i < lines.length) {
          const m = lines[i].match(listItem);
          if (m && /\d/.test(m[2]) === ordered) { items.push(m[3]); i++; }
          else if (lines[i].trim() && /^\s{2,}/.test(lines[i]) && items.length) { items[items.length - 1] += " " + lines[i].trim(); i++; }
          else break;
        }
        const tag = ordered ? "ol" : "ul";
        out.push(`<${tag}>` + items.map((text) => {
          const task = text.match(/^\[([ xX])\]\s+(.*)$/);
          return task
            ? `<li class="task"><input type="checkbox" disabled${task[1] !== " " ? " checked" : ""}>${inline(task[2])}</li>`
            : `<li>${inline(text)}</li>`;
        }).join("") + `</${tag}>`);
        continue;
      }

      const para = [];
      while (
        i < lines.length && lines[i].trim() &&
        !/^(#{1,6}\s|\s*>|\s*(```|~~~))/.test(lines[i]) && !listItem.test(lines[i])
      ) para.push(lines[i++].trim());
      out.push(`<p>${inline(para.join(" "))}</p>`);
    }
    return out.join("\n");
  }

  // ---------- Raw-side colouring ----------
  function colour(md) {
    let inFence = false;
    return md.split("\n").map((line) => {
      const e = escape(line);
      if (/^\s*(```|~~~)/.test(line)) { inFence = !inFence; return `<span class="t-code">${e}</span>`; }
      if (inFence) return `<span class="t-code">${e}</span>`;
      const h = e.match(/^(#{1,6})(\s.*)?$/);
      if (h) return `<span class="t-hash">${h[1]}</span><span class="t-head">${h[2] ?? ""}</span>`;
      return e
        .replace(/^(\s*&gt;)+/, '<span class="t-quote">$&</span>')
        .replace(/^(\s*)([-*+]|\d+[.)])(\s+)(\[[ xX]\])?/, (_, sp, mark, gap, box) =>
          `${sp}<span class="t-mark">${mark}</span>${gap}${box ? `<span class="t-box">${box}</span>` : ""}`)
        .replace(/`[^`]+`/g, '<span class="t-code">$&</span>')
        .replace(/(\*\*|__)(?=\S)(.+?)\1/g, '<span class="t-mark">$1</span><strong>$2</strong><span class="t-mark">$1</span>')
        .replace(/\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]/gi, '<span class="t-box">$&</span>')
        .replace(/\|/g, '<span class="t-mark">|</span>');
    }).join("\n") + "\n";
  }

  function update() {
    rendered.innerHTML = render(source.value);
    if (highlight) highlight.innerHTML = colour(source.value);
    syncHighlight();
  }

  // ---------- Scrolling ----------
  function syncHighlight() {
    if (highlight) { highlight.scrollTop = source.scrollTop; highlight.scrollLeft = source.scrollLeft; }
  }

  let leader = null;
  const follow = (from, to) => () => {
    if (leader && leader !== from) return;
    leader = from;
    const range = from.scrollHeight - from.clientHeight;
    to.scrollTop = range > 0 ? (from.scrollTop / range) * (to.scrollHeight - to.clientHeight) : 0;
    clearTimeout(follow.t);
    follow.t = setTimeout(() => (leader = null), 80);
  };
  source.addEventListener("scroll", () => { syncHighlight(); follow(source, rendered)(); });
  rendered.addEventListener("scroll", follow(rendered, source));

  // ---------- Editing ----------
  source.addEventListener("input", update);
  source.addEventListener("keydown", (e) => {
    // Tab inserts two spaces, as an editor would. Escape lets keyboard users leave the field.
    if (e.key === "Tab" && !e.shiftKey && !e.metaKey && !e.altKey && !e.ctrlKey && source.dataset.trap !== "off") {
      e.preventDefault();
      source.setRangeText("  ", source.selectionStart, source.selectionEnd, "end");
      update();
    } else if (e.key === "Escape") {
      source.dataset.trap = "off";
    }
  });
  source.addEventListener("blur", () => delete source.dataset.trap);

  // ---------- View modes ----------
  function setMode(mode) {
    panes.dataset.mode = mode;
    buttons.forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.mode === mode)));
  }
  buttons.forEach((b) => b.addEventListener("click", () => setMode(b.dataset.mode)));
  document.querySelector(".demo")?.addEventListener("keydown", (e) => {
    const mode = { 1: "editor", 2: "split", 3: "preview" }[e.key];
    if (mode && (e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey) { e.preventDefault(); setMode(mode); }
  });

  update();
})();
