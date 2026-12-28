// Theme DATA lives in themes.json — the single shared source of truth. The app's
// AnglesiteCore/ThemeCatalog decodes the same file, so edits there flow to both sides.
// This module just re-exposes it with the historical typed `THEMES` record shape.
import themesData from "./themes.json";

export interface ThemeCredit {
  name: string;
  url: string;
  license: string;
}

export type ThemeGroup = "digital" | "clear" | "warm" | "century" | "nineties" | "millennium" | "moods";

export type ThemeCategory = "business" | "personal" | "blog" | "portfolio" | "organization";

/** A font that a theme brings. The site gets the file and its `@font-face` rule from the app
 * (`Theme.WebFont` in AnglesiteCore). */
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
  /** The fonts that the theme uses and that not each computer has. */
  fonts?: ThemeFont[];
  /** Template-root-relative path to the theme's style file, which becomes the site's
   * `src/styles/look.css`. Absent = colors and fonts only. */
  look?: string;
  /** The pictures that the style file uses, template-root-relative and under `public/images/theme/`. */
  images?: string[];
  /** Chooser category; absent = Blank (base chassis). Pack entries must set one. */
  category?: ThemeCategory;
  /** Pack directory name under packs/; absent = plain CSS-var theme. */
  pack?: string;
  /** Template-root-relative path to the committed thumbnail: the theme's page in light mode. */
  thumbnail?: string;
  /** The same page in dark mode; absent = `thumbnail` for both. */
  thumbnailDark?: string;
  /** Where the theme chooser files the theme; absent for a pack. */
  group?: ThemeGroup;
  /** The chooser no longer offers this theme. It stays here for the sites that have it. */
  retired?: boolean;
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
