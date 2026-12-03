// Tapper landing page: scroll reveals, the tapping demo and the rhythm game.
(() => {
  const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)");
  const $ = (s, el = document) => el.querySelector(s);
  const $$ = (s, el = document) => [...el.querySelectorAll(s)];

  // ---------- Nav hairline once the page scrolls ----------
  const nav = $("#nav");
  const onScroll = () => nav.classList.toggle("scrolled", scrollY > 8);
  addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  // ---------- Reveal on scroll ----------
  const revealer = new IntersectionObserver((entries) => {
    for (const e of entries) {
      if (e.isIntersecting) {
        e.target.classList.add("in");
        // Steps animate their own art once they're in view.
        e.target.closest(".step")?.classList.add("in");
        revealer.unobserve(e.target);
      }
    }
  }, { threshold: 0.15, rootMargin: "0px 0px -40px 0px" });
  $$(".reveal").forEach((el) => revealer.observe(el));

  // ---------- Keyboard in the deck ----------
  const keys = $("#keys");
  const rows = [14, 14, 14, 14];
  rows.forEach(() => { for (let i = 0; i < 14; i++) keys.append(document.createElement("i")); });
  const space = document.createElement("i");
  space.className = "space";
  keys.append(space);

  // ---------- Taps → gestures → pop-up ----------
  const actions = {
    left: ["Screenshot", "Last App", "Spotlight"],
    right: ["Next Desktop", "Previous Desktop", "Mission Control"],
  };
  const WINDOW = 350; // ms: taps closer than this make a double or triple tap
  const capsule = $("#capsule");
  const capsuleTitle = $("#capsuleTitle");
  const capsuleMeta = $("#capsuleMeta");
  let hideTimer, gestureTimer;
  let pending = { side: null, count: 0 };

  function ripple(side) {
    const palm = $(`.palm[data-side="${side}"]`);
    palm.classList.remove("tap");
    void palm.offsetWidth; // restart the animation from the start
    palm.classList.add("tap");
  }

  function showCapsule(side, count) {
    const sideChanged = capsule.classList.contains("show") && capsule.dataset.side !== side;
    capsuleTitle.textContent = actions[side][count - 1];
    capsuleMeta.textContent = `${side === "left" ? "Left" : "Right"} · ${count}×`;
    const place = () => {
      capsule.dataset.side = side;
      capsule.style.left = side === "left" ? "27%" : "73%";
      requestAnimationFrame(() => capsule.classList.add("show"));
    };
    if (sideChanged) {
      // Sink on the old side, rise on the new one: same path in and out.
      capsule.classList.remove("show");
      setTimeout(place, reduceMotion.matches ? 120 : 260);
    } else {
      place();
    }
    clearTimeout(hideTimer);
    hideTimer = setTimeout(() => capsule.classList.remove("show"), 1500);
    lightSlot(side, count);
  }

  function lightSlot(side, count) {
    const slot = $(`.map-col[data-side="${side}"] .slot[data-count="${count}"]`);
    if (!slot) return;
    slot.classList.add("lit");
    setTimeout(() => slot.classList.remove("lit"), 900);
  }

  function tap(side) {
    ripple(side);
    if (pending.side && pending.side !== side) finishGesture();
    pending.side = side;
    pending.count = Math.min(3, pending.count + 1);
    clearTimeout(gestureTimer);
    if (pending.count === 3) finishGesture();
    else gestureTimer = setTimeout(finishGesture, WINDOW);
  }

  function finishGesture() {
    clearTimeout(gestureTimer);
    if (pending.side) showCapsule(pending.side, pending.count);
    pending = { side: null, count: 0 };
  }

  // Clicks on the palm rests: respond on press, like a real tap.
  let userTook = false;
  $$(".palm").forEach((p) => {
    p.addEventListener("pointerdown", (e) => {
      e.preventDefault();
      userTook = true;
      tap(p.dataset.side);
    });
    p.addEventListener("keydown", (e) => {
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); userTook = true; tap(p.dataset.side); }
    });
  });

  // ---------- Demo: plays by itself until the visitor tries it ----------
  const script = [["right", 1], ["left", 2], ["right", 3], ["left", 1], ["right", 2], ["left", 3]];
  let step = 0, heroVisible = true;
  new IntersectionObserver(([e]) => { heroVisible = e.isIntersecting; }, { threshold: 0.3 }).observe($("#stage"));

  function playDemo() {
    if (userTook || document.hidden || !heroVisible) return;
    const [side, count] = script[step++ % script.length];
    for (let i = 0; i < count; i++) setTimeout(() => !userTook && tap(side), i * 190);
  }
  setTimeout(playDemo, 1400);
  setInterval(playDemo, 3000);

  // ---------- Rhythm game ----------
  const pad = $("#rhythmPad");
  const strip = $("#strip");
  const verdict = $("#rhythmVerdict");
  const SPAN = 600, MIN = 120;
  let taps = [], resetTimer;

  function mark(ms) {
    const m = document.createElement("div");
    m.className = "mark";
    m.style.left = `${Math.max(1, Math.min(99, (ms / SPAN) * 100))}%`;
    strip.append(m);
    requestAnimationFrame(() => m.classList.add("on"));
  }

  function press() {
    const now = performance.now();
    if (!taps.length || now - taps[0] > SPAN || taps.length >= 3) {
      taps = [];
      $$(".mark", strip).forEach((m) => m.remove());
      verdict.className = "";
    }
    taps.push(now);
    const t = now - taps[0];
    mark(t + 12);
    if (taps.length === 1) {
      verdict.textContent = "Now tap again";
    } else {
      const gap = taps[taps.length - 1] - taps[taps.length - 2];
      const name = taps.length === 3 ? "Triple tap" : "Double tap";
      if (gap <= WINDOW && gap >= MIN) {
        verdict.textContent = `${name} · ${(gap / 1000).toFixed(2)} s apart`;
        verdict.className = "good";
      } else if (gap < MIN) {
        verdict.textContent = "A touch slower";
        verdict.className = "slow";
      } else {
        verdict.textContent = `${(gap / 1000).toFixed(2)} s apart: a little quicker`;
        verdict.className = "slow";
      }
    }
    clearTimeout(resetTimer);
    resetTimer = setTimeout(() => { taps = []; }, 1200);
  }

  pad.addEventListener("pointerdown", (e) => { e.preventDefault(); pad.classList.add("down"); press(); });
  const up = () => pad.classList.remove("down");
  pad.addEventListener("pointerup", up);
  pad.addEventListener("pointerleave", up);
  pad.addEventListener("keydown", (e) => {
    if ((e.key === " " || e.key === "Enter") && !e.repeat) { e.preventDefault(); pad.classList.add("down"); press(); }
  });
  pad.addEventListener("keyup", up);
})();
