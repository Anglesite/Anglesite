import { validateDist } from "./markup-validate.ts";
import { publicDirectoryFor } from "./build-output.ts";

// With no argument, the last build's public directory (`build-output.ts`). An EmDash site's
// package.json passes `dist/client`, which adapter 15 no longer writes; that means the same thing.
const distDir = publicDirectoryFor(process.argv[2], process.cwd());
const problems = validateDist(distDir);

if (problems.length > 0) {
  console.error(`✗ HTML markup validation failed (${problems.length} problem(s)):`);
  for (const p of problems) console.error(`  - ${p}`);
  process.exit(1);
}
console.log("✓ HTML markup validation passed");
