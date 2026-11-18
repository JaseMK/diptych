// PHASE 0 STUB — replaced by workstream A. Implements the PLAN.md §3.2 API naively.
(function () {
  const post = (m) => window.webkit?.messageHandlers?.diptych?.postMessage(m);
  const esc = (s) => s.replace(/[&<>]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" }[c]));
  window.Diptych = {
    render(markdown) {
      document.getElementById("content").innerHTML = "<pre>" + esc(markdown) + "</pre>";
      post({ type: "rendered" });
    },
    scrollToLine(line) {},
    renderForExport(markdown) { return "<pre>" + esc(markdown) + "</pre>"; },
  };
  post({ type: "ready" });
})();
