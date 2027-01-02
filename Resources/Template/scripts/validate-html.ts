import { validateDist } from "./markup-validate.ts";
import { publicDirectoryFor } from "./build-output.ts";

// With no argument, the last build's public directory (`build-output.ts`).
const distDir = publicDirectoryFor(process.argv[2], process.cwd());
const problems = validateDist(distDir);

if (problems.length > 0) {
  console.error(`✗ HTML markup validation failed (${problems.length} problem(s)):`);
  for (const p of problems) console.error(`  - ${p}`);
  process.exit(1);
}
console.log("✓ HTML markup validation passed");
