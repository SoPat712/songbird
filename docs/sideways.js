// The player on its side: the line beside the cover sizes it, and the lyrics go along line by line.
(() => {
  const player = document.querySelector("[data-turned]");
  if (!player) return;
  const line = player.querySelector("input");
  const verse = player.querySelector(".verse > div");
  const rows = [...verse.children];
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  let current = 0;
  let timer = 0;
  let isVisible = false;
  let wasTouched = false;

  // The line that is sung stands a third of the way down, however the others break.
  function place() {
    verse.style.transform = `translateY(${-rows[current].offsetTop}px)`;
  }

  function size(width) {
    player.style.setProperty("--cover", width);
    place();
  }

  function sing(index) {
    rows[current].classList.remove("on");
    current = index % rows.length;
    rows[current].classList.add("on");
    rows.forEach((row, at) => row.classList.toggle("sung", at < current));
    place();
  }

  function run() {
    clearInterval(timer);
    const goes = isVisible && !document.hidden && !still.matches;
    player.classList.toggle("drifting", goes);
    if (goes) timer = setInterval(() => sing(current + 1), 3400);
  }

  // Once, when it comes into view, the line shows what it is for.
  function show() {
    const [from, to] = [Number(line.value), 218];
    const start = performance.now();
    const step = (now) => {
      if (wasTouched) return;
      const part = Math.min(1, (now - start) / 1300);
      line.value = Math.round(from + (to - from) * (1 - (1 - part) ** 3));
      size(line.value);
      if (part < 1) requestAnimationFrame(step);
    };
    requestAnimationFrame(step);
  }

  line.addEventListener("pointerdown", () => { wasTouched = true; player.classList.add("dragging"); });
  for (const end of ["pointerup", "pointercancel"]) {
    line.addEventListener(end, () => player.classList.remove("dragging"));
  }
  line.addEventListener("input", () => { wasTouched = true; size(line.value); });
  document.addEventListener("visibilitychange", run);
  new ResizeObserver(place).observe(player);

  let wasShown = false;
  new IntersectionObserver(([entry]) => {
    isVisible = entry.isIntersecting;
    run();
    if (isVisible && !wasShown) {
      wasShown = true;
      if (!still.matches) setTimeout(show, 700);
    }
  }, { threshold: 0.5 }).observe(player);

  line.hidden = false;
  size(line.value);
  sing(1);
})();
