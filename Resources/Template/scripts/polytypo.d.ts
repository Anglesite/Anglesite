// Declarations for the two typography packages (#2557), typed to the surface `typography.ts`,
// `remark-typography.ts` and `typography-check.ts` use. TypeScript prefers an ambient
// `declare module` over a package's own types, so these are what those scripts are checked
// against even where the packages are installed: keep them in step with polytypo's API when
// bumping it (as `co2.d.ts` does for @tgwf/co2). The scripts' tests run against the real packages.
//
// Why: the scripts are app-owned, so the app syncs them into every existing site, while the
// packages only arrive once the owner accepts the dependency-sync offer. `astro check` (the
// first step of `npm run build`) type-checks every file under `scripts/`, imported or not, so
// without these a site in between would fail its build with TS2307. At run time nothing imports
// them statically on such a site: the pre-deploy check loads `typography-check.ts` with a dynamic
// `import()` and skips it when polytypo is missing (`typography-source-gate.ts`).
// `typography-shim.test.ts` checks the files type-check with the packages hidden.
declare module "polytypo" {
  export type RuleId =
    | "spaces"
    | "ellipsis"
    | "dashes"
    | "ranges"
    | "hyphen"
    | "quotes"
    | "quote-punctuation"
    | "apostrophe"
    | "symbols"
    | "nbsp";
}

declare module "polytypo/text" {
  import type { RuleId } from "polytypo";
  export interface TextOptions {
    locale: string;
    rules?: Partial<Record<RuleId, boolean>>;
    narrowNbsp?: "narrow" | "nbsp";
  }
  export function transform(input: string, options: TextOptions): string;
}

declare module "polytypo/markdown" {
  import type { RuleId } from "polytypo";
  export interface MarkdownOptions {
    locale: string;
    dialect: "commonmark" | "mdx";
    rules?: Partial<Record<RuleId, boolean>>;
    narrowNbsp?: "narrow" | "nbsp";
    frontmatterKeys?: readonly string[];
  }
  /** One change polytypo would make. Offsets are code points into the input, not UTF-16 units. */
  export interface Change {
    readonly ruleId: RuleId;
    readonly start: number;
    readonly end: number;
    readonly before: string;
    readonly after: string;
  }
  export function transform(input: string, options: MarkdownOptions): string;
  export function analyze(input: string, options: MarkdownOptions): Change[];
}

declare module "remark-polytypo" {
  const remarkPolytypo: (this: unknown, options: object) => unknown;
  export default remarkPolytypo;
}
