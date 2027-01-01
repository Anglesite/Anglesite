# Drawing Editor — Design

**Date:** 2026-12-31
**Status:** current

An owner can add a diagram, a map of a stand or a sketch to a page, and change it there, without another
program. The drawing is an SVG file, so it is sharp at each size, its words can be searched and read aloud,
and its colors can follow the site's theme.

The owner of the project approved this design and the plan at its end on December 31, 2026.

## What exists now

- A dropped or pasted SVG file is refused, and **Insert ▸ Image** makes a pixel copy of it.
- The website import leaves SVG files behind.
- The **Arrange** menu is planned: all of its items are gray.
- The Diagram block writes an SVG that it made itself into the page, with a check for what isn't safe
  (`MermaidDiagram.astro`, `src/lib/mermaid-svg.ts`).

## Decisions

### Our own small editor

Seven tools: Select, Rectangle, Ellipse, Line, Arrow, Draw and Text. A library for drawing brings its own
file format, its own look and much code that a page editor doesn't need. The model is Swift in
`AnglesiteCore`, with tests on each platform, and WebKit draws, because it draws the page too.

There are no drawings by AI.

### One SVG file

A drawing is a file in `public/images`, and nothing else: no second file with the "real" drawing that could
get out of step. Other programs open it, and a file from another program opens here.

- **A change to one part changes only the text of that part.** Sites are in Git, and the file may be by
  another program. `SVGDocument` keeps the source of each piece and writes it again.
- **A part that the editor doesn't know is sealed.** The owner can move, resize, order and delete it, and its
  code stays.
- **Numbers stay readable.** A move changes `x` and `y` where these are plain numbers. Only other parts get a
  `transform`.
- **The description for people who can't see it is in `<desc>`**, so it comes along to the next page. The
  editor asks for a description, or for the choice "Only decoration".

### Colors

A part has a color of the theme (text, primary, accent, surface, background), a fixed color or none. A theme
color is written in two ways:

```svg
<style>@media (prefers-color-scheme:dark){.f-primary{fill:#60a5fa}}</style>
<rect class="f-primary" fill="#2563eb"/>
```

The plain `fill` is correct in every program. In a page, the site's style sheet colors the class, so the
drawing changes with the theme. Where the file is shown as a picture, its own style has the dark colors.

### Safety

An SVG can hold a script, and a browser runs it when somebody opens the file's address. There are two checks:

1. On the way in, `SVGCleaner` keeps only what is on a list of the elements that draw. Links, other files
   and code go, and the app tells the owner what it took out.
2. At build, the block checks the file again, because a file can also come from Git.

A file that fails the second check, or that has styles or names of its own, is shown with `<img>`. A browser
runs no code in a picture, and one drawing's styles can't change the page or another drawing.

The reader is as strict as XML. It never reads another file, and limits the size (5 MB) and the depth.

### In pages, posts and feeds

The Drawing block writes the file into the page, as `role="img"` with its description. A post has a usual
Markdown picture, `![description](/images/stand.svg)`. A step after the build writes the drawing in its place
when it has a color of the theme. It isn't a Markdown plugin, because Astro keeps the HTML of a post until the
post changes, and would show the old drawing.

Feed readers, share cards, the Fediverse and Bluesky don't show SVG, so the app makes a PNG copy on save.

## Later

- An inline `<svg>` that is in a page already stays as it is.
- Gradients, curves with handles and layers: another program does these better, and its file still works.

## Plan

One pull request each:

1. The drawing model: read, make safe, change and write (`Sources/AnglesiteCore/Drawing`).
2. The Drawing block in the template, with the check at build.
3. SVG files come in: drop, **Insert ▸ Image**, paste and import.
4. The drawing sheet, with **Insert ▸ Drawing…**, Undo, the keyboard and VoiceOver.
5. The **Arrange** menu works.
6. The PNG copy, and the help page.
