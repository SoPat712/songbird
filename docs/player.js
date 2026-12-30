// Plays the drawing of the player on the front page: the lyrics of a few songs, without sound.
(() => {
  const demo = document.querySelector("[data-demo]");
  if (!demo) return;
  const hero = demo.closest(".hero");
  const clouds = [...hero.querySelectorAll(".clouds")];
  const bar = demo.querySelector("input");
  const play = demo.querySelector("[data-play]");
  const elapsed = demo.querySelector("[data-elapsed]");
  const left = demo.querySelector("[data-left]");
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  const lead = 0.35; // a line comes up a moment before it is sung

  // Cuts each line into words and gives every word its part of the line's time.
  const songs = [...demo.querySelectorAll(".song")].map((element) => ({
    element,
    length: Number(element.dataset.length),
    lines: [...element.querySelectorAll(".lines p")].map((row) => {
      const words = row.textContent.trim().split(" ");
      const weights = row.dataset.weights?.split(" ").map(Number) ?? words.map((word) => word.length + 1.5);
      const total = weights.reduce((sum, weight) => sum + weight, 0);
      const from = Number(row.dataset.from);
      const span = Number(row.dataset.to) - from;
      let sung = 0;
      row.textContent = "";
      return {
        row, from, isBack: row.classList.contains("back"),
        words: words.map((text, index) => {
          const node = document.createElement("span");
          node.textContent = text;
          row.append(node, index < words.length - 1 ? " " : "");
          const start = from + (span * sung) / total;
          sung += weights[index];
          return { node, start, end: from + (span * sung) / total, shown: -1 };
        }),
      };
    }),
  }));

  let song = songs[0];
  let time = 0;
  let current = -1;
  let playing = false;
  let isVisible = true;
  let playedOut = 0;
  let last = 0;
  let frame = 0;

  const clock = (seconds) => `${Math.floor(seconds / 60)}:${String(Math.floor(seconds % 60)).padStart(2, "0")}`;

  // Moves the page so that the line being sung stands near the top; the lines under it follow one after another.
  function arrange(index, jumps) {
    const lines = song.lines;
    const y = -(lines[index].row.offsetTop + (index ? -lines[0].words[0].node.offsetTop : 0));
    lines.forEach((line, at) => {
      const isOn = at === index || (line.isBack && at === index + 1);
      line.row.classList.toggle("on", isOn);
      line.row.classList.toggle("sung", at < index);
      line.row.style.setProperty("--y", `${y}px`);
      line.row.style.setProperty("--far", Math.min(4, Math.abs(at - index)));
      line.row.style.setProperty("--wait", jumps ? "0s" : `${Math.max(0, at - index + 1) * 0.035}s`);
    });
  }

  function draw(jumps = false) {
    const lines = song.lines;
    let index = 0;
    lines.forEach((line, at) => { if (!line.isBack && line.from - lead <= time) index = at; });
    if (index !== current || jumps) arrange(current = index, jumps);
    for (const line of lines) {
      for (const word of line.words) {
        const part = Math.min(1, Math.max(0, (time - word.start) / (word.end - word.start)));
        if (part !== word.shown) word.node.style.setProperty("--p", word.shown = part);
      }
    }
    if (document.activeElement !== bar || Math.abs(bar.value - time) >= 0.1) bar.value = time;
    bar.style.setProperty("--at", `${(100 * time) / song.length}%`);
    const now = clock(time);
    if (elapsed.textContent !== now) {
      elapsed.textContent = now;
      left.textContent = `-${clock(song.length - time)}`;
      bar.setAttribute("aria-valuetext", `${now} of ${clock(song.length)}`);
    }
  }

  function snap(change) {
    demo.classList.add("snap");
    change();
    void demo.offsetHeight;
    demo.classList.remove("snap");
  }

  function open(index) {
    song.element.hidden = true;
    song = songs[(index + songs.length) % songs.length];
    song.element.hidden = false;
    clouds.forEach((cloud, at) => cloud.classList.toggle("on", at === songs.indexOf(song)));
    hero.style.setProperty("--art", clouds[songs.indexOf(song)].style.getPropertyValue("--art"));
    bar.max = song.length;
    time = 0;
    snap(() => draw(true));
  }

  function tick(now) {
    frame = 0;
    time += Math.min(0.1, (now - last) / 1000);
    last = now;
    if (time >= song.length) {
      playedOut += 1;
      open(songs.indexOf(song) + 1);
      // Once through all the songs is enough to show it; after that it waits to be asked.
      if (playedOut >= songs.length) setPlaying(false);
    } else {
      draw();
    }
    run();
  }

  function run() {
    const goes = playing && isVisible && !document.hidden;
    hero.classList.toggle("drifting", goes);
    if (goes && !frame) {
      last = performance.now();
      frame = requestAnimationFrame(tick);
    }
  }

  function setPlaying(value) {
    playing = value;
    hero.classList.toggle("playing", value);
    play.setAttribute("aria-label", value ? "Pause" : "Play");
    run();
  }

  play.addEventListener("click", () => { playedOut = 0; setPlaying(!playing); });
  demo.querySelectorAll("[data-skip]").forEach((button) => {
    button.addEventListener("click", () => { playedOut = 0; open(songs.indexOf(song) + Number(button.dataset.skip)); });
  });
  bar.addEventListener("input", () => { time = Number(bar.value); draw(); });
  songs.forEach(({ lines }) => lines.forEach((line) => {
    line.row.addEventListener("click", () => { time = line.from; playedOut = 0; draw(true); setPlaying(true); });
  }));
  new IntersectionObserver(([entry]) => { isVisible = entry.isIntersecting; run(); }).observe(demo);
  document.addEventListener("visibilitychange", run);
  new ResizeObserver(() => snap(() => draw(true))).observe(demo);

  demo.querySelector(".panel").hidden = false;
  if (still.matches) {
    // Reduce Motion: the page opens in the middle of a line and stays there until Play is pressed.
    time = 7;
    draw(true);
  } else {
    // The headline is sung first.
    setTimeout(() => setPlaying(true), 2600);
  }
})();
