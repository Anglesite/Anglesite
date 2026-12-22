import test from "node:test";
import assert from "node:assert/strict";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import ts from "typescript";

const scriptsDir = dirname(fileURLToPath(import.meta.url));
const templateRoot = dirname(scriptsDir);

/**
 * Packages an app-owned script imports that an existing site may not have installed yet: the
 * scripts sync in with the app, the packages only with the owner's yes to the dependency-sync
 * offer. Add a package here when an app-owned script starts importing one that is new to the
 * template, and give it a `declare module` in `scripts/` (see `polytypo.d.ts`).
 */
const NOT_YET_INSTALLED = new Set(["polytypo", "polytypo/text", "polytypo/markdown", "remark-polytypo"]);

/**
 * The app-owned files that import them or sit beside them, and the declarations that cover them.
 * `src/lib/typeset-text.ts` (#2605) must also *run* without them: it loads polytypo only while
 * the build runs (its own test covers that).
 */
const FILES = [
  ...[
    "typography.ts",
    "typography-settings.ts",
    "typeset-portable-text.ts",
    "polytypo-text-fallback.ts",
    "remark-typography.ts",
    "typography-check.ts",
    "typography-source-gate.ts",
    "polytypo.d.ts",
  ].map((name) => join(scriptsDir, name)),
  join(templateRoot, "src", "lib", "typeset-text.ts"),
  join(templateRoot, "src", "lib", "typeset-text.test.ts"),
];

test("the typography scripts type-check on a site that has not installed polytypo yet (#2557)", () => {
  // The template's own compiler options, so this matches what `astro check` sees.
  const configPath = join(templateRoot, "tsconfig.json");
  const read = ts.readConfigFile(configPath, ts.sys.readFile);
  assert.equal(read.error, undefined);
  const parsed = ts.parseJsonConfigFileContent(read.config, ts.sys, templateRoot, { noEmit: true }, configPath);

  const host = ts.createCompilerHost(parsed.options);
  host.resolveModuleNameLiterals = (literals, containingFile, redirectedReference, options) =>
    literals.map((literal) =>
      NOT_YET_INSTALLED.has(literal.text)
        ? { resolvedModule: undefined }
        : ts.resolveModuleName(literal.text, containingFile, options, host, undefined, redirectedReference),
    );

  const program = ts.createProgram({ rootNames: FILES, options: parsed.options, host });
  const diagnostics = ts.getPreEmitDiagnostics(program).filter((d) => d.file && FILES.includes(d.file.fileName));
  const messages = diagnostics.map((d) => {
    const { line } = d.file!.getLineAndCharacterOfPosition(d.start ?? 0);
    return `${d.file!.fileName}:${line + 1} ${ts.flattenDiagnosticMessageText(d.messageText, "\n")}`;
  });
  assert.deepEqual(messages, []);
});
