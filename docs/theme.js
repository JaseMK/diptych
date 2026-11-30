// Light/dark switch (the sun/moon button in the menu). A first visit follows the visitor's system
// setting. Clicking switches between light and dark, and the choice is remembered in localStorage; the
// inline script in each page's <head> applies it before the page draws, so there's no flash.
// Screenshots with a dark version (<source media="(prefers-color-scheme: dark)">) follow the choice too.
(() => {
  const KEY = "diptych-theme";
  const root = document.documentElement;
  const system = window.matchMedia("(prefers-color-scheme: dark)");
  const buttons = [...document.querySelectorAll(".theme-toggle")];
  const sources = [...document.querySelectorAll('source[media*="prefers-color-scheme"]')];
  sources.forEach((s) => { s.dataset.media = s.media; });

  const chosen = () => root.dataset.theme;                       // "light", "dark" or undefined
  const isDark = () => (chosen() ? chosen() === "dark" : system.matches);

  function render() {
    const dark = isDark();
    sources.forEach((s) => {
      if (!chosen()) { s.media = s.dataset.media; return; }      // follow the system, as written
      const forDark = s.dataset.media.includes("dark");
      s.media = forDark === dark ? "all" : "not all";
    });
    buttons.forEach((b) => {
      b.dataset.mode = dark ? "dark" : "light";
      const label = dark ? "Switch to light mode" : "Switch to dark mode";
      b.setAttribute("aria-label", label);
      b.title = label;
    });
  }

  buttons.forEach((b) => b.addEventListener("click", () => {
    const next = isDark() ? "light" : "dark";
    root.dataset.theme = next;
    try { localStorage.setItem(KEY, next); } catch (e) { /* private browsing: just this page */ }
    render();
  }));
  system.addEventListener("change", render);
  render();
})();
