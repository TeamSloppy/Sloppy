// Same character spacing, quiet region and wave as ClientNative's ChatASCIIBackground.
// The browser's isolated toolbar also uses this module without the React bundle.
export function attachDesktopField(canvas, protectedWidth, duration = Infinity) {
  const ctx = canvas?.getContext("2d");
  if (!ctx) return;
  const reduced = matchMedia("(prefers-reduced-motion: reduce)");
  const started = performance.now();
  let last = started;
  let frame;
  let visible = false;

  function draw(time) {
    const { width, height } = canvas.getBoundingClientRect();
    const scale = Math.min(window.devicePixelRatio || 1, 2);
    if (!width || !height) return;
    if (canvas.width !== Math.round(width * scale) || canvas.height !== Math.round(height * scale)) {
      canvas.width = Math.round(width * scale);
      canvas.height = Math.round(height * scale);
    }
    ctx.setTransform(scale, 0, 0, scale, 0, 0);
    ctx.clearRect(0, 0, width, height);
    const cols = Math.min(320, Math.max(1, Math.ceil(width / 10)));
    const rows = Math.min(90, Math.max(1, Math.floor(height / 15)));
    const dx = width / cols;
    const quietWidth = Math.min(protectedWidth, width) * .65 + 60;
    const quietHeight = Math.min(230, height * .34);
    const chars = " .:-=+*";
    const ink = getComputedStyle(canvas).color;
    const fade = ctx.createLinearGradient(0, 0, width, 0);
    fade.addColorStop(0, "transparent");
    fade.addColorStop(.12, ink);
    fade.addColorStop(.88, ink);
    fade.addColorStop(1, "transparent");
    ctx.fillStyle = fade;
    ctx.textBaseline = "middle";
    ctx.font = "11px Menlo, monospace";
    ctx.letterSpacing = "0px";
    ctx.letterSpacing = (dx - ctx.measureText("0").width) + "px";
    for (let row = 0; row < rows; row++) {
      const y = (row + .5) * height / rows;
      const v = y / 100;
      const shift = Math.sin(v * .48 + time * .16) * 1.6 - time * .2;
      let text = "";
      for (let col = 0; col < cols; col++) {
        const x = (col + .5) * dx;
        const u = x / 100;
        const wave = Math.sin(u * .62 + shift) + Math.cos(v * .58 - u * .25 + time * .12) * .7;
        const contour = (.5 + .5 * Math.cos(wave * 4.2)) ** 2;
        const distance = Math.hypot((x - width / 2) / quietWidth, (y - height * .43) / quietHeight);
        const quiet = protectedWidth === 0 ? 1 : Math.min(1, Math.max(0, (distance - .65) / .8));
        text += chars[Math.min(chars.length - 1, Math.floor(contour * quiet ** 2 * chars.length))];
      }
      ctx.globalAlpha = .42 * Math.min(1, y / (height * .1), (height - y) / (height * .15));
      ctx.fillText(text, 0, y);
    }
  }

  function tick(now) {
    if (now - last >= 1000 / 12) {
      last = now;
      draw((now - started) / 1000);
    }
    if (now - started < duration) frame = requestAnimationFrame(tick);
  }
  function refresh() {
    cancelAnimationFrame(frame);
    draw(0);
    if (visible && !reduced.matches && !document.hidden && document.hasFocus()) frame = requestAnimationFrame(tick);
  }
  const size = new ResizeObserver(refresh);
  const visibility = new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    refresh();
  });
  size.observe(canvas);
  visibility.observe(canvas);
  reduced.addEventListener("change", refresh);
  document.addEventListener("visibilitychange", refresh);
  window.addEventListener("focus", refresh);
  window.addEventListener("blur", refresh);
  return () => {
    size.disconnect();
    visibility.disconnect();
    cancelAnimationFrame(frame);
    reduced.removeEventListener("change", refresh);
    document.removeEventListener("visibilitychange", refresh);
    window.removeEventListener("focus", refresh);
    window.removeEventListener("blur", refresh);
  };
}
