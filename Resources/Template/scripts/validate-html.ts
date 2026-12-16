import { validateDist } from "./markup-validate.ts";
import { resolveBuildOutput } from "./build-output.ts";

// With no argument, the last build's public directory (`build-output.ts`). An EmDash site's
// package.json passes `dist/client`, which adapter 15 no longer writes; that means the same thing.
const output = resolveBuildOutput(process.cwd());
const argument = process.argv[2];
const distDir =
  argument === undefined || (argument === "dist/client" && output.layout === "build-output-v1") ? output.publicDir : argument;
const problems = validateDist(distDir);

if (problems.length > 0) {
  console.error(`✗ HTML markup validation failed (${problems.length} problem(s)):`);
  for (const p of problems) console.error(`  - ${p}`);
  process.exit(1);
}
console.log("✓ HTML markup validation passed");
