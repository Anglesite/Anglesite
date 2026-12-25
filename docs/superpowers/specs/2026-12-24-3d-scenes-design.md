# 3D scenes and 3D objects on Anglesite sites — design

**Date:** 2026-12-24
**Status:** draft
**Issue:** none yet
**Related:** [Effects gallery](2026-08-17-effects-gallery-design.md), [Astro Animate](2026-07-27-astro-animate-design.md),
[ADR-0008, no third-party JavaScript](https://github.com/Anglesite/anglesite-skills/blob/main/docs/decisions/0008-no-third-party-javascript.md)

Part 1 is for the owner of the decision. It takes about three minutes. Part 2 is for the agents who
build it.

# Part 1: the design

## 1. Summary

An owner gets 3D in two forms:

- **Scenes.** A few fixed scenes, made with our own code, that the owner adds in the Mac app and
  changes without code.
- **3D objects.** A block that shows the owner's own 3D file, for example a product or a scan.

No scene and no object needs an outside service. The files are published with the site.

Some section libraries sell scenes like these as code and prompts. We use none of their code, prompts,
text or pictures, and we copy none of their designs.

## 2. The first scenes

| Scene | What the visitor sees | Who it is for | What moves |
|---|---|---|---|
| **Raised Sign** | The business name as raised letters on a wall, with light and shadow | Shops, cafés, studios | Light and view follow the scroll or a drag |
| **Photo Wall** | The owner's photos on a curved wall | Galleries, menus, finished projects | The wall turns with the scroll |
| **Soft Folds** | Folded cloth in the theme's colors, behind a heading | Any first screen without a good photo | The light moves, then stops |

Each scene shows the owner's own name, photos or colors. We leave out scenes that only decorate, such
as globes and particle clouds.

A prototype of Raised Sign exists. Its script is 3.4 KB. It draws the page's real heading, so the
heading stays in the page for screen readers, search engines and print.

## 3. What an owner can change

The owner selects the scene in the block editor and changes it in the inspector:

- **Raised Sign:** the words, the wall color, the letter color, the letter height.
- **Photo Wall:** the photos, their descriptions, the curve.
- **Soft Folds:** the text, two theme colors, the size of the folds.

Colors come from the site's theme. The app checks that the letters stay readable on the wall. There is
no free camera, no code field and no upload of scene files.

## 4. 3D objects

The owner drops a `.usdz` or `.glb` file on the page. An iPhone scan and most 3D programs can make one
of these. The block has three levels:

1. **Every visitor** gets a picture with a description.
2. **Safari 27** shows the object itself. [Safari 27.0](https://webkit.org/blog/18325/webkit-features-for-safari-27-0/)
   has the HTML `<model>` element on iPhone, iPad and Mac, so we add no script. For a `.usdz` file on
   an iPhone or iPad, a link opens
   [AR Quick Look](https://webkit.org/blog/8421/viewing-augmented-reality-assets-in-safari-for-ios/),
   which puts the object in the visitor's room.
3. **Other browsers** show a **View in 3D** button. Only a press loads Three.js and the 3D file.

## 5. Our own code or Three.js

Two rules look like they disagree. They answer different questions:

- **ADR-0008 is about where a script comes from.** It names Three.js as first-party when Astro bundles
  it. So the site's security policy permits Three.js.
- **The Effects gallery is about weight and care.** It permits no JavaScript library, although it cites
  ADR-0008 as the reason. That is a rule of the gallery, not of the ADR.

Measured download sizes (minified, Brotli):

| Script | Size |
|---|---|
| Raised Sign prototype, our own WebGL code | 3.4 KB |
| Three.js 0.187.0 with one empty scene | 100 KB |
| Three.js that shows a `.glb` file | 125 KB |
| Three.js that shows a `.usdz` file | 133 KB |

So scenes use our own code, and the gallery's rule stays. The 3D object block is the one exception,
because a correct reader for 3D files is too much code to write and keep safe ourselves.

## 6. Limits that every scene obeys

- **Weight:** at most 10 KB of script for a scene. A 3D file over 4 MB gets a warning. A file over
  25 MiB is refused, because [Cloudflare refuses it](https://developers.cloudflare.com/workers/platform/limits/).
- **Motion:** a scene moves by itself for at most 5 seconds. After that it moves only when the visitor
  scrolls or drags. This obeys [WCAG 2.2.2](https://www.w3.org/WAI/WCAG22/Understanding/pause-stop-hide)
  without a pause button.
- **Reduced motion:** the scene is a still picture.
- **Battery:** a scene draws nothing when it is at rest, off the screen or in a hidden tab.
- **Older phones:** a scene that is too slow draws fewer pixels, and then becomes a still picture.
- **No WebGL, Data Saver or high contrast:** the visitor sees the plain heading, photos or color.

## 7. Decisions for the owner

| # | Decision | Suggestion |
|---|---|---|
| 1 | Which scenes come first? | Raised Sign, then Photo Wall, then Soft Folds |
| 2 | Can the 3D object block use Three.js? It is a new dependency. | Yes, in this block only |
| 3 | When does a 3D object load in other browsers? | After a press on **View in 3D** |
| 4 | Are the weight limits in section 6 correct? | Yes: 10 KB for a scene, a warning at 4 MB for a file |

# Part 2: for the agents who build it

## 8. Scenes in the template

- **Files.** Each scene is one component in `src/components/effects/` and one module in
  `src/lib/scenes/`. `BlockManifestSync` copies only the component's own file to an older site, but
  `src/lib/` is app-owned and always current. `content-blocks.spec.ts` already enforces this split.
- **A scene is a section that holds its own content.** Do not use the `background` placement kind. It
  needs `position: relative` on a parent that the app can't style (see `PlacementMatcher`). A scene owns
  its box, so the existing `inline` placement (before or after the clicked section) is enough.
- **Full width.** `main` has `max-width: var(--content-width)`. A scene breaks out of it with CSS in its
  own scope, and must not cause a sideways scroll on a phone.
- **Script.** Use a plain Astro `<script>` that imports the module. The site's policy has no
  `'unsafe-inline'`, and `astro.config.ts` keeps script chunks out of the HTML. Pass values in `data-*`.
- **Raised Sign.** The browser lays out the heading. The script reads each word's position, draws the
  words to a hidden canvas, computes the distance to the letter edges, and draws the letters in one
  fragment shader. It hides the heading's color only after the first correct frame.
- **Photo Wall.** This is a look for the existing `Gallery` block, not a new block. Use CSS 3D transforms
  and a scroll-driven animation inside `@supports`. It adds no script, and links and `alt` text stay real.
- **Soft Folds.** One displaced surface in WebGL 2. Its fallback is a CSS gradient in the same colors.
  Text on it must have a contrast of 4.5:1 against the lightest and the darkest fold.
- **One live scene at a time.** Browsers limit the number of WebGL contexts. When a second scene comes
  into view, the first keeps its last frame.
- **Lost context.** On `webglcontextlost`, remove the canvas and show the fallback.

## 9. The 3D object block

```html
<figure>
  <model src="/models/mug.usdz" stagemode="orbit">
    <img src="/images/mug.webp" alt="Blue mug with a wide handle" width="800" height="800">
  </model>
</figure>
```

- **Import.** Add a `model` kind to `WYSIWYGMediaFileKind` (`usdz`, `glb`, in `public/models/`).
  `WYSIWYGMediaAssetImporter` already refuses files over 25 MiB. Check the file's first bytes, not only
  its name. Remove location data from the pictures in a scan, or refuse the file, as the video import does.
- **Picture and description.** Both are required. The owner chooses the picture, or takes it from the
  preview.
- **AR.** `<a rel="ar">` must hold exactly one `img` or `picture`. Show it only when
  `relList.supports("ar")` is true, and only for `.usdz`.
- **Three.js.** Load it with `import()` after the press. It is a template dependency with an exact version,
  and an unused block adds nothing to a site. The package is 21 MB on disk, so the container image grows
  and must be vendored again.
- **Security policy.** Three.js reads the pictures inside a 3D file through `blob:` addresses. The
  policy permits only `'self'` (and `data:` for pictures), so an object would lose its surface pictures,
  and only on the published site. Add `blob:` to `img-src` and `connect-src` only when the site has the
  block, in the same way as `EMBED_VIDEO_INLINE` in `csp.ts`. Only the site's own scripts can make a
  `blob:` address.
- **Compression.** Do not support Draco or KTX2 files at first. Their readers start a worker from a
  `blob:` address, which would need a wider policy. Tell the owner that the file can't be used.
- **Media type.** Safari expects `model/gltf-binary` and `model/vnd.usdz+zip`. Check what the published site
  sends, and set them in `_headers` if they are different.

## 10. Weight check

`page-weight.ts` counts `<script src>`, styles and pictures. It does not count a module's imports, an
`import()` or a 3D file. Change it to:

1. follow static imports in `dist/_astro/`, and add them to the page's weight;
2. count a `<model>` source as part of the first download;
3. report what a press loads as a separate number, from a `data-loads` attribute on the button.

A template test fails when a scene's compiled script is over 10 KB with Brotli.

## 11. The Mac app

- **Gallery.** Add the category **3D scenes** to `EffectCategory` and `effects.json`. Each scene needs a
  demo page. The demo generator copies only the component's own `<script>` text, so it must learn to
  include the imported module.
- **Placement.** The gallery's **Apply to Page** flow stays as it is. The page preview shows the live scene.
- **Editing.** While the owner edits the heading of a Raised Sign, show the plain heading. Draw the scene
  again when the edit ends.
- **Inspector.** The 12 placeable effects have no inspector fields today (`"propEditors": []`). The
  scenes need them, and a new `themeColor` editor. The inspector's list is in `WYSIWYGCanvasController`,
  not in the manifest, so change both.
- **Contrast.** Use `WCAGContrast`: at least 3:1 between the letters and the wall.
- **EmDash sites.** The block editor edits pages and layout on both site kinds, so scenes and objects work
  there. An article written in EmDash can't hold one in the first version.

## 12. Services

The first version needs no service. If owners later need files over 25 MiB, the owner's rule applies:
"For Anglesite, Cloudflare should be the preferred provider for any service. The default should be to use
Cloudflare services, free, then paid; then only offer GitHub or other alternatives as advanced options in
Settings. (or under a disclosure in dialogs)". Cloudflare R2 is then the first choice.

## 13. Tests

- **Template:** the existing effect tests, plus: no script over 10 KB, the fallback content is in the HTML,
  `aria-hidden` on each canvas, and no endless animation.
- **Script logic, with a fake drawing context:** drawing stops after the first 5 seconds; no frame off the
  screen; reduced motion gives a still picture; a slow device ends as a still picture; no WebGL returns
  the plain content.
- **Swift:** the new file kind, the size and type refusals, the catalog category.
- **By hand, before the first release:** a recent iPhone, an iPhone that is at least five years old, a
  low-cost Android phone, VoiceOver, and one published site.

## 14. Slices

| # | Slice | Size | Needs |
|---|---|---|---|
| 1 | Raised Sign, its inspector fields and the gallery category | M | decision 1 |
| 2 | Weight check: imports, 3D files and loads after a press | S | – |
| 3 | Photo Wall as a look of the Gallery block | S | decision 1 |
| 4 | Soft Folds | M | slice 1 |
| 5 | 3D object block: picture, `<model>` and AR Quick Look, with no new dependency | M | slice 2 |
| 6 | Three.js viewer for other browsers | M | slice 5, decisions 2 and 3 |
| 7 | Pause or end the endless motion in the existing effects | S | – |

Slice 7 repairs an existing fault. Particle Field, Aurora Gradient, Grain Overlay, Blob Morph, Mesh
Gradient and Dot Grid Pulse move without end and have no pause button, so they do not obey WCAG 2.2.2.

## 15. Not checked yet

- No scene has run on a phone or in a browser with WebGL 2. The prototype's shader was drawn with Mesa,
  its script logic was run with a fake drawing context, and its fallback was seen in a browser without
  WebGL 2.
- The `blob:` problem in section 9 comes from the Three.js 0.187.0 source code, not from a test.
- It is not known if `WKWebView` in the app shows `<model>`. If not, the preview shows the picture.
- The sizes come from Rollup and Terser. Astro's own build can give slightly different numbers.
