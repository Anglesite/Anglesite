# Style tab from the CSS standard: design

**Date:** 2026-12-31
**Status:** current
**Issue:** #3024
**Related:** [Component editor](2026-07-05-component-editor-design.md) §4.3 (this replaces its Styles panel),
[theme style files](2026-12-27-theme-style-files-design.md) §3,
[product direction](../../specs/2026-09-08-product-direction-review-decisions.md) D1

The owner asked that the style editor comes from [the CSS standard](https://www.w3.org/Style/CSS/specs.en.html),
and agreed to this design and its preview on 2026-12-31.

## 1. Today

- The Style tab shows an editor only for a component, and only with developer tools on.
- It is a list of text fields. Ten color properties have a control, for a hex value only.
- The edit server lost the conditions of a rule (`@supports`, `@container`, `@layer`, nesting) and `!important`.

## 2. Each part comes from CSS

| In CSS | In the tab |
|---|---|
| Module | A section, with the module's name and a plain line after it |
| Cascade | A line below each control says where the value comes from. It opens into all the values that compete, and why each one loses |
| Inheritance, initial value | "Inherited from …", "Browser default" |
| Selector | The Change menu: this element, all elements of its class, or a variation |
| Conditional rule | The When menu |
| Custom property | First in each menu, with the names of Design Settings |
| Shorthand | One row that opens into its longhands |
| Grammar | The control and its menu. Each row can also be a text field for the full grammar |

The value selects the control: a menu for a keyword, a number and a unit menu for a length, a color menu and a color
well for a color, and a text field for a function. In the templates, two thirds of the values need one control only.

The unit menus have no points or other print units. They have `px` only for borders and outlines. All other lengths are in
`rem` or another [relative unit](https://www.w3.org/TR/css-values-4/#relative-lengths), so that they follow the text size
that a visitor sets. An owner can still type each unit, such as `px` in a shadow.

## 3. Which properties

The list is data, and `JS/css-properties` makes it (`Resources/CSSProperties/properties.json`, `CSSPropertyCatalog`):

- **Definitions:** the W3C's [webref](https://github.com/w3c/webref) (MIT): grammar, initial value, inheritance,
  longhands and the module. css-tree with MDN's data was the other choice. It has no modules, and it keeps old names
  of browsers.
- **Level:** `standard` is in all current browsers, and either in the
  [CSS Snapshot](https://www.w3.org/TR/css-2026/) or widely available in
  [Baseline](https://github.com/web-platform-dx/web-features). The Snapshot alone is too strict: `gap` and
  `aspect-ratio` are in newer drafts. It is also too wide: no browser has `voice-family`, and `clip` is deprecated.
  `new` is in all current browsers since a short time, and has a mark. `draft` is the rest, and shows only when the
  site has it. So `resize` and `widows` are drafts until all browsers have them.
- **Controls:** `singleValues` reads from the grammar which keywords and kinds of values are complete alone. No
  property has a control that a person chose for it.
- The grammar can be newer than WebKit. So the app asks `CSS.supports()` before it offers or writes a value.

## 4. Groups: CUBE CSS in cascade layers

The layers are, from weak to strong: `base`, `composition`, `utility`, `block`, `exception`, `theme`. The four in the
middle are the parts of [CUBE CSS](https://piccalil.li/blog/build-a-dashboard-with-cube-css/). The rules that the Style tab writes on a page are in no layer, so they win.
The editor reads a rule's group from its layer. It never guesses from a class name.

- **New sites only.** A site that exists keeps its CSS files. There, the tab writes the owner's form that the theme
  design has (`:root:root:root body …`), and only when a theme rule would win.
- **Themes don't change.** The app puts a theme in the `theme` layer when it copies it into a site that has layers.

## 5. Design tokens

The CSS variables stay the source, and `DESIGN.md` stays as it is. A file in the
[Design Tokens format 2025.10](https://www.designtokens.org/tr/2025.10/) is for exchange only: Export Tokens… and
Import Tokens… in Design Settings. Light and dark are two contexts of a `.resolver.json`. The format has `px` and `rem`
only, so the export keeps a `clamp()` as extra data and says so.

## 6. Who sees it

All owners get the sections, for an element on a page. Selectors, all rules of a component and computed values stay
behind "Show developer tools" (D1). Design Settings keeps its job: the values for the whole site.

## 7. Order of work

1. The property data. 2. The edit server (anglesite-skills). 3. The canvas reports the rules that match, and checks
values. 4. The tab for components. 5. Cascade lines and the When menu. 6. The tab for pages. 7. Layers for new sites.
8. Export Tokens…. 9. Import Tokens….
