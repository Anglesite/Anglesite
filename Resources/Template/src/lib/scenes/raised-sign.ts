// Raised Sign (RaisedSign.astro): draws a real heading as raised letters on a wall, with our own
// WebGL 2 code and no library. The heading stays in the page. The script hides its color only after
// it has drawn the letters, so whatever goes wrong here, the visitor still sees the name.

const VERT = `#version 300 es
in vec2 a;
void main() { gl_Position = vec4(a, 0, 1); }`;

// The letters are a slab of height H on a wall at z = 0. The field texture holds, for each point,
// the distance to the nearest letter edge (positive inside a letter), so one lookup says how far
// a ray can go. Lengths are CSS pixels.
const FRAG = `#version 300 es
precision highp float;
uniform sampler2D field;
uniform vec2 size;      // scene size
uniform float scale;    // drawing pixels per CSS pixel
uniform float H;        // letter height
uniform vec2 eye;       // camera offset from the middle
uniform vec3 light;     // direction to the light
uniform vec3 wall;
uniform vec3 ink;
out vec4 color;

float dist(vec2 p) { return texture(field, p / size).r; }

const float EDGE = 0.16; // rounded part of the letter height

// How far in from the outline the letter's surface is at height z: a rounded top edge.
float inset(float z) {
  float r = H * EDGE;
  float t = clamp((z - (H - r)) / r, 0.0, 1.0);
  return r * (1.0 - sqrt(max(1.0 - t * t, 0.0)));
}

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
  vec2 i = floor(p), f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x),
             mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

// Soft shadow: walk towards the light and keep the closest near miss.
float shadow(vec3 p) {
  vec2 step2 = light.xy / light.z;
  float lit = 1.0;
  for (int i = 1; i <= 14; i++) {
    float z = p.z + (H - p.z) * float(i) / 14.0;
    float gap = inset(z) - dist(p.xy + step2 * (z - p.z));
    float blur = 1.0 + (z - p.z) * 0.3;
    lit = min(lit, smoothstep(-blur, blur, gap));
  }
  return mix(1.0, lit, smoothstep(0.0, H * 0.3, H - p.z)); // Nothing stands above the letter faces.
}

void main() {
  vec2 at = vec2(gl_FragCoord.x / scale, size.y - gl_FragCoord.y / scale);
  // The eye is one scene-width away; a ray leans by this much for each pixel it rises.
  vec2 lean = (size * 0.5 + eye - at) / max(size.x, 700.0);
  vec3 p = vec3(at, 0.0);
  bool hit = false;
  float reach = H * length(lean) + 1.0;

  if (dist(at) > -reach) {
    float last = H;
    for (int i = 0; i <= 20; i++) {
      float z = H * (1.0 - float(i) / 20.0);
      if (dist(at + lean * z) >= inset(z)) {
        float lo = z, hi = last;
        for (int k = 0; k < 5; k++) {
          float m = (lo + hi) * 0.5;
          if (dist(at + lean * m) >= inset(m)) lo = m; else hi = m;
        }
        p = vec3(at + lean * lo, lo);
        hit = true;
        break;
      }
      last = z;
    }
  }

  float d = dist(p.xy);
  vec2 out2 = -vec2(dist(p.xy + vec2(1.5, 0)) - dist(p.xy - vec2(1.5, 0)),
                    dist(p.xy + vec2(0, 1.5)) - dist(p.xy - vec2(0, 1.5)));
  out2 /= max(length(out2), 1e-4);
  // Fine plaster grain, so that a flat wall still catches the light.
  vec2 grain = vec2(noise(p.xy * 0.55), noise(p.xy * 0.55 + 40.0)) - 0.5;
  vec3 n = normalize(vec3(grain * 0.07, 1.0));
  if (hit) {
    float r = H * EDGE;
    float up = clamp((p.z - (H - r)) / r, 0.0, 1.0);
    float flatTop = smoothstep(r * 0.6, r * 1.2, d);
    float side = sqrt(max(1.0 - up * up, 0.0));
    n = normalize(mix(vec3(out2 * side, up + 0.02), vec3(grain * 0.03, 1.0), flatTop));
  }

  vec3 L = normalize(light);
  vec3 V = normalize(vec3(-lean, 1.0));
  float diffuse = max(dot(n, L), 0.0) * shadow(p + n * 0.6);
  float sky = 0.5 + 0.5 * n.z;
  float near = hit ? 1.0 : mix(0.62, 1.0, smoothstep(0.0, H * 0.9, -d));
  vec3 base = pow(hit ? ink : wall, vec3(2.2));
  vec3 lit = base * (diffuse * vec3(1.25, 1.17, 1.04) * 0.95 + sky * near * vec3(0.3, 0.34, 0.42));
  if (hit) lit += pow(max(dot(n, normalize(L + V)), 0.0), 40.0) * 0.1 * diffuse;
  // The lamp falls off across the wall.
  lit *= mix(1.12, 0.72, smoothstep(0.0, 1.1, length((at - size * vec2(0.3, 0.2)) / size.x)));
  color = vec4(pow(lit, vec3(1.0 / 2.2)) + (hash(at) - 0.5) / 255.0, 1.0);
}`;

/** The scene moves by itself for this long, then only when the visitor scrolls or drags (WCAG 2.2.2). */
export const INTRO_MS = 4000;

/** A frame that takes longer than this is slow. An iPhone in Low Power Mode draws one each 33 ms. */
const SLOW_FRAME_MS = 40;

/** The letter height for each `data-depth`, as a part of the font size. */
const HEIGHTS: Record<string, number> = { low: 0.12, medium: 0.22, high: 0.34 };

/** Exact 1-D squared distance transform (Felzenszwalb and Huttenlocher). */
function edt(f: Float32Array, n: number, stride: number, start: number, out: Float32Array, v: Int32Array, z: Float32Array): void {
  let k = 0;
  v[0] = 0; z[0] = -1e20; z[1] = 1e20;
  for (let q = 1; q < n; q++) {
    let s: number;
    do {
      const r = v[k];
      s = (f[start + q * stride] - f[start + r * stride] + q * q - r * r) / (q - r) / 2;
    } while (s <= z[k] && --k > -1);
    v[++k] = q; z[k] = s; z[k + 1] = 1e20;
  }
  for (let q = 0, j = 0; q < n; q++) {
    while (z[j + 1] < q) j++;
    out[q] = (q - v[j]) ** 2 + f[start + v[j] * stride];
  }
  for (let q = 0; q < n; q++) f[start + q * stride] = out[q];
}

/** Distances to the letter edges, in texels, from the letters' coverage (0 to 255, RGBA). */
export function distances(rgba: ArrayLike<number>, w: number, h: number): Float32Array {
  const inside = new Float32Array(w * h), outside = new Float32Array(w * h);
  for (let i = 0; i < w * h; i++) {
    const a = rgba[i * 4 + 3] / 255;
    outside[i] = a >= 1 ? 0 : a <= 0 ? 1e10 : Math.max(0, 0.5 - a) ** 2;
    inside[i] = a >= 1 ? 1e10 : a <= 0 ? 0 : Math.max(0, a - 0.5) ** 2;
  }
  const m = Math.max(w, h), out = new Float32Array(m), v = new Int32Array(m), z = new Float32Array(m + 1);
  for (const f of [inside, outside]) {
    for (let x = 0; x < w; x++) edt(f, h, w, x, out, v, z);
    for (let y = 0; y < h; y++) edt(f, w, 1, y * w, out, v, z);
  }
  return inside.map((d, i) => Math.sqrt(d) - Math.sqrt(outside[i]));
}

type Point = { x: number; y: number };

/** The signs on the screen now, oldest first. Only the newest draws; the others keep their last frame. */
const onScreen: { wake(): void }[] = [];

/** A run of letters on one line, and where the browser put it. */
interface Run {
  text: string;
  box: DOMRect;
}

/** The words of `heading` as the browser laid them out. A word that is broken over two lines, or
 *  whose letter spacing the canvas can't copy, gives more than one run. */
function runs(heading: Element, letterByLetter: boolean): Run[] {
  const found: Run[] = [];
  const range = document.createRange();
  const walker = document.createTreeWalker(heading, NodeFilter.SHOW_TEXT);
  for (let node = walker.nextNode() as Text | null; node; node = walker.nextNode() as Text | null) {
    const boxOf = (from: number, to: number) => {
      range.setStart(node as Text, from);
      range.setEnd(node as Text, to);
      return range.getBoundingClientRect();
    };
    for (const word of node.data.matchAll(/\S+/g)) {
      const end = word.index + word[0].length;
      const letters = Array.from(word[0]);
      const firstLetter = boxOf(word.index, word.index + letters[0].length);
      const whole = boxOf(word.index, end);
      if (!letterByLetter && whole.height < firstLetter.height * 1.5) {
        found.push({ text: word[0], box: whole });
        continue;
      }
      let at = word.index;
      for (const letter of letters) {
        found.push({ text: letter, box: boxOf(at, at + letter.length) });
        at += letter.length;
      }
    }
  }
  return found;
}

/** Any CSS color as red, green and blue from 0 to 1. The browser does the conversion. */
function rgb(color: string): [number, number, number] {
  const ctx = document.createElement("canvas").getContext("2d");
  if (!ctx) return [0, 0, 0];
  ctx.fillStyle = color;
  ctx.fillRect(0, 0, 1, 1);
  const [r, g, b] = ctx.getImageData(0, 0, 1, 1).data;
  return [r / 255, g / 255, b / 255];
}

const clamp = (x: number) => Math.max(-1, Math.min(1, x));

/** Compiles the two shaders, or returns null when the graphics driver refuses them. */
function link(gl: WebGL2RenderingContext): WebGLProgram | null {
  const program = gl.createProgram();
  for (const [type, source] of [[gl.VERTEX_SHADER, VERT], [gl.FRAGMENT_SHADER, FRAG]] as const) {
    const shader = gl.createShader(type);
    if (!shader) return null;
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
  }
  gl.linkProgram(program);
  return gl.getProgramParameter(program, gl.LINK_STATUS) ? program : null;
}

/**
 * Draws the heading inside `root` as raised letters. The computed `background-color` and `color` of
 * `root` are the wall and the letters.
 *
 * Returns a function that removes the scene and shows the plain heading again, or null when the
 * visitor keeps the plain heading: no WebGL 2, a software renderer, Data Saver or high contrast.
 */
export function raiseSign(root: HTMLElement): (() => void) | null {
  const heading = root.querySelector<HTMLElement>("h1, h2, h3");
  const connection = (navigator as Navigator & { connection?: { saveData?: boolean } }).connection;
  if (!heading || connection?.saveData || matchMedia("(forced-colors: active)").matches) return null;

  const canvas = document.createElement("canvas");
  canvas.setAttribute("aria-hidden", "true");
  const gl = canvas.getContext("webgl2", {
    alpha: false,
    antialias: false,
    depth: false,
    failIfMajorPerformanceCaveat: true,
  });
  const program = gl && link(gl);
  if (!gl || !program) return null;

  gl.useProgram(program);
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
  const corner = gl.getAttribLocation(program, "a");
  gl.enableVertexAttribArray(corner);
  gl.vertexAttribPointer(corner, 2, gl.FLOAT, false, 0, 0);
  gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  const uniform = (name: string) => gl.getUniformLocation(program, name);
  const [sizeAt, heightAt, scaleAt, eyeAt, lightAt, wallAt, inkAt] =
    ["size", "H", "scale", "eye", "light", "wall", "ink"].map(uniform);

  const calmly = matchMedia("(prefers-reduced-motion: reduce)");
  const dark = matchMedia("(prefers-color-scheme: dark)");
  let width = 0;
  let height = 0;
  let quality = 1;
  let request = 0;
  let introLeft = calmly.matches ? 0 : INTRO_MS;
  let previous = 0;
  let frames = 0;
  let slow = 0;
  /** Set when the device is too slow for motion: the scene is then a still picture. */
  let frozen = false;
  let removed = false;
  const aim: Point = { x: 0, y: 0 };
  const now: Point = { x: 0, y: 0 };

  /** Draws the heading's words on a hidden canvas, where the browser laid them out, and gives the
   *  shader the distance from each point to the nearest letter edge. */
  function measure(): void {
    if (!gl || !heading) return;
    const box = root.getBoundingClientRect();
    width = box.width;
    height = box.height;
    if (!width || !height) return;
    const s = Math.min(1, 900 / width, 900 / height);
    const page = document.createElement("canvas");
    page.width = Math.ceil(width * s);
    page.height = Math.ceil(height * s);
    const ctx = page.getContext("2d", { willReadFrequently: true });
    if (!ctx) return;
    const css = getComputedStyle(heading);
    ctx.scale(page.width / width, page.height / height);
    ctx.font = `${css.fontStyle} ${css.fontWeight} ${css.fontSize} ${css.fontFamily}`;
    const spaced = css.letterSpacing !== "normal" && css.letterSpacing !== "0px";
    if (spaced && "letterSpacing" in ctx) ctx.letterSpacing = css.letterSpacing;
    for (const run of runs(heading, spaced && !("letterSpacing" in ctx))) {
      const text = css.textTransform === "uppercase" ? run.text.toUpperCase() : run.text;
      const m = ctx.measureText(text);
      const above = m.fontBoundingBoxAscent;
      const below = m.fontBoundingBoxDescent;
      ctx.fillText(text, run.box.left - box.left, run.box.top - box.top + (run.box.height - above - below) / 2 + above);
    }
    const field = distances(ctx.getImageData(0, 0, page.width, page.height).data, page.width, page.height);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.R16F, page.width, page.height, 0, gl.RED, gl.FLOAT, field.map((d) => d / s));
    gl.uniform2f(sizeAt, width, height);
    gl.uniform1f(heightAt, parseFloat(css.fontSize) * (HEIGHTS[root.dataset.depth ?? ""] ?? HEIGHTS.medium));
    const colors = getComputedStyle(root);
    gl.uniform3fv(wallAt, rgb(colors.backgroundColor));
    gl.uniform3fv(inkAt, rgb(colors.color));
    fit();
  }

  /** At most 2 drawing pixels for each CSS pixel, and at most 1.4 million in total. */
  function fit(): void {
    if (!gl) return;
    const scale = Math.min(devicePixelRatio, 2, Math.sqrt(1.4e6 / (width * height))) * quality;
    canvas.width = Math.round(width * scale);
    canvas.height = Math.round(height * scale);
    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.uniform1f(scaleAt, canvas.width / width);
  }

  function draw(): void {
    if (!gl) return;
    const sweep = (introLeft / INTRO_MS) ** 3; // The light arrives low from the left and settles.
    gl.uniform2f(eyeAt, (now.x * 0.45 - sweep * 0.35) * width, now.y * 0.3 * width);
    gl.uniform3f(lightAt, -0.75 - sweep * 1.6 + now.x * 0.9, -0.8 + sweep * 0.5 + now.y * 0.5, 1);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }

  /** Stops all motion and draws the scene once, in its resting position and at full quality. */
  function settle(): void {
    introLeft = 0;
    aim.x = aim.y = now.x = now.y = 0;
    if (!width || !height) return;
    if (quality < 1) {
      quality = 1;
      fit();
    }
    draw();
  }

  const sign = {
    wake(): void {
      if (!request && !frozen && !removed && onScreen.at(-1) === sign) request = requestAnimationFrame(frame);
    },
  };

  function frame(time: number): void {
    request = 0;
    if (onScreen.at(-1) !== sign) {
      previous = 0;
      return;
    }
    const gap = previous ? time - previous : 16;
    previous = time;
    const step = Math.min(gap, 50);
    introLeft = Math.max(0, introLeft - step);
    const ease = 1 - Math.exp(-step / 140);
    now.x += (aim.x - now.x) * ease;
    now.y += (aim.y - now.y) * ease;
    draw();
    // A device that can't keep up gets fewer pixels, and then a still picture.
    frames++;
    if (gap > SLOW_FRAME_MS) slow++;
    if (frames === 30) {
      const tooSlow = slow > 15;
      frames = slow = 0;
      if (tooSlow && quality <= 0.55) {
        frozen = true;
        settle();
        return;
      }
      if (tooSlow) {
        quality *= 0.75;
        fit();
        draw(); // A new canvas size clears the picture.
      }
    }
    if (introLeft > 0 || Math.abs(aim.x - now.x) + Math.abs(aim.y - now.y) > 0.002) sign.wake();
    else previous = 0; // At rest: no more frames until the visitor scrolls or drags.
  }

  function onScroll(): void {
    if (calmly.matches) return;
    const box = root.getBoundingClientRect();
    aim.y = clamp(((box.top + box.height / 2) / innerHeight - 0.5) * 1.4);
    sign.wake();
  }

  function onPointer(event: PointerEvent): void {
    if (calmly.matches) return;
    const box = root.getBoundingClientRect();
    aim.x = clamp(((event.clientX - box.left) / box.width - 0.5) * 2);
    sign.wake();
  }

  function leave(): void {
    const at = onScreen.indexOf(sign);
    if (at !== -1) onScreen.splice(at, 1);
    onScreen.at(-1)?.wake();
  }

  const refresh = () => {
    if (removed) return;
    measure();
    if (width && height) draw();
  };
  const onCalm = () => {
    if (calmly.matches) settle();
  };

  const resized = new ResizeObserver(() => {
    const box = root.getBoundingClientRect();
    if (Math.abs(box.width - width) > 0.5 || Math.abs(box.height - height) > 0.5) refresh();
  });
  const seen = new IntersectionObserver((entries) => {
    if (entries.at(-1)?.isIntersecting) {
      if (!onScreen.includes(sign)) onScreen.push(sign);
      previous = 0;
      onScroll();
      sign.wake();
    } else leave();
  });
  // The words or colors can change in the page: a translated page, a light and dark switch, an edit.
  const changed = new MutationObserver(refresh);

  function remove(): void {
    if (removed) return;
    removed = true;
    cancelAnimationFrame(request);
    leave();
    resized.disconnect();
    seen.disconnect();
    changed.disconnect();
    removeEventListener("scroll", onScroll);
    root.removeEventListener("pointermove", onPointer);
    calmly.removeEventListener("change", onCalm);
    dark.removeEventListener("change", refresh);
    canvas.remove();
    root.classList.remove("is-raised");
  }
  canvas.addEventListener("webglcontextlost", remove);

  // The letters must come from the heading's own font, so wait for it. If it doesn't load, the
  // browser shows the next font in the list, and so does the canvas.
  const css = getComputedStyle(heading);
  void document.fonts
    .load(`${css.fontStyle} ${css.fontWeight} ${css.fontSize} ${css.fontFamily}`, heading.textContent ?? "")
    .catch(() => [])
    .then(() => {
      if (removed) return;
      measure();
      if (width && height) draw();
      if (!width || !height || gl.getError()) return; // The plain heading stays.
      root.insertBefore(canvas, root.firstChild);
      root.classList.add("is-raised");
      resized.observe(root);
      seen.observe(root);
      changed.observe(root, { attributes: true, attributeFilter: ["style", "data-depth"], childList: true, characterData: true, subtree: true });
      changed.observe(document.documentElement, { attributes: true, attributeFilter: ["class", "data-theme"] });
      addEventListener("scroll", onScroll, { passive: true });
      root.addEventListener("pointermove", onPointer, { passive: true });
      calmly.addEventListener("change", onCalm);
      dark.addEventListener("change", refresh);
    });

  return remove;
}

/** Raises every sign on the page. */
export function raiseSigns(page: Document): void {
  for (const root of page.querySelectorAll<HTMLElement>(".raised-sign")) raiseSign(root);
}
