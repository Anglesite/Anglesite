# The Anglesite mark: blue spray paint over a yellow gem

**Date:** 2026-12-26
**Status:** current
**Issue:** — (owner decision)

This record sets the mark of the app and where it goes. It replaces the direction of the
[July brainstorm](2026-07-09-app-icon-identity-brainstorm.md), a champagne crystal with hidden
brackets, which was never built into the app. The gem stays as a reference: *anglesite* is a mineral.

## Decision

The owner chose this on 2026-12-26, in three rounds of drawings:

- The mark is a spray-painted, cyberpunk `</>` in an electric, glowing blue. The About window and the
  AOL-inspired loading screen use the same design.
- References to the gem are a callback to the rock that the app is named after. A realistic anglesite
  crystal is not photogenic, so the gem has an iconic diamond cut, in anglesite's yellow.
- The paint is loose and freehand, and the gem is seen from the top. Drawings with a stencil, with a
  full crystal and with a diamond seen from the side were turned down.

![Drawings of the About window, the loading screen and its three steps](assets/spray-paint-identity/screens.jpg)

*Drawings, not screenshots of the app.*

## The mark

| Part | Rule |
|---|---|
| `</>` | Freehand strokes with overspray and drips. White-blue core, electric blue edge, blue glow. It always leads. |
| Gem | A round brilliant cut seen from the top, in the yellow of anglesite. It stands behind the strokes and between the brackets. |
| Wall | Dark painted concrete. The paint is the only light. |
| Small sizes | 64, 32 and 16 px are drawings of their own, with fewer and larger facets and no spray grain. A reduced copy of the large drawing turns the gem into a gold ball. |

| Color | Hex |
|---|---|
| Electric blue | `#0A3BFF` |
| Lit blue | `#78C7FF` |
| Anglesite yellow | `#ECC931` |
| Yellow highlight | `#FFF7C8` |
| Wall | `#1C212B` |

## Where it goes

- **App icon**, the Safari extension's icon and the Help Book's icon.
- **iPhone and iPad app icon** (`Resources/Assets-iOS.xcassets`). It is the same drawing, cut at the
  edge of the Mac icon to a full square, because iOS cuts the corners and adds the rim. iOS makes the
  smaller sizes from it. There are two more versions:
  - **Dark** has no wall. Its background is transparent, so the dark background of iOS shows behind
    the glow.
  - **Tinted** is gray, and iOS adds the color. The strokes stay the brightest part and the gem steps
    back, because plain gray makes the yellow as bright as the paint.
- **About window** (`AboutView`). It replaces the standard About panel and keeps its facts: version,
  build, phase, macOS version and copyright. It adds a button for the acknowledgments and a link to
  the app's website. The name is a hidden link to the Wikipedia article about the mineral: it looks
  like plain text, but VoiceOver says that it is a link. Both links carry the same UTM tags
  (`utm_source=anglesite`, `utm_medium=app`, `utm_campaign=about`). A click on the mark shows the
  thanks to the beta testers in place of the facts. The names are in `BetaTester.all`.
- **Loading screen** (`StartupProgressView`). The three panels start as chalk outlines and fill with
  paint. The yellow comes on only in the last panel, when the site is ready. That panel is a punk
  concert: a crowd with raised fists stands below the lit mark, and no hand covers the mark. The
  tips and the modem sound do not change. The status line and Show Logs have a section below.
- **Publish drawer.** The 18-point strip there keeps its symbols, and its last cell shows the icon.
  Nothing in it moves.

The rest of the app keeps the system colors and materials. The July plan for a new accent color in
the app is dropped.

AOL's sign-on screen gave the idea of three panels that light up. The figures are new drawings, and
no AOL artwork, logo or name is in the app.

## Motion

- **About window.** The mark is a neon sign. It starts with a stutter, and after that only its last
  bracket has a bad contact. No second holds more than three flashes, which is the limit of
  [WCAG 2.3.1](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html).
  `NeonFlickerTests` counts them.
- **Loading screen.** Neon gas moves in the strokes of each lit panel. The newest panel also plays its
  scene in a loop: the walker walks, the runner runs, and the crowd jumps. The ready scene stays on
  screen for half a second, as before, so a start takes no longer.
- **Cost.** Core Animation plays finished pictures (`NeonMotion.swift`), so the main thread does no
  work for them while a site starts. The motion stops when nobody can see the window.

The still pictures are the first pictures of the loops, so nothing jumps when a loop fades in. A loop
is 32 pictures side by side on one sheet, 24 of them in a second. The two sheets of a person are the
scene in motion and the still scene with moving gas.

## Status line and log

- **Status line** (`StartupTerminalLine`). A terminal of one line, with blue text in Syne Mono. It
  shows text memes of the early internet, in the spirit of the loading messages of city-building
  games. `StartupQuips` has a list for each phase, and says which jokes to leave out.
- **The hidden part.** Under the pointer, or after a click, the log of this start rushes through the
  same line. There is no hint of it on the screen, on purpose.
- **Show Logs** (`StartupLogReader`). A disclosure under the tip opens the log of this start, and a
  button there opens the Debug pane. Both show the same lines as the Debug pane, with nothing hidden.
- **Font.** Syne Mono has the SIL Open Font License 1.1. The file is in `Resources/Fonts`, unchanged,
  with its license beside it, and Acknowledgments lists it. The system's monospaced font draws the
  characters that it lacks, such as box lines.

## Accessibility

- All text on the wall is white, or white at 80 percent for text that ranks lower. The table gives the
  contrast on the lightest part of each picture, with single-pixel grain smoothed out:

  | Text | About window | Loading screen, no light | Loading screen, full light |
  |---|---|---|---|
  | White | 14.7:1 | 12.9:1 | 11.3:1 |
  | White at 80 percent | 9.9:1 | 8.9:1 | 7.8:1 |

- Increase Contrast removes the texture and the light from the loading screen and makes the panel
  borders stronger.
- Reduce Motion removes the fade of the panels and all the motion above. Dim Flashing Lights keeps the
  neon sign steady.
- VoiceOver reads the plain name of the phase in place of the joke. The hidden part is silent there,
  because the log reader shows the same log. With Reduce Motion, the line shows only the newest log
  line, and its cursor doesn't blink. Its text has a contrast of 8.8:1.
- The pictures are decorative. VoiceOver reads "Progress: 2 of 3 steps complete" for the panels, as
  before.

## How the art is made

`scripts/generate-app-art.py` draws all of it from code, with fixed random seeds. It needs NumPy and
Pillow. The build and CI do not run it, because the pictures are committed. It replaces
`scripts/generate-app-icon.swift`, which drew the earlier mark.

## Not done yet

- **An Icon Composer file.** Apple's
  [current guide](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
  recommends one layered file, which also gives dark, clear and tinted versions. The app still uses
  PNG files in an asset catalog. Xcode uses an Icon Composer file in place of the catalog when both
  are there.
- **The Linux package** has a placeholder icon (`packaging/flatpak/icons`).
