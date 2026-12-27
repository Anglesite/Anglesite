import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  analyzeTypography,
  checkTypography,
  fixTypography,
  frontmatterFields,
  NOT_UTF8,
  typographyIssue,
  typographySourceFiles,
} from "./typography-check";
import { checkTypographySource, typographySourceCheckEnabled } from "./typography-source-gate";

/** A throwaway site with `files` (site-relative path → text) and an optional `anglesite.json`. */
function site(files: Record<string, string>, anglesite?: object): string {
  const root = mkdtempSync(join(tmpdir(), "typography-check-"));
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), text);
  }
  if (anglesite !== undefined) writeFileSync(join(root, "anglesite.json"), JSON.stringify(anglesite));
  writeFileSync(join(root, ".site-config"), "LANG=en\n");
  return root;
}

const POST = '---\ntitle: "A post"\n---\n\nShe said "hello" and left...\n';

test("finds straight quotes and an ellipsis, with the first one's place", () => {
  const report = analyzeTypography(POST, "src/content/blog/a.md", { siteLang: "en", config: undefined });
  assert.ok(report);
  assert.equal(report.file, "src/content/blog/a.md");
  assert.ok(report.changes >= 3, `changes: ${report.changes}`);
  assert.equal(report.location.line, 5);
  assert.equal(report.location.column, 10);
  assert.equal(report.location.excerpt, '" → “');
});

test("leaves code, links, raw HTML and the frontmatter alone", () => {
  const text = [
    "---",
    'title: "Straight quotes in the title"',
    "---",
    "",
    'Use `"quotes"` in code, [a link](https://example.com/"x"), and <span title="y">HTML</span>.',
    "",
    "```js",
    'const s = "string";',
    "```",
    "",
  ].join("\n");
  assert.equal(analyzeTypography(text, "src/content/blog/a.md", { siteLang: "en", config: undefined }), null);
});

test("with blank lines above the first ---, the fields stay as they are too", () => {
  const text = "\uFEFF\n \n" + POST;
  const report = analyzeTypography(text, "src/content/blog/a.md", { siteLang: "en", config: undefined });
  assert.equal(report?.location.line, 7);
  assert.equal(report?.location.column, 10);
  assert.equal(report?.changes, analyzeTypography(POST, "src/content/blog/a.md", { siteLang: "en", config: undefined })?.changes);
  const root = site({ "src/content/blog/a.md": text });
  try {
    const [result] = fixTypography(["src/content/blog/a.md"], { root, print: true });
    assert.equal(result.content, '\uFEFF\n \n---\ntitle: "A post"\n---\n\nShe said “hello” and left…\n');
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("an entry that opts out, a language polytypo doesn't know, or a site with typography off gets nothing", () => {
  const optedOut = '---\ntypography: false\n---\n\nShe said "hello".\n';
  const japanese = '---\nlang: ja\n---\n\nShe said "hello".\n';
  const plain = 'She said "hello".\n';
  const en = { siteLang: "en", config: undefined };
  assert.equal(analyzeTypography(optedOut, "src/pages/a.md", en), null);
  assert.equal(analyzeTypography(japanese, "src/content/blog/a.md", en), null);
  assert.equal(analyzeTypography(plain, "src/content/blog/a.md", { siteLang: "ja", config: undefined }), null);
  assert.equal(analyzeTypography(plain, "src/content/blog/a.md", { siteLang: "en", config: false }), null);
  assert.equal(analyzeTypography(plain, "src/content/blog/a.md", { siteLang: "en", config: { enabled: false } }), null);
  assert.ok(analyzeTypography(plain, "src/content/blog/a.md", en));
});

test("an entry's own language picks its rules", () => {
  const french = '---\nlang: "fr"\n---\n\nIl a dit "bonjour".\n';
  const report = analyzeTypography(french, "src/content/blog/a.md", { siteLang: "en", config: undefined });
  assert.ok(report);
  assert.match(report.location.excerpt, /«/);
});

test("reads lang and typography from the frontmatter only", () => {
  assert.deepEqual(frontmatterFields("---\nlang: fr # French\ntypography: False\n---\nlang: de\n"), {
    lang: "fr",
    typography: false,
  });
  assert.deepEqual(frontmatterFields("---\nlang: 'de-CH'\ntypography: \"false\"\n---\n"), { lang: "de-CH", typography: "false" });
  assert.deepEqual(frontmatterFields("No frontmatter.\nlang: fr\n"), {});
  assert.deepEqual(frontmatterFields("---\r\nlang: es\r\n---\r\nText"), { lang: "es" });
  assert.deepEqual(frontmatterFields("\uFEFF\n \t\n--- \nlang: es\n---\nText"), { lang: "es" });
  assert.deepEqual(frontmatterFields("---\n---\nText\nlang: fr\n\n---\nmore\n"), {});
  assert.deepEqual(frontmatterFields("Text\n---\nlang: fr\n---\n"), {});
});

test("checks the Markdown under src/content and src/pages, in a stable order", () => {
  const root = site({
    "src/content/blog/b.md": 'A "quote".\n',
    "src/content/blog/a.mdx": 'An "mdx" quote.\n',
    "src/content/notes/n.json": '{"text": "a \\"quote\\""}',
    "src/pages/about.md": 'About "me".\n',
    "src/pages/index.astro": '<p>"not Markdown"</p>\n',
    "src/components/c.md": 'Not "typeset".\n',
  });
  try {
    assert.deepEqual(typographySourceFiles(root), ["src/content/blog/a.mdx", "src/content/blog/b.md", "src/pages/about.md"]);
    const reports = checkTypography({ root });
    assert.deepEqual(reports.map((r) => r.file), ["src/content/blog/a.mdx", "src/content/blog/b.md", "src/pages/about.md"]);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("a file polytypo can't read is skipped with a warning", () => {
  const root = site({ "src/content/blog/bad.mdx": "<div>\n\nUnclosed {\n" , "src/content/blog/ok.md": 'A "quote".\n' });
  try {
    const warnings: string[] = [];
    const reports = checkTypography({ root }, (m) => warnings.push(m));
    assert.deepEqual(reports.map((r) => r.file), ["src/content/blog/ok.md"]);
    assert.equal(warnings.length, 1);
    assert.match(warnings[0], /Skipped src\/content\/blog\/bad\.mdx/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("the finding is a warning the app can offer to fix", () => {
  const report = analyzeTypography(POST, "src/content/blog/a.md", { siteLang: "en", config: undefined })!;
  const issue = typographyIssue(report);
  assert.equal(issue.severity, "warning");
  assert.equal(issue.category, "typography-source");
  assert.equal(issue.fix, "typeset-source");
  assert.equal(issue.file, "src/content/blog/a.md");
  assert.deepEqual(issue.location, report.location);
  assert.match(issue.message, /^src\/content\/blog\/a\.md has \d+ punctuation marks the build fixes/);
  assert.match(issue.remediation ?? "", /npm run typography:fix -- src\/content\/blog\/a\.md/);
});

test("--fix rewrites only the named file, and a second run changes nothing", () => {
  const root = site({ "src/content/blog/a.md": POST, "src/content/blog/b.md": POST });
  try {
    const [first] = fixTypography(["src/content/blog/a.md"], { root });
    assert.equal(first.error, undefined);
    assert.ok((first.changes ?? 0) >= 3);
    const fixed = readFileSync(join(root, "src/content/blog/a.md"), "utf-8");
    assert.match(fixed, /She said “hello” and left…/);
    assert.match(fixed, /title: "A post"/, "the frontmatter is left as written");
    assert.equal(readFileSync(join(root, "src/content/blog/b.md"), "utf-8"), POST, "an unnamed file is untouched");

    const [second] = fixTypography(["./src/content/blog/a.md"], { root });
    assert.equal(second.changes, 0);
    assert.equal(readFileSync(join(root, "src/content/blog/a.md"), "utf-8"), fixed);
    assert.deepEqual(checkTypography({ root }).map((r) => r.file), ["src/content/blog/b.md"]);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("--print returns the new text and the input's hash, and leaves the file alone", () => {
  const root = site({ "src/content/blog/a.md": POST });
  try {
    const [result] = fixTypography(["src/content/blog/a.md"], { root, print: true });
    assert.equal(result.inputSha256, createHash("sha256").update(POST, "utf8").digest("hex"));
    assert.match(result.content ?? "", /“hello”/);
    assert.equal(readFileSync(join(root, "src/content/blog/a.md"), "utf-8"), POST);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("--fix refuses a file that isn't UTF-8 text, hashing its bytes, and never writes U+FFFD", () => {
  // Latin-1 "café" (0xE9 alone is not UTF-8) next to plain quotes polytypo would change.
  const bytes = Buffer.concat([Buffer.from('---\ntitle: x\n---\n\nShe said "caf', "utf8"), Buffer.from([0xe9]), Buffer.from('".\n', "utf8")]);
  const root = site({});
  const file = join(root, "src/content/blog/latin1.md");
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, bytes);
  try {
    for (const print of [true, false]) {
      const [result] = fixTypography(["src/content/blog/latin1.md"], { root, print });
      assert.equal(result.errorCode, NOT_UTF8);
      assert.ok(result.error);
      assert.equal(result.content, undefined);
      assert.equal(result.inputSha256, createHash("sha256").update(bytes).digest("hex"));
      assert.ok(readFileSync(file).equals(bytes), "the file is left byte for byte");
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("--print hashes the raw bytes, so a byte-order mark is part of the hash", () => {
  const bytes = Buffer.concat([Buffer.from([0xef, 0xbb, 0xbf]), Buffer.from(POST, "utf8")]);
  const root = site({});
  const file = join(root, "src/content/blog/bom.md");
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, bytes);
  try {
    const [result] = fixTypography(["src/content/blog/bom.md"], { root, print: true });
    assert.equal(result.error, undefined);
    assert.equal(result.inputSha256, createHash("sha256").update(bytes).digest("hex"));
    assert.ok((result.content ?? "").startsWith("\uFEFF"), "the mark is kept");
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("--fix refuses anything but a Markdown file inside src/", () => {
  const root = site({ "src/content/blog/a.md": POST, "README.md": POST, "src/lib/x.ts": "" });
  const outside = mkdtempSync(join(tmpdir(), "typography-outside-"));
  writeFileSync(join(outside, "o.md"), POST);
  symlinkSync(join(outside, "o.md"), join(root, "src/content/blog/link.md"));
  try {
    const results = fixTypography(
      ["README.md", "src/../README.md", "/etc/hosts.md", "src/lib/x.ts", "src/content/blog/missing.md", "src/content/blog/link.md"],
      { root },
    );
    for (const result of results) assert.ok(result.error, `${result.file} should be refused`);
    assert.equal(readFileSync(join(root, "README.md"), "utf-8"), POST);
    assert.equal(readFileSync(join(outside, "o.md"), "utf-8"), POST);
  } finally {
    rmSync(root, { recursive: true, force: true });
    rmSync(outside, { recursive: true, force: true });
  }
});

test("--fix leaves an opted-out entry as written", () => {
  const optedOut = '---\ntypography: false\n---\n\nShe said "hello".\n';
  const root = site({ "src/pages/a.md": optedOut });
  try {
    const [result] = fixTypography(["src/pages/a.md"], { root });
    assert.equal(result.changes, 0);
    assert.equal(readFileSync(join(root, "src/pages/a.md"), "utf-8"), optedOut);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("the pre-deploy check looks only when anglesite.json opts in", async () => {
  assert.equal(typographySourceCheckEnabled(undefined), false);
  assert.equal(typographySourceCheckEnabled(true), false);
  assert.equal(typographySourceCheckEnabled({}), false);
  assert.equal(typographySourceCheckEnabled({ sourceCheck: true }), true);
  assert.equal(typographySourceCheckEnabled({ enabled: false, sourceCheck: true }), false);

  const notOptedIn = site({ "src/content/blog/a.md": POST }, { version: 1 });
  const optedIn = site({ "src/content/blog/a.md": POST }, { version: 1, typography: { sourceCheck: true } });
  try {
    let loaded = 0;
    const issues = await checkTypographySource(notOptedIn, async () => {
      loaded += 1;
      return import("./typography-check.ts");
    });
    assert.deepEqual(issues, []);
    assert.equal(loaded, 0, "the check isn't even loaded for a site that hasn't opted in");

    const found = await checkTypographySource(optedIn);
    assert.equal(found.length, 1);
    assert.equal(found[0].category, "typography-source");
    assert.equal(found[0].fix, "typeset-source");
    assert.equal(found[0].severity, "warning");
  } finally {
    rmSync(notOptedIn, { recursive: true, force: true });
    rmSync(optedIn, { recursive: true, force: true });
  }
});

test("without polytypo installed, the pre-deploy check reports nothing and doesn't throw", async () => {
  const root = site({ "src/content/blog/a.md": POST }, { version: 1, typography: { sourceCheck: true } });
  try {
    const warnings: string[] = [];
    const missing = Object.assign(new Error("Cannot find package 'polytypo'"), { code: "ERR_MODULE_NOT_FOUND" });
    const issues = await checkTypographySource(root, () => Promise.reject(missing), (m) => warnings.push(m));
    assert.deepEqual(issues, []);
    assert.match(warnings[0], /hasn't installed polytypo yet/);

    const broken = await checkTypographySource(
      root,
      async () => ({
        typographySourceIssues: () => {
          throw new Error("boom");
        },
      }),
      (m) => warnings.push(m),
    );
    assert.deepEqual(broken, []);
    assert.match(warnings[1], /stopped, so it was skipped: boom/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("pre-deploy-check.ts reports the opt-in finding with and without --source, as a warning", () => {
  const root = site({ "src/content/blog/a.md": POST }, { version: 1, typography: { sourceCheck: true } });
  const script = join(dirname(fileURLToPath(import.meta.url)), "pre-deploy-check.ts");
  try {
    for (const args of [["--json", "--source"], ["--json"]]) {
      const run = spawnSync(process.execPath, ["--import", import.meta.resolve("tsx/esm"), script, ...args], {
        cwd: root,
        encoding: "utf-8",
      });
      const report = JSON.parse(run.stdout) as { warnings: Array<{ category: string; file?: string; fix?: string }> };
      const found = report.warnings.filter((w) => w.category === "typography-source");
      assert.deepEqual(
        found.map((w) => [w.file, w.fix]),
        [["src/content/blog/a.md", "typeset-source"]],
        `${args.join(" ")}: ${run.stderr}`,
      );
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
