// Screenshot carousel: cross-fades between the screenshots every few seconds.
// Pauses while the pointer or keyboard focus is on it, has a Pause button, and doesn't
// advance on its own when the visitor prefers reduced motion. Without JavaScript the
// first screenshot simply stays in place.
(() => {
  const root = document.querySelector(".carousel");
  if (!root) return;
  const slides = [...root.querySelectorAll(".slide")];
  const caption = root.querySelector(".carousel__caption");
  const controls = root.querySelector(".carousel__controls");
  const pause = root.querySelector(".carousel__pause");
  const buttons = [...root.querySelectorAll("[data-slide]")];
  const INTERVAL = 6000;
  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

  let current = 0;
  let timer = null;
  let pausedByUser = reduceMotion.matches;
  let hovering = false;

  function show(index) {
    current = (index + slides.length) % slides.length;
    slides.forEach((slide, i) => {
      const active = i === current;
      slide.classList.toggle("is-active", active);
      if (active) slide.removeAttribute("aria-hidden"); else slide.setAttribute("aria-hidden", "true");
    });
    buttons.forEach((b, i) => (i === current ? b.setAttribute("aria-current", "true") : b.removeAttribute("aria-current")));
    caption.textContent = slides[current].dataset.caption;
  }

  function schedule() {
    clearInterval(timer);
    timer = null;
    if (!pausedByUser && !hovering) timer = setInterval(() => show(current + 1), INTERVAL);
  }

  function setPaused(paused) {
    pausedByUser = paused;
    pause.setAttribute("aria-pressed", String(paused));
    pause.textContent = paused ? "Play" : "Pause";
    schedule();
  }

  buttons.forEach((b, i) => b.addEventListener("click", () => { show(i); schedule(); }));
  pause.addEventListener("click", () => setPaused(!pausedByUser));

  root.addEventListener("pointerenter", () => { hovering = true; schedule(); });
  root.addEventListener("pointerleave", () => { hovering = false; schedule(); });
  root.addEventListener("focusin", () => { hovering = true; schedule(); });
  root.addEventListener("focusout", (e) => {
    if (!root.contains(e.relatedTarget)) { hovering = false; schedule(); }
  });
  root.addEventListener("keydown", (e) => {
    if (e.key === "ArrowRight") { show(current + 1); schedule(); }
    if (e.key === "ArrowLeft") { show(current - 1); schedule(); }
  });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) { clearInterval(timer); timer = null; } else schedule();
  });

  controls.hidden = false;
  root.classList.add("is-ready");
  setPaused(pausedByUser);
})();
