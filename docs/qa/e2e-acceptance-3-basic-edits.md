# E2E Acceptance — Part 3: Basic Edits

**Sequence:** Part 3 of 5 — requires Part 2's exit state ("QA Bakery" open, preview ready).
**Scope:** the everyday editing loop: navigator + inspector edits, in-preview block editing and image drop, new page/post/component, rename/duplicate/delete, the Component Editor styles panel, save/undo/conflict semantics, and the git ledger.

A PASS here (with evidence) closes the owed manual verifications **#586** (navigator content commands), **#491** (Component Editor slice-1 smoke), and — run on this sandboxed target with the git evidence recorded — **#656** (SwiftGit2 content-ops MAS smoke).

## Purpose

Verify the app's editing surfaces write to `Source/`, the preview hot-reloads, undo behaves per surface, and git stays the source of truth: per-operation commits for content ops and typed saves, working-tree-only writes (plus the hidden `anglesite/edits` undo branch) for overlay edits.

## Layout orientation (case 1 verifies this inventory)

- **Navigator** (sidebar): Pages, Posts, Collections, Components, Styles, Metadata groups; a Cleanup section once content exists.
- **Center pane**: segmented **Preview / Editor / Graph** switcher pinned in the toolbar center (⌘1/⌘2/⌘3); the Editor tag only exists while a file editor is active.
- **Inspector** (right, ⌥⌘I): metadata form for the selected page/post.
- **Selection semantics — the key UX rule:** selecting a **page or post** keeps the center pane on **Preview** (navigating to that route) and loads its metadata into the **Inspector**; selecting a **component/style/metadata file** opens the center **Editor**. There is no center-pane document editor for pages/posts.
- **The selection follows the page:** a link clicked in the preview, Back and Forward select that page's row in the navigator, and open the folder it is in. An element selected on the page shows its details in **Metadata**, also when the Website Inspector was open.
- **Toolbar** defaults: Site Graph, Backup, Audit, Open in Browser, Publish Site (+health badge), Chat, Inspector.

## Acceptance Matrix

| # | Case | Result | Notes |
|---|---|---|---|
| 1 | Window layout + selection semantics |  |  |
| 2 | Edit page metadata via inspector (⌘S, commit) |  |  |
| 3 | In-preview block text editing (+ ⌘Z undo) |  |  |
| 4 | Image drop with auto alt text |  |  |
| 5 | Save conflict: Keep My Changes / Reload |  |  |
| 6 | New Page / New Post / New Component |  |  |
| 7 | Rename (inline) |  |  |
| 8 | Duplicate (⌘D) |  |  |
| 9 | Delete (⌘⌫) with undo + redirect offer |  |  |
| 10 | Component Editor: styles write round-trip |  |  |
| 10b | Style one element on a page |  |  |
| 11 | Dev-server controls (Stop/Start/Restart) |  |  |
| 12 | Git ledger matches the surface rules |  |  |
| 13 | (Device-gated) Chat edit + unavailable copy |  |  |
| 14 | Connect a page to its translation (#2947) |  |  |
| 15 | Draft a translation and check it (#2947) |  |  |
| 16 | Microdata in the inspector |  |  |

## Test Cases

### 1. Window layout + selection semantics

Verify the inventory above. Specifically: select the About page → center pane stays on Preview showing `/about`, inspector shows its metadata; select a component `.astro` file → center pane switches to Editor.

### 2. Edit page metadata via inspector

Select the About page; in the inspector change the title and a business field; observe the dirty indicator; press **⌘S** (File ▸ Save).

Expected:

- Save button/dot clears; the file under `Source/` reflects the change; the preview updates via Astro HMR without a manual reload.
- Typed-entry saves **commit immediately**: `git log` gains an `anglesite: edit <type> <slug>` commit.
- Navigate away with unsaved inspector edits → the buffer flushes to disk (autosave-on-leave), no data loss.
- **File ▸ Revert to Saved** restores disk state after an unsaved change (with confirmation).

### 3. In-preview block text editing

The block canvas is on by default (#1957): in the Preview pane, hover the homepage headline (blue block outline), click once in its text, type a change, click elsewhere (blur).

Expected:

- The edit applies as an `editText` op: the source file under `Source/` changes; preview keeps the new text after HMR.
- One click puts the caret at the place you clicked, a double click selects a word, and a drag selects text. A click on a picture or a component selects it.
- **↓** on the last line of a text goes to the next text, and **↑** on the first line goes to the one before. **→** and **←** do the same at the end and the start of the text.
- **Return** in a paragraph, heading or list item starts a new one at the caret, and typing goes on with no reload. After a heading comes a paragraph. **⇧Return** adds a line break to the same text. In an empty list item, **Return** ends the list and starts a paragraph after it.
- **⌫** at the start of a heading, a list item or the first paragraph of a quote makes it a plain paragraph. At the start of a paragraph it joins it to the one before; in an empty one, it removes it. **⌘Z** reverts each of these in one step.
- **/** at the start of a line or after a space opens a native list of blocks at the caret. Typing narrows it (`/he` leaves Heading 2 and Heading 3), **↑** and **↓** move in it, **Return** or a click chooses, and **Esc** closes it and keeps the text. The caret stays in the page all the time. A text block or a list appears with no reload; for a component or an image the page loads again and the new block is selected.
- The `/` list, the Insert menu, the toolbar's **+** and the block palette have the same blocks: the text blocks, a table and an image, then each block of the site's `blocks.manifest.json`, with the effects last. With the caret in a text, a block from a menu takes the place of an empty text, or goes after one with words, and after the whole list or table that the caret is in. Without one, it goes after the selected block, or at the end of the page inside its layout. A new Callout, Card, Tab or Accordion has an empty paragraph in it, and Tabs and Card Grid start with two of theirs.
- **Insert ▸ Heading**, **Paragraph**, **Horizontal Rule**, **Preformatted Text**, **Blockquote**, **List ▸ Ordered** and **Unordered**, and **Table** also work in a post, at the caret. **List ▸ Description**, **Video**, **Audio** and **Image Gallery** are gray there, because Markdown doesn't have them. So are **Address** and **Description List** in the **Format** menu.
- **Format ▸ Phrase ▸ Ruby Annotation…** on a page: select 東京, choose **Each Character**, and type とう and きょう with Tab between them. Each reading shows over its character, and the source has one `<ruby>` with two `<rt>`. A click selects the text with its readings. ⌘B, a link, Undo, and Copy and Paste keep all of them. A paragraph whose source has `<rp>` brackets or several readings can be edited, and the brackets stay. One with `<rb>` or `<rtc>` stays read-only.
- The same item in a post: type `昨日、**東京**に行った。`, select 東京 and put a reading on it. The post gets `<ruby>**東京**<rt>とうきょう</rt></ruby>`, the rest of it stays the same, and one Undo takes it off. On the page 東京 is bold, with its reading. With the caret in the `<ruby>`, the item shows the reading, and **Remove** gives back the text. With no text selected, or in code, it beeps. In a `.mdoc` post it is gray.
- **Insert ▸ Sections**, **Figure**, **Line Break**, and **Details & Summary**, **Dialog**, **Progress Bar** and **Meter** in **Advanced** work on a page and are gray in a post. With the caret in a text, **Details & Summary** appears with no reload and its words are selected, so typing takes their place, also with a space in it. **Return** there goes to the paragraph. **Header** and **Footer** are gray outside an article, a section or a sidebar, and a section gets only one of each; its heading goes in the header. **Figure** with a picture selected puts it in a `<figure>` with a caption. **Return** in an empty last paragraph of a section goes on after the section. **Progress Bar** and **Meter** have **Value** and the limits in the Inspector.
- **Insert ▸ Equation…** (**⌥⌘E**) with the caret in a text opens a sheet with the caret in an empty equation. Type `x=` `-b+-` and the rest with the keys, or `\frac{-b\pm\sqrt{b^2-4ac}}{2a}` in the **LaTeX** field: the other fields follow. **Insert** is gray while a place is empty, and **Tab** goes to the next empty place. After **Insert**, the equation is at the caret with no reload, typing goes on after it, and the source has a `<math>` with its LaTeX in an `<annotation>`. `/eq` and **Return** do the same. With no text being edited, the equation goes in a new paragraph after the selected block. An arrow key at an equation selects it, and the next one goes past it. A double click, or **Return** with it selected, opens it again, and **⌘Z** takes the change back in one step. In the sheet, **⌘Z** takes back one key, **⌘V** pastes LaTeX or MathML, and **Esc** changes nothing on the page. An equation that the editor can't change in full, such as one with `<menclose>`, keeps that part with a dashed line around it.
- **Insert ▸ Drawing…** opens a sheet with an empty drawing. Draw a rectangle, a line, an arrow, and a line by hand, and add a text: its field has the caret. Each part moves with the pointer and the arrow keys, its handles change its size, and **Shift** keeps a square or a straight line. **Insert** is gray until there is a **Description** or **Only decoration** is on. After **Insert**, the drawing is on the page with no reload, `public/images` has one new SVG file, and **⌘Z** takes the block back. A double click, **Return** with the block selected, or **Edit Drawing…** in the inspector opens it again. **Update** changes the page in one step, and **⌘Z** brings the old drawing back. In the sheet, **⌘Z** takes back one change, and **Esc** ends the tool, then the selection, and then asks before it loses work. The sun and moon buttons show the colors of light and dark mode, as on the page. **Tab** goes through the parts and then to the next control, and VoiceOver says each part and its place, such as “Rectangle, 1 of 3”. Close Anglesite and open it again: **Edit Drawing…** still opens the same drawing. In a post, **Insert ▸ Drawing…** is gray.
- **Arrange** works in the Drawing sheet, and is gray when no drawing is open. With three parts selected, **Align Objects** puts them in a row and **Distribute Objects** makes the spaces equal; one part alone goes to the edge or the middle of the drawing. **Send to Back** and **Bring to Front** keep the order of the parts that move together. **Flip Horizontally** turns an arrow over, and is gray for a text. After **Lock** (**⌘L**), the part has no handles, and no key or field changes it until **Unlock** (**⌥⌘L**), also after **Update** and **Edit Drawing…**. **Group** (**⌥⌘G**) makes one part, and **Ungroup** (**⌥⇧⌘G**) takes it apart. Each command is one step for **⌘Z** in the sheet.
- **Publish Site** makes a PNG copy of each drawing in `public/images`, such as `stand.svg.png`, with the site’s light colors, and commits it. The next publish makes no new copies. After a change of the theme’s main color, it makes them again. A page whose only large picture is a drawing has the copy as its `og:image`, and the drawing of a post is a PNG picture in the feed. A copy goes with its drawing. The list of images shows only the SVG file.
- The same item in a post: type `So ` and press **⌥⌘E**, make x₁² and choose **Insert**. The post gets one line of MathML at the caret, with each `_`, `*` and `\` in it as a character reference, and the rest of the post stays the same. One **⌘Z** takes it out. `/eq` and **Return** do the same, and **Esc** in the sheet takes `/eq` out. With the caret in the MathML, the item opens that equation again. In an empty line, the equation goes in a paragraph of its own. In code and in the fields at the top of the file, the item beeps. In a `.mdoc` post it is gray. On the page the equation looks as in the sheet. The summary in the feed, a new post on a Fediverse server and a post on another network have it once, as `$x_1^2$`. The search page finds the page, and shows the equation as it looks, `x12`, without its LaTeX.
- Copy a paragraph with a formula from a website that uses KaTeX, and paste it in a page. It has the formula once, as an equation that the sheet can change, and not its letters twice.
- With VoiceOver, each key in the equation says what is before the caret, and the place when it is another one, such as “Top of the fraction”. On the page, VoiceOver reads the equation, or the words in **Description** when there are some.
- After a publish or with **Edit Page** off: the button of a **Dialog** opens it, its **Close** button and **Esc** close it, and **Insert ▸ Sections ▸ Search** opens the search page with the results for the words (only on a built site). With **Edit Page** on, the dialog stands open in the page and a click on its button only selects it.
- In a code block, **Return** adds a line with the same indent, and **Tab** adds two spaces. **Return** on an empty last line goes on in a paragraph after the code, and **⌫** in an empty block makes it a paragraph. The spaces at the start of each line are in the source file. **Tab** with lines selected moves each of them in. A paste goes in as it was copied, and the bar over selected text doesn't open here.
- Markdown works as you type: `## `, `- `, `1. ` and `> ` at the start of a paragraph, `---` alone in one, ` ``` ` for a code block, and `**bold**`, `*italic*` and `` `code` `` in text. What you type next is not in the format. One **⌘Z** gives back the characters that you typed, and they stay characters when you type on.
- Text that is selected with a drag, a double click or the keyboard gets a native bar over it: **Strong**, **Emphasis**, **Code**, **Add Link…** and **Rewrite**. The first four show the formats that the text has. The text stays selected after a click, so two formats go on one after the other. **Rewrite** opens a list (Rewrite, Make Shorter, Friendlier, More Formal, More Confident), then shows the suggestion with **Accept** and **Discard**. The caret and the keyboard stay in the page.
- A click on the ⠿ handle beside the selected block opens the same menu as a right-click. For a text, **Format** lists Paragraph, Heading 1 to 6, Blockquote, Preformatted Text, Address and the three lists, with a check mark at the current one. What doesn't apply isn't there. A heading that becomes another heading or a paragraph keeps its class and id. A list item can become a paragraph, and **Ordered List** or **Unordered List** changes the kind of its whole list. An item of a list in a list can only do the second. A term of a **Description List** and its descriptions become paragraphs together. Text in a quote has its check mark at Blockquote. Paragraph takes it out, and so does Blockquote again; a list ends in the same way. A drag of the handle still moves the block, and a right-click on it opens the same menu. The **Format** menu has the same names, with the same check mark: **Paragraph** (**⇧⌘B**), **Heading** (**⌥⌘1** to **⌥⌘6**), **Blockquote** (**⌘'**), **Preformatted Text** (**⇧⌘M**), **Address**, **Unordered List** (**⇧⌘7**), **Ordered List** (**⇧⌘9**) and **Description List**. There, what doesn't apply is gray. The items in **Format ▸ Font** and **Format ▸ Phrase** put their element on the selected text, and take it off again: `H2O` with the 2 selected and **Subscript** (**⌃⌘−**) is `H<sub>2</sub>O` in the source. They have a check mark when all of the selected text has that format. **Superscript** on a subscript takes its place. **Keywords** takes the place of **Strong** and **Alternate Voice** that of **Emphasis**, and the reverse. **Date or Time…** opens a small window over the selected text, with the date that the words say or today; the source gets `<time datetime="…">`. **Ruby Annotation…** asks for the reading of the selected characters and shows it over them: a click on them selects them with their reading, and the same item changes or removes it. In **Text ▸ Writing Direction**, **Isolate from the Text Around It**, **Force Left to Right** and **Force Right to Left** put `<bdi>` and `<bdo dir>` on the text. **Insert ▸ Line Break Opportunity** puts in `<wbr>`. In a post, only **Strong**, **Emphasis**, **Strikethrough** and **Code** aren't gray.
- **⌘Z** (Edit ▸ Undo) reverts the edit through the block editor's own inverse op — file and preview both revert; **⇧⌘Z** re-applies it.
- **Site ▸ Edit Page** turns the canvas off (a plain preview, no outline, no editing) and stays off across navigations until turned back on.
- **Format ▸ Text ▸ Align Center** (**⌘|**) centers the selected text with no reload, and the source gets `class="text-center"`. **Align Left** takes the class away where the text is on the left without it. The check mark follows the selected text. **Justify** shows straight sides in a wide window and normal lines in a narrow one. **Writing Direction ▸ Right to Left** puts `dir="rtl"` on the text, and its check mark for the alignment goes to **Align Right**. On a site from before this version, the first such change adds the rules at the end of `src/styles/global.css`. After a change of the theme, the text is still centered. One **⌘Z** takes each change back.
- **Format ▸ Font ▸ Copy Style** (**⌥⌘C**) with the caret in a bold, centered text and **Paste Style** (**⌥⌘V**) in another one make that text bold and centered. On a selected word, Paste Style changes only the word, and the alignment stays. A link stays a link. **Paste Style** is gray until a style is copied, also in another window. In a post, both work with **Strong**, **Emphasis** and **Strikethrough**, and the items in **Format ▸ Text** are gray. Both are gray in a code block.

### 4. Image drop with auto alt text

Drag an image file from Finder onto an `<img>` in the preview.

Expected: every picture rings as a drop target with a hint at the top; dropping on one swaps it optimistically, then to the server-returned asset (new `src`/`srcset`); the image file lands under `Source/`; with Apple Intelligence available and the General setting ON, alt text is generated. Failure/timeout (~30 s) reverts with a toast rather than leaving a broken image. Dropping *away* from any picture inserts the image as a new block at the nearest insertion point instead.

### 5. Save conflict: Keep My Changes / Reload

With a dirty inspector or file-editor buffer, edit the same file externally (e.g. `echo` an extra line via Terminal), then refocus the app window.

Expected: the "`<file>` changed on disk" alert with **Keep My Changes** / **Reload from Disk**; each button does what it says; dismissing the dialog must not silently pick a side. Navigating away with a conflicted buffer surfaces the conflict instead of clobbering.

### 6. New Page / New Post / New Component

- **File ▸ New ▸ Page…** (⌘N): sheet with Title, auto-slugged editable route, template picker → creates `src/pages/<route>/index.astro`, commits `anglesite: add page …`, appears in the navigator, and selecting it previews the route once Astro rebuilds. Creating over an existing route is refused.
- **File ▸ New ▸ Post…**: Title → markdown file in the posts collection, commits `anglesite: add posts …`; `/blog/` now lists it (empty state gone). The post is a draft: its row's context menu has **Publish Post**, which clears the draft badge and commits `anglesite: publish blog …`; **Move to Drafts** puts it back.
- **File ▸ New ▸ Component…**: Name → PascalCase `src/components/<Name>.astro`, committed.

### 7. Rename (inline)

Context-menu **Rename** (or Return) on a page row → inline text field; Return/Tab/click-away commits, **Esc cancels**. Title rewrites in place; navigator and preview stay consistent.

### 8. Duplicate (⌘D)

Context menu or Edit ▸ Duplicate on a page → "<title> Copy" with a `-copy` slug appears, committed as `anglesite: duplicate …`.

### 9. Delete (⌘⌫) with undo + redirect offer

Delete the duplicate from case 8.

Expected: confirmation dialog → row and file removed, committed `anglesite: delete …` → post-delete **Undo** alert restores it (commit `anglesite: restore …`) → delete again and this time check the **"Add Redirect?"** offer for the freed route. At no point may a file disappear without a commit recording it.

### 10. Component Editor: styles write round-trip (#491 + slice 2)

Open a component `.astro`; verify **Design/Source** toggle, outline → canvas → inspector selection sync, and props knobs. In the **Style** tab, click an element in the canvas. Open **Color** and change the color with the color well: the canvas follows while you drag. Under **Find a property**, find `letter-spacing` and set it. Type `12 apples` as the width with **Edit as CSS**: the tab refuses it. Choose **When ▸ In dark mode** and set a color: the page shows it only with the preview in dark mode. Under **All Rules**, add a rule.

Expected: each write lands in the component's scoped `<style>` in `Source/` and the canvas reflects it; edits carry `baseVersion` — editing the file externally mid-session produces the "changed outside Anglesite" banner + auto-reload, not a silent overwrite. An unparseable component degrades to Source with a diagnostic banner.

### 10b. Style one element on a page

Do this with **Show Developer Tools** off, on a site with a theme. Open a page, turn on **Site ▸ Edit Page**, select a heading and open the **Style** tab. Set the text color and the text size. Set a color for **When ▸ In dark mode**, and look at the page with the preview in dark mode. Press ⌘Z until all changes are gone. Then select a block of the site, such as a contact form.

Expected: only the selected heading changes, also where the theme sets the same property. The rule is in the page's own `<style>`, for a class that starts with `ang-`. Each change is one ⌘Z step with the name **Change Style**. No line in the tab shows a selector or a file name. The block of the site shows **No style of its own**.

### 11. Dev-server controls

**Site ▸ Stop Dev Server** → preview parks at "Dev server stopped" with a Start button; **Start** recovers; **Restart** (⌥⌘R) cycles cleanly. Rapid re-clicks must not double-dispatch. After a forced failure, the failed pane's **Retry** works.

### 12. Git ledger matches the surface rules

Run `git -C …/Source log --oneline` and `git status --porcelain`, plus `git log anglesite/edits --oneline`.

Expected:

- Working-branch history shows the per-op commits from cases 2, 6–9 (`anglesite: add/edit/delete/duplicate/restore …`) on top of the initial commit.
- Block-canvas changes (cases 3–4) and plain file-editor saves appear as **uncommitted working-tree changes** on the branch, and as commits on the hidden `anglesite/edits` branch.
- Nothing under `Config/` is tracked.
- (Out of the minimal loop: **Backup** requires an `origin` remote and refuses on `main`, so a fresh local-only site can't run it — do not treat that refusal as a failure. Remote backup under sandbox is #654/#655.)

### 13. (Device-gated) Chat edit + unavailable copy

With Apple Intelligence available: toolbar **Chat** (⌃⌘K), ask for a small copy edit → same `.edit` row + Undo + ⌘Z semantics as case 3. Without it: the assistant surfaces "Apple Intelligence isn't available…" with the System Settings pointer. This case is optional for the run's PASS.

### 14. Connect a page to its translation (#2947)

Make a page "Acerca de" at `/es/acerca-de` (⌘N). Select **About**, then choose **Page ▸ Add Translation…**, select "Acerca de" and click **Connect**.

Expected:

- The sheet suggests Spanish for "Acerca de", from its address. With both languages the same, **Connect** is off and the sheet says why.
- The inspector's **Translations** section has a Spanish row on About and an English row on "Acerca de". In the preview, both pages have a row with **English** and **Español** under the header.
- One commit, `anglesite: connect translations`, holds `src/data/translations.json`. On a site from before this version it also holds `src/layouts/BaseLayout.astro`.
- ⌘Z takes both rows and both links away, and ⇧⌘Z puts them back.
- Delete "Acerca de": its link goes from About, and the inspector says that the page is no longer in the site. The **×** beside it takes the row away.
- With the Y2K Futurism theme and a wide window, the links are above the page, beside the menu, and the menu's column is as high as the page. Old Web and Silicon Dreams have the same page plan.
- After a publish, view the source of the About page and of `/sitemap.xml`: each has an `hreflang` link for `en`, `es` and `x-default`.

### 15. Draft a translation and check it (#2947)

Needs a Mac that can translate (System Settings ▸ General ▸ Language & Region ▸ Translation Languages). Give **About** a paragraph with a link, a bold word and a price. Then choose **Page ▸ Draft a Translation…**, choose French and click **Make Draft**.

Expected:

- The list of languages has no English, and no Spanish while case 14's page is connected. If macOS asks to download French, **Cancel** there brings the sheet back with no error, and **Make Draft** works again.
- Each text is beside its original. In the paragraph, the link and the bold word have marks such as `⟦1 …⟧`, around the right French words.
- Change the price: a warning says that the numbers aren't the same. Delete a mark: the text has a warning, and **Add Page** stays off.
- **Add Page** is also off until **I read the whole translation and checked it** is on.
- A post with tags has a notice that names them, because they stay as they are.
- **Check Later**, then quit Anglesite and open the site again: the inspector has a French row with **Check…**, which has the corrections. Until now `git status` in `Source/` shows nothing, a publish has no `/fr/about/`, and only `Config/translation-drafts.json` has the text.
- **Add Page** selects the new page, and the preview shows it with its layout, picture and links. One commit has the page and `src/data/translations.json`. ⌘Z takes both away.
- With a post: **Add Draft Post** makes a draft. It's in the preview, and after a publish it isn't on the site, in `/blog/`, in `/blog/rss.xml` or in `/sitemap.xml`, and no follower gets it. **Publish Post** makes it public.
- With Arabic, the fields go from right to left, and so does the new page.

### 16. Microdata in the inspector

On the About page, turn on **Edit Page** and select a section, or a group, that has a heading and a paragraph in it. Open **Metadata** in the inspector.

Expected:

- In **Microdata**, choose **Item ▸ Local Business**. In the page's file, the element has `itemscope=""` and `itemtype="https://schema.org/LocalBusiness"`, and nothing else changed.
- Select the heading and choose **Property ▸ Name**. **Part of** says Local Business, and a click on it selects the section. **Value** is the words of the heading. The section's **Properties** then says Name.
- ⌘Z takes the name away, and the next ⌘Z takes the type and the item away together. ⇧⌘Z puts them back.
- On a paragraph with the words "next Friday", in an item of the type Event, choose **Property ▸ Start Date**: a note says that search engines can't read the date.
- **Item ▸ Other Type…** with "bike store" gives `https://schema.org/BikeStore`, and the properties are those of a business.
- In the file, change the type to `itemtype={type}` and add `const type = "https://schema.org/Person";` to the code at the top. **Item** is then dimmed, and a note says why.
- A block of the site, such as the contact form, says that microdata can't be added to it here.
- Fill in the business details in Website Settings, and open the page that shows them. Select the section around a heading with the name of the business, and choose **Item ▸ Local Business**. Give the heading the property **Name**. With the same name, a note on the section says that it doesn't need microdata. With another name, a note on the section and on the heading gives the name in Website Settings.
- VoiceOver reads each row with its name and its value.

## Exit state for Part 4

"QA Bakery" previewing with several commits of real content history and a clean-enough working tree (commit or revert stray overlay edits if you want a tidy pre-publish state — the app itself does not require it).
