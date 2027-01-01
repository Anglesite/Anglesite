# Anglesite Menu Bar — North-Star Information Architecture

**Date:** 2026-07-13
**Status:** Approved design
**Relates to:** #518 (menu/toolbar completeness umbrella), #517 (Find + Format), #520 (search backend), #496 (Component Editor), #242 (package model), #334 (Personal Publishing OS), #459 (Claude Code removal)

## 1. Intent

This spec defines the **complete target menu bar** for Anglesite — the finished app's IA, not a
delta against today's menus. The structure is modeled on the iWork menu bar (the correct
precedent for a document-centric Apple creative app) and reconciled with Anglesite's realities:
sites are `.anglesite` packages whose `Source/` is a git repo (#72, #242), and the editing
surface is the Component Editor (#496), which is landing in slices.

**Rollout policy (decided): full skeleton, disabled items.** The entire menu structure ships in
one release. Items whose backing does not exist yet render disabled (standard dimmed state, no
explanatory suffix). Every item below carries an availability tag:

| Tag | Meaning |
|---|---|
| `shipped` | Works today (post-#518 sweep) |
| `app` | Deterministic app work; no editor dependency |
| `editor` | Requires Component Editor write path (#496 slice 2+) |
| `subsystem` | Requires a new subsystem defined in §4 |

Shortcut re-keys (§3) land **with** the skeleton so muscle memory changes only once.

> **Documented convention departure (#960, owner decision 2026-08-15).** Shipping the full
> skeleton means Release builds carry a large set of permanently-disabled `PlannedItem` rows
> (`Sources/AnglesiteApp/MenuSkeleton.swift`) — 113 at the time of the #960 audit, 74 of them
> in Insert/Format/Arrange — whose reserved shortcuts are dead keys until their features land.
> This departs from the macOS convention (see
> [`docs/mac-assed-app-spec.md`](../../mac-assed-app-spec.md) §2 and its release
> acceptance checklist) that a disabled item means *"not applicable right now — change the
> selection or state and it will light up."*
>
> - **Why it's intentional:** the skeleton keeps the north-star IA visible in every build —
>   roadmap visibility for users and testers, a standing design-review surface, and reserved
>   shortcut assignments and menu placement that stay stable so muscle memory changes only
>   once.
> - **Trade-off acknowledged:** at this ratio, dimmed items stop carrying the conventional
>   "change state to enable" signal, which can devalue the genuinely state-dependent
>   disabling elsewhere (deploy/backup gating, the Find items). A user opening Format today
>   can use none of its rows.
> - **Re-examination checkpoint:** revisit before the #617 App Store submission. Weigh
>   #960's options 1–2 (Debug-only skeleton via a build flag, or hiding menus that are
>   entirely planned) against the shipped/planned ratio at that point; an App Review pass
>   over a mostly-dead menu is a bad first impression independent of the reservation
>   argument.

## 2. Menu-by-menu IA

Top-level lineup: **Anglesite · File · Edit · Insert · Page · Format · Arrange · View ·
Website · Window · Help** (iWork reference order).

> **Menu-order deviation (decided 2026-07-13):** SwiftUI places all custom `CommandMenu`s
> between the View and Window menus, so the shipping order is *Anglesite · File · Edit ·
> View · Insert · Page · Format · Arrange · Website · Window · Help*. Achieving the exact
> iWork order needs an AppKit `NSApp.mainMenu` reordering shim that survives SwiftUI menu
> rebuilds — deferred to a follow-up spike; the SwiftUI order is accepted until then.

Global rules:

- **One command, one menu home.** Commands may also appear in context menus and the toolbar,
  never in two top-level menus.
- **Focus-scoped targets.** Edit-menu verbs (Cut/Copy/Delete/Duplicate) act on the focused
  surface — navigator selection or editor selection — via the established
  `.focusedSceneValue` → `@FocusedValue` plumbing.
- All strings go through the String Catalog (#528). Every item is reachable by keyboard and
  VoiceOver.

### 2.1 Anglesite (app menu)

| Item | Tag | Notes |
|---|---|---|
| About Anglesite | shipped | Own window since the [spray-paint identity](../../specs/2026-12-26-spray-paint-identity-decision.md) |
| Settings… ⌘, | shipped | |
| Provide Anglesite Feedback… | app | Opens `https://anglesite.dwk.io/feedback/` |
| Privacy & Analytics… | app | Opens the Settings pane governing App Store analytics consent (Keynote pattern) |
| Services ▸ / Hide / Hide Others / Show All / Quit | shipped | Standard, automatic |

### 2.2 File

Document verbs follow the **git-backed document model** (§4.1). Site-operations items
(Settings/Analytics/Logs) live in the Website menu, not File.

| Item | Tag | Notes |
|---|---|---|
| New Site… ⇧⌘N | shipped | Scaffold flow. ⌘N belongs to Page ▸ New Page… (Xcode convention: the everyday unit gets the fast key) |
| Open… ⌘O | shipped | `NSOpenPanel` on the `.anglesite` UTI |
| Open Recent ▸ | shipped | Recents registry |
| Close ⌘W | shipped | |
| Save ⌘S | shipped | |
| Duplicate ⇧⌘S | app | Copies the package with a **fresh site UUID** (#242 identity rule); registers in recents |
| Save As… (⌥ alternate of Duplicate) | app | Modern-macOS alternate item |
| Rename… | shipped | |
| Move To… | app | Relocates the package; recents registry and (MAS) security-scoped bookmark update |
| Revert To ▸ | subsystem §4.1 | Last ~10 `Source/` commits (message + date), then **Browse All Versions…** |
| Reveal in Finder | shipped | |
| Share… | shipped/app | ShareLink (#523) for deployed/preview URL; adds "Package as Single File" option (§4.2) |
| Import Site… | shipped | |
| Export To ▸ Astro Website… · Built HTML… | shipped/app | Astro Website = `Source/` copy-out (today's export). Built HTML = build in the site runtime, save `dist/` |
| Reduce File Size… | subsystem §4.3 | Git-repo size reduction (unused binary blobs) with savings report |
| Advanced ▸ Change File Type ▸ Single File · Package | subsystem §4.2 | Keynote semantics |
| Advanced ▸ Language & Region… | app | Per-site i18n setup: localized routes, hreflang, language switcher |
| Set Password… | subsystem §4.2 | iWork-style package encryption |
| Print… ⌘P | shipped | |

**Cut:** *Activity Settings…* — collaboration is v2; reserved for then.

### 2.3 Edit

| Item | Tag | Notes |
|---|---|---|
| Undo ⌘Z / Redo ⇧⌘Z | shipped | #527 |
| Cut ⌘X / Copy ⌘C / Paste ⌘V / Paste and Match Style ⌥⇧⌘V / Delete | shipped/editor | Focus-scoped. On the page canvas with a block selected and no text session, Cut/Copy/Paste act on the whole block, also across pages of one site (#2316). Copy writes HTML and text at once, then adds the block payload from the sidecar's `get_node_source` (anglesite-skills#487); while text is being edited they act on the text. In the Component Editor outline, Cut/Copy/Paste act on the selected node and share the canvas pasteboard type, so a node moves or copies between components and pages; Delete (and the Delete key) removes the selected node. Cut, Paste and Delete are undoable. Copy reads the node with the sidecar's `get_node_source` (anglesite-skills#487) |
| Duplicate ⌘D | shipped/editor | Shipped for navigator (#516); extends to editor selection ("Duplicate Selection" folds in) |
| Select All ⌘A / Deselect All ⇧⌘A | shipped/editor | |
| Move Up ⌥⌘↑ / Move Down ⌥⌘↓ | shipped | Moves the selected canvas block or Component Editor outline node one place among its siblings; the non-drag alternative to reordering by drag (WCAG 2.2 SC 2.5.7, #2293). Also in the block and outline context menus; VoiceOver announces the new position |
| Select Parent ⌃⌘↑ | editor | Walks up the element/zone tree (code-editor expand-selection convention). On the page, ← does the same. ⌥⌘↑ is Move Up (#2293) |
| Rewrite ▸ | editor | The rewrites of the bar over selected text, and Accept Suggestion ⌘↩ and Discard Suggestion, for the keyboard. In the place of Apple's Writing Tools |
| Remove Highlights and Comments | subsystem §4.4 | |
| Find ▸ Find… ⌘F · Find Next ⌘G · Find Previous ⇧⌘G · Find & Replace… ⌥⌘F · Use Selection for Find ⌘E · Search Site… | app/editor | The #517 work; Search Site… shares the #520 backend |
| Spelling and Grammar ▸ / Substitutions ▸ / Transformations ▸ / Speech ▸ | app/editor | Standard system menus. Substitutions defaults: Smart Quotes, Smart Dashes, Smart Web/Email Links, Smart @ Mention Links **on**; Smart Phone Number Links, Text Replacements off. See §4.5 for @ mentions and the zone-suppression rule |
| AutoFill ▸ / Start Dictation / Emoji & Symbols | shipped | System items |

**Cut:** *Clear All* (no standard macOS meaning; Select All + Delete covers it).

### 2.4 Insert

Every Insert item emits **semantic HTML/MDX into the page source through the Component Editor
write path** (plugin `apply-edit`, zone-aware). The whole menu is tag `editor` except where
noted. Menu items are grammar; the editor is the pen — the menu enables wholesale when the
write path lands.

- **Component ▸** Component Gallery… · New Component… · *(recently used components listed
  inline)* — *New Component… relocates from today's File ▸ New submenu (#516)*
- **Sections ▸** Article · Section · Navigation · Sidebar (`aside`) · — · Header · Footer · Heading Group
  (`hgroup`) · — · Search — *shipped 2026-12-31; see "HTML elements" below*
- Figure — *goes around the selected picture, or is a new one with a caption*
- **Heading ▸** Heading 1–6 — *renamed from "Header" to avoid collision with Page ▸ Edit
  Header (site chrome); HTML calls these headings*
- Paragraph · Horizontal Rule · Preformatted Text · Blockquote · Address
- **List ▸** Ordered · Unordered · Description · — · List Item — *`<dl>` was "Association" until
  2026-12-30; now it has the name of the element, as in Format*
- **Rich blocks (submenus; variants populated from the template's component library):**
  Table ▸ · Image ▸ · Video ▸ · Audio ▸ · Image Gallery ▸ · Form ▸
- Line Break (`br`, ⇧Return in the text) · Line Break Opportunity (`wbr`) · Highlight · Comment ⇧⌘K — draft annotations (§4.4)
- Image Playground… `app+editor` (ImagePlayground API) · Web Video… (privacy-friendly
  YouTube/Vimeo embed component) · Import from Phone ▸ (Continuity Camera: Take Photo / Scan
  Documents / Add Sketch) · Record Audio… (AVFoundation)
- Equation… ⌥⌘E — editor sheet emitting **MathML** (native browser rendering); accepts LaTeX
  input. The owner types in the formula itself, LaTeX is a second field, and no library is used
  *(owner decision, 2026-12-31)*
- Drawing… — editor sheet for shapes, lines and words; the site gets one SVG file with a
  description. Our own editor, no library *(owner decision, 2026-12-31)*
- **Advanced ▸** — lesser-used elements: Embed · Details & Summary · Dialog · Progress Bar ·
  Meter · Custom Element… *(attribute editing is NOT here — it lives in the
  Inspector's Attributes tab, §2.8)*
- Choose… ⇧⌘V — insert any file from disk (iWork parity); media routes through the asset
  pipeline

**HTML elements (2026-12-31, owner decision).** The
[elements of the HTML standard](https://html.spec.whatwg.org/multipage/#toc-semantics) that an owner adds
to a page by hand. Each one comes with what it needs to help a visitor, and its item is gray where the
standard doesn't allow it.

| Item | Adds | Gray when |
|---|---|---|
| Article, Section, Sidebar | The element with a heading, one level below the heading around it, and a paragraph | In an `address` |
| Navigation | `nav` with a name for screen readers (**Name** in the Inspector) and an empty list | In an `address` |
| Header, Footer | `header` at the start of the article, section or sidebar around the selected block, with its heading in it. `footer` at its end | Not in one, or it has one. The page's own come from the site's layout |
| Heading Group | `hgroup` with the selected heading, or a new one, and a line under it | In another one |
| Search | `search` with a form that opens the site's search page | The site has no `src/pages/search.astro` |
| Figure | `figure` with the selected picture, or a new one, and a caption | In another one, around a picture |
| Details & Summary | `details` with its `summary` and a paragraph | |
| Dialog | A button, and the `dialog` that it opens. The browser does it (`command`, `commandfor`), with no script | |
| Progress Bar, Meter | The element with its label. **Value** and the limits are in the Inspector | |
| Line Break, Line Break Opportunity | `br` or `wbr` at the caret | No caret in a text |

All are gray in a post, which is Markdown. In neither this menu nor Format: `html`, `body`, `main` and the
metadata elements (the layout has them), `div` and `span` (no meaning), and the parts of a larger element.

**Cut:** *Script* and *Canvas* (2026-12-31): they do nothing without code. *Inline Frame*: **Embed** makes
one, and asks for the owner's permission first. A page that has one of these keeps it. *Formula ▸ (Sum/Average/…/New Formula)* — implies a formula engine over table data;
no demonstrated demand in a website builder. May revisit if data tables grow computation.

### 2.5 Page

| Item | Tag | Notes |
|---|---|---|
| New Page… ⌘N | shipped | The everyday create action gets ⌘N (relocates from File ▸ New) |
| New Post… | shipped | Typed-content creation (#516); relocates from File ▸ New |
| New Item… | shipped | A product, a dish, a service or a plan, with its price. Replaces the planned New Inventory… |
| Edit Header / Edit Footer | editor | Opens site-chrome header/footer layout zones in the editor |
| Styles… | editor | Page/site style editor: theme tokens, type scale — the design-system surface |
| Collections ▸ New Blog… · New Podcast… | app | Typed collections from the content-type registry (#335) |
| Collections ▸ Add RSS Feed to Directory / Remove RSS Feed | subsystem §4.6 | Site's public feed directory (blogroll) |

Page deletion/duplication stays in **Edit ▸ Delete / Duplicate** acting on the navigator
selection (shipped, #516) — no duplicate items here.

### 2.6 Format

**Revised 2026-12-30 (owner decision):** *"“Turn Into” is a non-standard editing flow. The entire menu
should follow macOS text editing UX standards with HTML native elements copy."* So the order and the
shortcuts are those of [Apple's guidelines](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)
and of Apple's own text apps, and the names are those of the HTML elements. Every other menu that
offers these elements (Insert, the block's context menu, `/`, the **+** button) uses the same names.

| Item | Tag | Notes |
|---|---|---|
| Font ▸ Strong ⌘B · Emphasis ⌘I · Underline ⌘U · Strikethrough · — · Superscript ⌃⌘+ · Subscript ⌃⌘− · Small · Marked Text ⇧⌘H · — · Copy Style ⌥⌘C · Paste Style ⌥⌘V | shipped | All work on a page. In a post, Strong, Emphasis and Strikethrough do, and Copy and Paste Style with these three. Superscript takes the place of Subscript, and the reverse. Apple puts Copy and Paste Style in Font. A style is the formats of this submenu and the alignment. What is in Phrase, and the link, stay on their text, because they say what it is. Paste Style on a part of a text changes only its formats. The keys for Superscript, Subscript and Marked Text (`mark`) are those of Pages |
| Phrase ▸ Code · Keyboard Input · Sample Output · Variable · — · Citation · Inline Quotation · Definition · Abbreviation · — · Inserted Text · Deleted Text · — · Keywords (`b`) · Alternate Voice (`i`) · — · Date or Time… (`time`) · Ruby Annotation… (`ruby`) | shipped | All work on a page, and Code and Ruby Annotation… in a post. Elements with a meaning and no place in Apple's Font menu. Code has no shortcut (⌘E belongs to Use Selection for Find). Keywords and Alternate Voice look like Strong and Emphasis, so they aren't in Font, they have the names of the standard's [list of elements](https://html.spec.whatwg.org/multipage/indices.html#elements-3), and a help tag says what each is for. One takes the place of the other. A small window asks for the date or the reading |
| Text ▸ Align Left ⌘{ · Align Center ⌘\| · Justify · Align Right ⌘} · — · Writing Direction ▸ | shipped | Apple's items, in Apple's order, with a check mark at what the text has. All work on a page, and are gray in a post, because Markdown has no mark for them. Alignment is one of four classes (`text-start`, `text-center`, `text-end`, `text-justify`) with its rules in the site's `global.css`, so a theme change keeps it. Left and Right are saved as start and end, so they are also correct in a text that goes from right to left. Justify hyphenates, and a small screen shows such a text without it ([WCAG 1.4.8](https://www.w3.org/WAI/WCAG22/Understanding/visual-presentation) advises against it for long texts). Left to Right and Right to Left are the text's `dir`. Writing Direction also has Isolate from the Text Around It (`bdi`) and Force Left to Right and Force Right to Left (`bdo`), which work on a page |
| Paragraph ⇧⌘B · Heading ▸ Heading 1–6 ⌥⌘1–⌥⌘6 · Blockquote ⌘' · Preformatted Text ⇧⌘M · Address | shipped | Directly in the menu, with a check mark at what the selected text is, as in Apple's Notes, whose shortcuts these are. Only Heading is a submenu, because its name repeats |
| Unordered List ⇧⌘7 · Ordered List ⇧⌘9 · Description List · Increase List Level ⌘] · Decrease List Level ⌘[ | shipped | The choice of the other kind changes the whole list. The choice of the checked one ends it. A term leaves a description list with its descriptions |
| Add Link… ⌘K / Remove Link | shipped | ⌘K claimed for links (see §3) |

Left out: `span` has no meaning, and `data` has a value that only a script reads. `b`, `i`, `bdi`, `bdo`,
`time` and `ruby` were left out until 2026-12-31, when the owner asked for them. Ruby Annotation… has one reading for all of the text, or one for each character. A post has its HTML, because Markdown has no mark for it: `<ruby>**東京**<rt>とうきょう</rt></ruby>`, with the marks for bold text inside, since Markdown doesn't read `**` between a tag and a letter. `wbr` is in Insert.

**Cut:** *Turn Into*. *Table*, *Image*, *Auto-Align Table Cell*, *Copy Animation* and *Paste Animation*
(2026-12-30): not text commands, and none of them did anything. *Conditional Highlighting…* — Numbers
feature presuming the cut formula/data-table subsystem. *Format ▸ Advanced* is also cut: lesser-used
**elements** moved to Insert ▸ Advanced; **attribute** editing moved to the Inspector's Attributes tab.

### 2.7 Arrange

**Contextual:** items enable only when the selection lives in a freeform-capable context;
disabled for flow content. **Shipped for the Drawing sheet** (Insert ▸ Drawing…), the first such
context. Still to come, tag `editor`: hero/canvas components, image overlays, and **Group on flow
content = wrap selection in a container element**.

- Bring Forward · Bring to Front · Send Backward · Send to Back
- Align Objects ▸ Left / Center / Right / — / Top / Middle / Bottom
- Distribute Objects ▸ Horizontally / Vertically *(added for iWork parity — nearly free next
  to Align)*
- Flip Horizontally / Flip Vertically
- Lock ⌘L / Unlock ⌥⌘L
- Group ⌥⌘G / Ungroup ⇧⌥⌘G

### 2.8 View

| Item | Tag | Notes |
|---|---|---|
| Show Preview ⌘1 / Show Editor ⌘2 / Show Graph ⌘3 | shipped | |
| Show/Hide Chat ⌃⌘K | shipped | **Re-keyed** from ⌘K (§3) |
| Show/Hide Related Pages | shipped | |
| Inspector ▸ Style · Animation · Attributes · — · Show Next/Previous Inspector Tab · — · Hide Inspector ⌥⌘I | shipped/app | Dynamic per selection. **Attributes tab** hosts element-attribute editing (id, classes, data-*, ARIA) with advanced attributes behind disclosures |
| Show/Hide Sidebar (system default shortcut) · Customize Toolbar… | shipped | #510/#519 — shortcuts owned by SwiftUI `SidebarCommands`/`ToolbarCommands` |
| Reload ⌘R · Back ⌃⌘← · Forward ⌃⌘→ · Actual Size ⌘0 · Zoom In ⌘+ · Zoom Out ⌘− | shipped | Back/Forward **re-keyed** from ⌘[/⌘] (§3) |
| Preview Appearance ▸ System · Light · Dark | shipped | The preview only; the site doesn't change. Also a toolbar item |
| Enter Full Screen | shipped | Standard |
| Show Debug Pane ⌥⌘D | shipped | Debug hidden in Release unless enabled. Show Web Inspector ⇧⌥⌘I removed in #1099 — it only worked through private WebKit API that's compiled out in the shipping (MAS) target |

### 2.9 Website

The single home for "operate the site" — absorbs the shipped Site menu plus the outline's
Website menu. Groups top to bottom:

| Group | Items | Tag |
|---|---|---|
| Configure | Website Settings… · Analytics… · Logs… | shipped/app — Analytics/Logs are in-app provider-backed views |
| Preview | Preview in ▸ Default Browser · — · Safari · Chrome · Firefox | shipped/app — generalizes Open in Browser |
| Publish | **Publish… ⇧⌘P** · Share a Draft… · Pause Automatic Publishing / Resume Publishing · Earlier Versions… · Recheck Readiness · Backup | shipped — *Publish renames Deploy (the Personal Publishing OS verb); `pre-deploy-check` still gates it, no override. Share a Draft… (#2781) opens a sheet that makes, lists and deletes drafts, which are copies of the site with a link of their own; it is enabled for every site, and the sheet says why when a site can't have drafts. Pause/Resume (#2213) is one item that names what it will do, per site. Earlier Versions… (#2213) opens the go-back sheet, enabled once the site has published* |
| Quality | Audit · Harden… · Siri AI Readiness… | shipped |
| Grow | Domain… · Add Integration… · Assistant ▸ Review Copy… / Social Media Plan… / Design Interview… | shipped |
| Source | GitHub ▸ View on GitHub / Publish to GitHub… | shipped |
| Run | Dev Server ▸ Start / Stop / Restart ⌥⌘R | shipped |
| Provider | Cloudflare ▸ Dashboard / Config… | app — submenu named for the connected provider; external links. No Analytics/Logs here (the in-app views above cover them) |

### 2.10 Window · Help

**Window:** fully standard/automatic (Minimize ⌘M, Zoom, tiling, open-windows list, Bring All
to Front). No custom items.

**Help:** Anglesite Help (Help Book, shipped) with automatic search · Help for This Website
`shipped` (the help page for the site's kind) · Kind of Website… `shipped` · What's New in Anglesite
`app` · Anglesite Website `app`. (Feedback lives in the app menu.)

## 3. Shortcut registry — conflicts and re-keys

Three shipped shortcuts move; all land with the skeleton release:

| Shortcut | Was (shipped) | Becomes | Rationale |
|---|---|---|---|
| ⌘K | Toggle Chat | **Add Link…** | macOS editor convention (iWork, Mail) is near-sacred in an editing-first app |
| ⌃⌘K | — | Toggle Chat | One modifier from ⌘K; no conflicts |
| ⌘[ / ⌘] | Preview Back/Forward | **Decrease/Increase Indent** | Editor convention (iWork, every text editor) |
| ⌃⌘← / ⌃⌘→ | — | Preview Back/Forward | Xcode's navigation-history keys — the right precedent for an editor with an embedded browser |
| ⇧⌘D | Deploy | *(retired with the rename)* | |
| ⇧⌘P | — | Publish… | Mnemonic for the renamed verb |
| ⌘N / ⇧⌘N | New Site / (varies) | New Page… / New Site… | Xcode convention: everyday unit gets ⌘N |

Non-conflicts by design: ⌘D Duplicate is one focus-scoped command (navigator item or editor
selection); ⇧⌘K Comment (iWork parity) coexists with ⌘K/⌃⌘K; ⌥⌘E Equation (Pages parity);
⇧⌘V Choose (iWork parity); ⌥⌘C/⌥⌘V Copy/Paste Style (iWork parity); ⌘L/⌥⌘L Lock/Unlock and
⌥⌘G/⇧⌥⌘G Group/Ungroup (iWork parity).

## 4. Subsystem definitions

### 4.1 Git-backed document versions (Revert To)

Versions are **git commits of `Source/`** — no NSDocument version store (it would compete with
git as source of truth, #72).

- **Revert To ▸** lists the last ~10 commits (subject line + relative date).
- **Browse All Versions…** opens a history browser over `git log` (list UI, not the
  Time-Machine starfield): per-commit preview of the rendered page where feasible, diff
  summary otherwise.
- Reverting creates a **safety commit** of any uncommitted work first, then applies the
  revert as a new commit (`git revert`-style, history-preserving — never a destructive
  reset). Clones remain valid.

### 4.2 Single File and Set Password (at-rest states)

Keynote semantics, with one Anglesite-specific rule that reconciles them with #72:

> **Single-file and encrypted are transport/at-rest states.** The app rehydrates a
> single-file or encrypted package to normal package form to edit it. git/CLI/VS Code interop
> applies to the rehydrated package.

- **Change File Type ▸ Single File** produces a zipped single-file `.anglesite` (cloud-drive-
  safe sharing — third-party drives mangle package directories). **▸ Package** converts back.
  Opening a single-file site rehydrates before the window appears.
- **Set Password…** encrypts the package like an iWork document password. While locked, the
  `Source/` repo is not externally clonable — that is the user's explicit, informed trade
  (the password sheet says so). Keys via Keychain; standard iWork password/hint UX.

### 4.3 Reduce File Size

Targets the **git repository's** size — primarily unused binary blobs.

- v1 semantics: identify binary assets no longer referenced by the current site, offer
  removal from the working tree, then repack (`git gc`). Report bytes saved.
- History rewriting (purging blobs from past commits) is offered only as an explicitly
  destructive second step. If `Source/` has a **git remote configured**, the warning states
  that it invalidates existing clones (#72 — clones are first-class); with no remote there
  are no clones, so the step runs with an ordinary confirmation and no clone warning.

### 4.4 Highlights & Comments (draft annotations)

Single-author review marks. Stored in the page source as build-stripped annotations
(data attributes or a sidecar file — implementation's choice, but they must never reach
published output). Visible in editor and preview only. **Edit ▸ Remove Highlights and
Comments** clears all in the current page. Collaboration (multi-user threads) is v2, along
with Activity Settings.

### 4.5 Smart @ Mention Links

`@` mentions resolve **Fediverse and ATmosphere identities**: `@user@instance.social` via
Webfinger; AT Protocol handles (`@name.bsky.social`) via AT resolution. Substitution emits a
profile link (microformats-annotated, positioning for #334 V-4 ActivityPub work).

**Zone-suppression rule (applies to all substitutions):** smart quotes/dashes/links must not
fire inside code spans, code blocks, or frontmatter — curly quotes in code or YAML break
builds. The substitution layer is zone-aware, same as the edit overlay.

### 4.6 Feed directory

Page ▸ Collections ▸ Add/Remove RSS Feed manage the site's **public feed directory**
(blogroll): a typed content object rendering as a directory page + OPML. Fits the
content-type registry (#335).

## 5. Cut list (recorded so they don't silently return)

| Cut | Reason |
|---|---|
| Formula ▸ (+ New Formula) | Formula engine over table data; no demonstrated demand |
| Conditional Highlighting… | Presumes the cut formula/data-table subsystem |
| Clear All | No standard macOS meaning |
| Activity Settings… | Collaboration is v2; returns with it |
| Format ▸ Advanced | Elements → Insert ▸ Advanced; attributes → Inspector Attributes tab |
| Transformations ▸ Rotate to Horizontal / Full Width | Not standard macOS transformations; system menu ships its standard set |

## 6. Architecture & rollout

- **`Commands`-type-per-menu** continues: new `InsertCommands`, `PageCommands`,
  `FormatCommands`, `ArrangeCommands`; `WebsiteCommands` absorbs `SiteMenuCommands`.
  State/actions publish via `.focusedSceneValue`, read via `@FocusedValue` (established
  pattern). Note the verified anchor asymmetry: `after:` groups render in declaration order,
  `before:` groups in reverse declaration order (see `AnglesiteApp.swift` comments).
- **Availability gating:** each item's enabled state derives from a capability check
  (focused-scene value presence for shipped items; feature-flag/capability protocol for
  gated ones), not per-item ad-hoc logic.
- **Sequencing:** (1) skeleton + re-keys + renames (Publish, Heading) in one release;
  (2) `app`-tagged items as normal feature work; (3) `editor` items enable per Component
  Editor slice; (4) each §4 subsystem gets its own issue ladder.
- The skeleton release supersedes the remaining scope of #517/#520's menu placement (their
  backends remain their own issues) and closes out #518's "Format menu" line.
