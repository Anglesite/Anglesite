// The motion of the canvas backgrounds (ParticleField, AuroraGradient, GrainOverlay): it starts by
// itself, slows down and stops in less than five seconds, and starts again only while the visitor
// scrolls or points at it. A visitor can't press a button on a picture behind the text, so the
// motion ends by itself instead (WCAG 2.2.2, #2753).

/** How long the picture moves by itself, once, when it first comes on the screen. */
export const INTRO_MS = 4800;
/** How long it goes on after the visitor's last scroll or pointer move. */
export const FOLLOW_MS = 1200;
const SLOW_DOWN_MS = 800;

export interface AmbientPicture {
  /** The canvas has a new size, and is empty. `draw` comes next. */
  resize?(width: number, height: number): void;
  /** Draws the picture, moved on by `steps` sixtieths of a second. 0 draws it as it is. */
  draw(steps: number): void;
}

/** Draws `picture` on `canvas`, which fills `root`. With reduced motion it is a still picture. */
export function ambientMotion(root: HTMLElement, canvas: HTMLCanvasElement, picture: AmbientPicture): void {
  const calmly = matchMedia("(prefers-reduced-motion: reduce)");
  let onScreen = false;
  let introduced = false;
  let request = 0;
  let stopAt = 0;
  let previous = 0;
  let speed = 0;

  function moveFor(milliseconds: number): void {
    if (!onScreen || calmly.matches) return;
    stopAt = Math.max(stopAt, performance.now() + milliseconds);
    if (!request) request = requestAnimationFrame(frame);
  }

  function frame(time: number): void {
    request = 0;
    // The clock, not a count of frames: a slow device and a hidden tab must stop in time too.
    const left = stopAt - time;
    if (left <= 0 || !onScreen || calmly.matches) {
      previous = speed = 0;
      return;
    }
    const gap = previous ? Math.min(time - previous, 50) : 16;
    previous = time;
    speed = Math.min(speed + gap / SLOW_DOWN_MS, left / SLOW_DOWN_MS, 1);
    picture.draw((speed * gap * 60) / 1000);
    request = requestAnimationFrame(frame);
  }

  // Also draws the first picture: an observer reports once when it starts.
  new ResizeObserver(() => {
    const { clientWidth, clientHeight } = root;
    if (!clientWidth || !clientHeight || (canvas.width === clientWidth && canvas.height === clientHeight)) return;
    canvas.width = clientWidth;
    canvas.height = clientHeight;
    picture.resize?.(clientWidth, clientHeight);
    picture.draw(0);
  }).observe(root);

  new IntersectionObserver((entries) => {
    onScreen = entries[entries.length - 1].isIntersecting;
    if (!onScreen || introduced) return;
    introduced = true;
    moveFor(INTRO_MS);
  }).observe(root);

  addEventListener("scroll", () => moveFor(FOLLOW_MS), { passive: true });
  addEventListener("pointermove", (event) => {
    if (!onScreen) return;
    const box = root.getBoundingClientRect();
    const { clientX: x, clientY: y } = event;
    if (x >= box.left && x <= box.right && y >= box.top && y <= box.bottom) moveFor(FOLLOW_MS);
  }, { passive: true });
}
