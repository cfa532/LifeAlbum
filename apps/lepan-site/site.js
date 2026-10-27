// LePan website behaviour. Served as a same-origin file because the sites'
// Content-Security-Policy allows scripts only from 'self', never inline.
(() => {
  const reduceMotion = () => matchMedia("(prefers-reduced-motion: reduce)").matches;

  // Homepage: app screenshot carousel.
  const tour = document.querySelector(".app-tour");
  if (tour) {
    const slides = [...tour.querySelectorAll(".tour-slide")];
    const dots = [...tour.querySelectorAll(".tour-dots button")];
    let index = 0, timer;
    const go = n => {
      index = (n + slides.length) % slides.length;
      slides.forEach((slide, k) => { slide.hidden = k !== index; });
      dots.forEach((dot, k) => k === index ? dot.setAttribute("aria-current", "true") : dot.removeAttribute("aria-current"));
    };
    const play = () => { clearInterval(timer); if (!reduceMotion()) timer = setInterval(() => go(index + 1), 5000); };
    tour.querySelector(".tour-prev").addEventListener("click", () => { go(index - 1); play(); });
    tour.querySelector(".tour-next").addEventListener("click", () => { go(index + 1); play(); });
    dots.forEach((dot, k) => dot.addEventListener("click", () => { go(k); play(); }));
    tour.addEventListener("mouseenter", () => clearInterval(timer));
    tour.addEventListener("mouseleave", play);
    tour.addEventListener("focusin", () => clearInterval(timer));
    let startX = null;
    tour.addEventListener("pointerdown", e => { startX = e.clientX; });
    tour.addEventListener("pointerup", e => {
      if (startX !== null && Math.abs(e.clientX - startX) > 40) { go(index + (e.clientX < startX ? 1 : -1)); play(); }
      startX = null;
    });
    play();
  }

  // Homepage: feature row, with side arrows while more cards are hidden.
  const row = document.querySelector(".features .grid");
  const prev = document.querySelector(".scroll-prev"), next = document.querySelector(".scroll-next");
  if (row && prev && next) {
    const update = () => {
      prev.hidden = row.scrollLeft < 4;
      next.hidden = row.scrollLeft + row.clientWidth >= row.scrollWidth - 4;
    };
    const step = direction => {
      const card = row.querySelector(".card");
      const gap = parseFloat(getComputedStyle(row).columnGap) || 0;
      row.scrollBy({ left: direction * (card.offsetWidth + gap), behavior: reduceMotion() ? "auto" : "smooth" });
    };
    prev.addEventListener("click", () => step(-1));
    next.addEventListener("click", () => step(1));
    row.addEventListener("scroll", update, { passive: true });
    addEventListener("resize", update);
    update();
  }

  // Language menu: close it when clicking elsewhere or pressing Escape.
  const menus = [...document.querySelectorAll(".lang-menu")];
  document.addEventListener("click", e => menus.forEach(m => { if (m.open && !m.contains(e.target)) m.open = false; }));
  document.addEventListener("keydown", e => {
    if (e.key === "Escape") menus.forEach(m => { if (m.open) { m.open = false; m.querySelector("summary").focus(); } });
  });

  // Guides: a link to a folded topic (#help, #devices…) opens it.
  const openTarget = () => {
    const id = decodeURIComponent(location.hash.slice(1));
    const target = id && document.getElementById(id);
    if (target && target.tagName === "DETAILS") target.open = true;
  };
  addEventListener("hashchange", openTarget);
  openTarget();
})();
