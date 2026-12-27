import { afterEach, test } from "node:test";
import assert from "node:assert/strict";
import { FOLLOW_MS, INTRO_MS, ambientMotion } from "./ambient-motion.ts";

// When the canvas backgrounds move, with a fake page and clock. What they look like isn't tested here.

const NAMES = ["matchMedia", "performance", "requestAnimationFrame", "ResizeObserver", "IntersectionObserver", "addEventListener"];
const saved = new Map(NAMES.map((name) => [name, Object.getOwnPropertyDescriptor(globalThis, name)]));

afterEach(() => {
  for (const [name, descriptor] of saved) {
    if (descriptor) Object.defineProperty(globalThis, name, descriptor);
    else Reflect.deleteProperty(globalThis, name);
  }
});

/** A page with one background of 400 by 300 pixels, and a clock that moves only in `run()`. */
function world({ gap = 16 } = {}) {
  let now = 1000;
  let queue: ((time: number) => void)[] = [];
  let resized = () => {};
  let seen = (_: { isIntersecting: boolean }[]) => {};
  const listeners = new Map<string, (event: unknown) => void>();
  const calm = { matches: false };
  const root = { clientWidth: 400, clientHeight: 300, getBoundingClientRect: () => ({ left: 0, top: 0, right: 400, bottom: 300 }) };
  const canvas = { width: 0, height: 0 };
  const draws: number[] = [];
  let sizes = 0;
  const fakes: Record<string, unknown> = {
    matchMedia: () => calm,
    performance: { now: () => now },
    requestAnimationFrame: (f: (time: number) => void) => queue.push(f),
    ResizeObserver: class {
      constructor(f: () => void) {
        resized = f;
      }
      observe() {
        resized();
      }
    },
    IntersectionObserver: class {
      constructor(f: typeof seen) {
        seen = f;
      }
      observe() {}
    },
    addEventListener: (name: string, f: (event: unknown) => void) => listeners.set(name, f),
  };
  for (const [name, value] of Object.entries(fakes)) Object.defineProperty(globalThis, name, { value, configurable: true, writable: true });

  return {
    calm,
    root,
    draws,
    sizes: () => sizes,
    start: () =>
      ambientMotion(root as unknown as HTMLElement, canvas as unknown as HTMLCanvasElement, {
        resize: () => void sizes++,
        draw: (steps) => void draws.push(steps),
      }),
    show: (isIntersecting = true) => seen([{ isIntersecting }]),
    resize: () => resized(),
    fire: (name: string, event: unknown = {}) => listeners.get(name)?.(event),
    pass: (milliseconds: number) => void (now += milliseconds),
    /** Lets time pass, and says how long the picture moved in it. */
    run(milliseconds: number): number {
      const from = now;
      let last = from;
      while (now < from + milliseconds) {
        now += gap;
        const frames = queue;
        queue = [];
        const before = draws.length;
        for (const frame of frames) frame(now);
        if (draws.length > before) last = now;
      }
      return last - from;
    },
  };
}

test("it moves by itself once, for less than five seconds, and then rests", () => {
  const page = world();
  page.start();
  assert.deepEqual(page.draws, [0], "one still picture before it is on the screen");
  assert.equal(page.run(1000), 0);
  page.show();
  const moved = page.run(20_000);
  assert.ok(moved > 4000 && moved <= INTRO_MS && moved < 5000, `${moved}`);
  // It comes to rest: no jump from full speed to nothing.
  assert.ok(page.draws.at(-1)! < 0.1 && Math.max(...page.draws) > 0.9);
  page.show(false);
  page.show();
  assert.equal(page.run(5000), 0, "not again when it comes back on the screen");
});

test("a slow device stops in time too", () => {
  const page = world({ gap: 200 });
  page.start();
  page.show();
  assert.ok(page.run(20_000) < 5000);
});

test("a hidden tab uses up the time", () => {
  const page = world();
  page.start();
  page.show();
  page.run(500);
  page.pass(60_000);
  assert.equal(page.run(5000), 0);
});

test("it follows a scroll, and a pointer that is over it", () => {
  const page = world();
  page.start();
  page.show();
  page.run(6000);
  page.fire("scroll");
  const moved = page.run(5000);
  assert.ok(moved > 0 && moved <= FOLLOW_MS, `${moved}`);
  page.fire("pointermove", { clientX: 900, clientY: 100 });
  assert.equal(page.run(5000), 0, "the pointer is somewhere else");
  page.fire("pointermove", { clientX: 100, clientY: 100 });
  assert.ok(page.run(5000) > 0);
  page.show(false);
  page.fire("scroll");
  assert.equal(page.run(5000), 0, "off the screen");
});

test("a new size draws the picture again, also at rest", () => {
  const page = world();
  page.start();
  page.resize();
  assert.equal(page.sizes(), 1, "the same size changes nothing");
  page.root.clientWidth = 500;
  page.resize();
  assert.equal(page.sizes(), 2);
  assert.deepEqual(page.draws, [0, 0]);
});

test("with reduced motion it is a still picture, also when the visitor turns that on later", () => {
  const page = world();
  page.calm.matches = true;
  page.start();
  page.show();
  page.fire("scroll");
  assert.equal(page.run(5000), 0);
  assert.deepEqual(page.draws, [0]);

  const later = world();
  later.start();
  later.show();
  later.run(500);
  later.calm.matches = true;
  assert.equal(later.run(5000), 0);
});
