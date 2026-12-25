import { afterEach, test } from "node:test";
import assert from "node:assert/strict";
import { INTRO_MS, distances, raiseSign } from "./raised-sign.ts";

// The scene's logic with a fake page, clock and drawing context: when it draws, and when it leaves
// the plain heading alone. What the letters look like needs a real browser and isn't tested here.

const saved = new Map<string, PropertyDescriptor | undefined>();

function setGlobal(name: string, value: unknown): void {
  if (!saved.has(name)) saved.set(name, Object.getOwnPropertyDescriptor(globalThis, name));
  Object.defineProperty(globalThis, name, { value, configurable: true, writable: true });
}

afterEach(() => {
  for (const [name, descriptor] of saved) {
    if (descriptor) Object.defineProperty(globalThis, name, descriptor);
    else Reflect.deleteProperty(globalThis, name);
  }
  saved.clear();
});

interface WorldOptions {
  reducedMotion?: boolean;
  forcedColors?: boolean;
  saveData?: boolean;
  webgl?: boolean;
  /** The `getError()` result after the first frame. */
  glError?: number;
  /** Milliseconds between two frames. */
  gap?: number;
}

type Listener = (event?: unknown) => void;

/** A page with a clock that moves only in `run()`. */
function world({ reducedMotion = false, forcedColors = false, saveData = false, webgl = true, glError = 0, gap = 16 }: WorldOptions = {}) {
  let now = 0;
  let queue: ((time: number) => void)[] = [];
  const pageListeners = new Map<string, Set<Listener>>();
  const listen = (map: Map<string, Set<Listener>>) => ({
    addEventListener: (name: string, f: Listener) => void map.set(name, (map.get(name) ?? new Set()).add(f)),
    removeEventListener: (name: string, f: Listener) => void map.get(name)?.delete(f),
  });
  const fire = (map: Map<string, Set<Listener>>, name: string, event?: unknown) => map.get(name)?.forEach((f) => f(event));

  function fakeCanvas(count: { draws: number }) {
    const listeners = new Map<string, Set<Listener>>();
    const attributes: Record<string, string> = {};
    let width = 0;
    return {
      get width() {
        return width;
      },
      /** A new width clears the picture, as in a browser. */
      set width(value: number) {
        width = value;
        this.blank = true;
      },
      height: 0,
      blank: true,
      attributes,
      removed: false,
      ...listen(listeners),
      fire: (name: string) => fire(listeners, name),
      setAttribute: (name: string, value: string) => void (attributes[name] = value),
      remove(): void {
        this.removed = true;
      },
      getContext(kind: string): unknown {
        if (kind === "2d") {
          return {
            scale() {},
            fillRect() {},
            fillText() {},
            measureText: () => ({ fontBoundingBoxAscent: 50, fontBoundingBoxDescent: 14 }),
            getImageData: (_x: number, _y: number, w: number, h: number) => ({ data: new Uint8ClampedArray(w * h * 4) }),
          };
        }
        if (!webgl) return null;
        const canvas = this;
        return new Proxy({}, {
          get(_, key: string) {
            if (key === "getProgramParameter") return () => true;
            if (key === "getError") return () => glError;
            if (key === "drawArrays") return () => {
              count.draws++;
              canvas.blank = false;
            };
            return /^[A-Z0-9_]+$/.test(key) ? 1 : () => ({});
          },
        });
      },
    };
  }

  let making = { draws: 0 };
  /** The canvases that a visitor sees. */
  const shown: ReturnType<typeof fakeCanvas>[] = [];
  let lastCanvas: ReturnType<typeof fakeCanvas> | undefined;
  let intersect: (entries: { isIntersecting: boolean }[]) => void = () => {};
  let mutate: () => void = () => {};

  setGlobal("innerHeight", 844);
  setGlobal("devicePixelRatio", 3);
  setGlobal("navigator", { connection: { saveData } });
  setGlobal("matchMedia", (query: string) => ({
    matches: (query.includes("reduced-motion") && reducedMotion) || (query.includes("forced-colors") && forcedColors),
    addEventListener() {},
    removeEventListener() {},
  }));
  setGlobal("getComputedStyle", () => ({
    fontSize: "82px", fontWeight: "800", fontFamily: "x", fontStyle: "normal", letterSpacing: "normal",
    textTransform: "none", color: "#fff", backgroundColor: "#000",
  }));
  setGlobal("NodeFilter", { SHOW_TEXT: 4 });
  setGlobal("document", {
    documentElement: {},
    createElement: () => (lastCanvas = fakeCanvas(making)),
    fonts: { load: async () => [] },
    createTreeWalker: () => {
      const nodes = [{ data: "Tandem Cycle" }];
      return { nextNode: () => nodes.shift() ?? null };
    },
    createRange: () => ({ setStart() {}, setEnd() {}, getBoundingClientRect: () => ({ left: 10, top: 120, height: 64 }) }),
  });
  setGlobal("ResizeObserver", class { observe() {} disconnect() {} });
  setGlobal("IntersectionObserver", class {
    constructor(f: typeof intersect) { intersect = f; }
    observe() {}
    disconnect() {}
  });
  setGlobal("MutationObserver", class {
    constructor(f: () => void) { mutate = f; }
    observe() {}
    disconnect() {}
  });
  const page = listen(pageListeners);
  setGlobal("addEventListener", page.addEventListener);
  setGlobal("removeEventListener", page.removeEventListener);
  setGlobal("requestAnimationFrame", (f: (time: number) => void) => queue.push(f));
  setGlobal("cancelAnimationFrame", () => { queue = []; });

  return {
    /** Puts a sign on the page and waits until its font is loaded. */
    async sign() {
      const count = (making = { draws: 0 });
      const classes = new Set<string>();
      const listeners = new Map<string, Set<Listener>>();
      const children: unknown[] = [];
      const root = {
        firstChild: null,
        dataset: { depth: "medium" },
        querySelector: () => ({ textContent: "Tandem Cycle" }),
        getBoundingClientRect: () => ({ left: 0, top: 100, width: 390, height: 440 }),
        insertBefore: (child: ReturnType<typeof fakeCanvas>) => {
          children.push(child);
          shown.push(child);
        },
        classList: { add: (c: string) => classes.add(c), remove: (c: string) => classes.delete(c) },
        ...listen(listeners),
      };
      const remove = raiseSign(root as unknown as HTMLElement);
      await new Promise((resolve) => setTimeout(resolve, 0));
      const see = intersect;
      return {
        remove,
        change: mutate,
        canvas: () => children[0] as ReturnType<typeof fakeCanvas> | undefined,
        raised: () => classes.has("is-raised"),
        draws: () => count.draws,
        see: (isIntersecting: boolean) => see([{ isIntersecting }]),
        drag: (clientX: number) => fire(listeners, "pointermove", { clientX }),
      };
    },
    scroll: () => fire(pageListeners, "scroll"),
    waiting: () => queue.length,
    /** Lets `ms` pass, one frame at a time. Returns when the last frame was drawn. */
    run(ms: number): number {
      const start = now;
      let last = now;
      while (now < start + ms && queue.length > 0) {
        now += gap;
        last = now;
        const due = queue;
        queue = [];
        for (const f of due) f(now);
        for (const canvas of shown) assert.equal(canvas.blank, false, `the picture is gone after the frame at ${now} ms`);
      }
      now = start + ms;
      return last - start;
    },
    canvas: () => lastCanvas,
  };
}

test("raises the letters and hides the canvas from screen readers", async () => {
  const sign = await world().sign();
  assert.equal(sign.raised(), true);
  assert.equal(sign.canvas()?.attributes["aria-hidden"], "true");
});

test("stops by itself within 5 seconds, then moves only with the visitor", async () => {
  const page = world();
  const sign = await page.sign();
  sign.see(true);
  const stopped = page.run(20_000);
  assert.ok(stopped >= INTRO_MS && stopped <= 5000, `stopped after ${stopped} ms`);
  assert.equal(page.waiting(), 0);

  const atRest = sign.draws();
  sign.drag(390);
  assert.equal(page.waiting(), 1);
  page.run(20_000);
  assert.ok(sign.draws() > atRest);
  assert.equal(page.waiting(), 0);
});

test("draws no frame off the screen", async () => {
  const page = world();
  const sign = await page.sign();
  page.scroll();
  assert.equal(page.waiting(), 0);
  sign.see(true);
  page.run(100);
  sign.see(false);
  page.run(100);
  const before = sign.draws();
  page.scroll();
  page.run(1000);
  assert.equal(page.waiting(), 0);
  assert.equal(sign.draws(), before);
});

test("is a still picture under reduced motion", async () => {
  const page = world({ reducedMotion: true });
  const sign = await page.sign();
  assert.equal(sign.raised(), true);
  sign.see(true);
  page.run(1000);
  const still = sign.draws();
  page.scroll();
  sign.drag(390);
  assert.equal(page.waiting(), 0);
  assert.equal(sign.draws(), still);
});

test("becomes a sharp still picture on a device that is too slow", async () => {
  const page = world({ gap: 50 });
  const sign = await page.sign();
  const sharp = sign.canvas()!.width;
  sign.see(true);
  for (let i = 0; i < 9; i++) {
    sign.drag((i % 2) * 390);
    page.run(9000);
  }
  sign.drag(390);
  assert.equal(page.waiting(), 0);
  assert.equal(sign.canvas()!.width, sharp);
});

test("keeps moving at 30 frames a second, the rate of an iPhone in Low Power Mode", async () => {
  const page = world({ gap: 33 });
  const sign = await page.sign();
  const sharp = sign.canvas()!.width;
  sign.see(true);
  page.run(20_000);
  assert.equal(sign.canvas()!.width, sharp);
  sign.drag(390);
  assert.equal(page.waiting(), 1);
});

test("moves only the newest of two signs on the screen, and gives the turn back", async () => {
  const page = world();
  const first = await page.sign();
  const second = await page.sign();
  first.see(true);
  page.run(200);
  second.see(true);
  page.run(100);
  const firstBefore = first.draws();
  const secondBefore = second.draws();
  page.run(500);
  assert.equal(first.draws(), firstBefore);
  assert.ok(second.draws() > secondBefore);

  second.see(false);
  page.run(500);
  assert.ok(first.draws() > firstBefore);
  first.see(false);
});

test("draws again when the words or colors change", async () => {
  const sign = await world().sign();
  const before = sign.draws();
  sign.change();
  assert.equal(sign.draws(), before + 1);
});

test("shows the plain heading again when the browser takes the drawing context away", async () => {
  const page = world();
  const sign = await page.sign();
  sign.see(true);
  sign.canvas()!.fire("webglcontextlost");
  assert.equal(sign.raised(), false);
  assert.equal(sign.canvas()!.removed, true);
  assert.equal(page.waiting(), 0);
});

for (const [why, options] of [
  ["without WebGL 2", { webgl: false }],
  ["with Data Saver", { saveData: true }],
  ["with high contrast", { forcedColors: true }],
] as const) {
  test(`leaves the plain heading ${why}`, async () => {
    const sign = await world(options).sign();
    assert.equal(sign.remove, null);
    assert.equal(sign.raised(), false);
    assert.equal(sign.canvas(), undefined);
  });
}

test("leaves the plain heading when the first frame fails", async () => {
  const sign = await world({ glError: 1282 }).sign();
  assert.equal(sign.raised(), false);
  assert.equal(sign.canvas(), undefined);
});

test("distances() is positive inside a letter, negative outside, and exact", () => {
  const w = 9;
  const h = 9;
  const rgba = new Uint8ClampedArray(w * h * 4);
  for (let y = 3; y < 6; y++) for (let x = 3; x < 6; x++) rgba[(y * w + x) * 4 + 3] = 255;
  const field = distances(rgba, w, h);
  assert.equal(field[4 * w + 4], 2);
  assert.equal(field[4 * w + 3], 1);
  assert.equal(field[4 * w + 0], -3);
  assert.ok(Math.abs(field[0] + Math.hypot(3, 3)) < 1e-6);
});
