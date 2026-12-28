// Theme DATA lives in themes.json — the single shared source of truth. The app's
// AnglesiteCore/ThemeCatalog decodes the same file, so edits there flow to both sides.
// This module just re-exposes it with the historical typed `THEMES` record shape.
import themesData from "./themes.json";

export interface ThemeCredit {
  name: string;
  url: string;
  license: string;
}

export type ThemeCategory = "business" | "personal" | "blog" | "portfolio" | "organization";

/** A font that a theme brings. A site that takes the theme later gets the file and its
 * `@font-face` rule (`Theme.WebFont` in AnglesiteCore); a new site has both already. */
export interface ThemeFont {
  family: string;
  weight: string;
  /** Template-root-relative path to the WOFF2 file. */
  file: string;
  /** Template-root-relative path to the license text, which stays beside the font. */
  license: string;
}

export interface Theme {
  displayName: string;
  description: string;
  bestFor: string[];
  vars: Record<string, string>;
  /** The font behind a `font-` var, when it isn't one that each computer has. */
  font?: ThemeFont;
  /** Chooser category; absent = Blank (base chassis). Pack entries must set one. */
  category?: ThemeCategory;
  /** Pack directory name under packs/; absent = plain CSS-var theme. */
  pack?: string;
  /** Template-root-relative path to the committed thumbnail (pack entries only). */
  thumbnail?: string;
  /** Original-theme attribution (pack entries only). */
  credit?: ThemeCredit;
}

export type ThemeRecord = Theme & { id: string };

/** The catalog in JSON order (order is load-bearing: first entry = fallback default).
 * The cast narrows the JSON import's widened `category: string` to `ThemeCategory` —
 * themes.test.ts enforces the actual value set at runtime. */
export const THEME_RECORDS: ThemeRecord[] = themesData as ThemeRecord[];

export const THEMES: Record<string, Theme> = Object.fromEntries(
  THEME_RECORDS.map(({ id, ...theme }) => [id, theme]),
);
