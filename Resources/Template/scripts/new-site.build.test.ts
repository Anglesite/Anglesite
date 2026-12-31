// Run: npx tsx --test scripts/new-site.build.test.ts
//
// A new site has nothing wrong with it, so nothing that the owner can see may say that it does.
// This makes a site the way the app does, runs the checks of a publish and each audit of Website ▸
// Audit, and starts the preview. An error or a warning in any of them fails the test.
import test, { after, before } from "node:test";
import assert from "node:assert/strict";
import { execFile, execFileSync, spawn } from "node:child_process";
import { cpSync, existsSync, mkdtempSync, readFileSync, rmSync, symlinkSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { stripVTControlCharacters } from "node:util";
import { urlPathForDistPath, walkFiles } from "./broken-links.ts";

const template = join(dirname(fileURLToPath(import.meta.url)), "..");
let base: string;
let site: string;

/** Runs a command in the site and gives all that it printed, whether or not it failed. */
function run(command: string, args: string[]): Promise<{ code: number; output: string }> {
  return new Promise((resolve) => {
    execFile(command, args, { cwd: site, maxBuffer: 64 * 1024 * 1024 }, (error, stdout, stderr) => {
      resolve({ code: error ? 1 : 0, output: stripVTControlCharacters(`${stdout}\n${stderr}`) });
    });
  });
}

/** The lines that tell an owner about a problem. A count of zero and an empty list don't. */
function complaints(output: string): string[] {
  return output.split("\n")
    .filter((line) => /\b(warn(ing)?s?|errors?|deprecated|failed)\b/i.test(line))
    .filter((line) => !/^\s*(>|-?\s*0 (errors|warnings)\b|"(warnings|failures)": \[\])/.test(line));
}

before(() => {
  base = mkdtempSync(join(tmpdir(), "anglesite-new-site-"));
  site = join(base, "Source");
  execFileSync("/bin/zsh", [join(template, "scripts", "scaffold.sh"), "--yes", site], { stdio: "pipe" });
  symlinkSync(join(template, "node_modules"), join(site, "node_modules"));
});

after(() => rmSync(base, { recursive: true, force: true }));

test("the build of a new site, and the check before a publish, give no error and no warning", async () => {
  const { code, output } = await run("npm", ["run", "build:ci"]);
  assert.equal(code, 0, output.slice(-4000));
  assert.deepEqual(complaints(output), []);
  assert.ok(existsSync(join(site, "dist", "index.html")));
});

test("each audit of a new site finds nothing", async () => {
  const audits: [script: string, problems: (report: any) => unknown[]][] = [
    ["a11y-audit", (report) => report.issues],
    ["seo-audit", (report) => report.problems],
    ["page-weight", (report) => report.problems],
    ["broken-links", (report) => report.problems],
  ];
  await Promise.all(audits.map(async ([script, problems]) => {
    const { output } = await run("npx", ["tsx", `scripts/${script}.ts`, "--json"]);
    const start = output.indexOf("{");
    assert.notEqual(start, -1, `${script}: ${output}`);
    const found = problems(JSON.parse(output.slice(start, output.lastIndexOf("}") + 1)));
    assert.deepEqual(found, [], script);
  }));
});

test("a new site also works in a folder of a domain", async () => {
  const built = join(site, "dist");
  const moved = join(base, "in-a-folder");
  cpSync(built, moved, { recursive: true });
  const { code, output } = await run("npx", ["tsx", "scripts/relative-links.ts", "--base", "/shop/", moved]);
  assert.equal(code, 0, output);

  // Every address of every page and stylesheet, in order, as a browser resolves it.
  const addresses = (directory: string, folder: string, path: string): string[] => {
    const text = readFileSync(join(directory, path), "utf8");
    // A visitor can get the 404 page at any address of the site.
    const page = path === "404.html" ? "/blog/no-such-post/" : urlPathForDistPath(path);
    const found = path.endsWith(".css")
      ? [...text.matchAll(/url\(["']?([^"')]+)/g)].map((match) => match[1])
      : [...text.matchAll(/\s(?:href|src|action|poster|content="0;url)=["']?([^"'\s>]+)/g)].map((match) => match[1]);
    return found.map((address) => new URL(address, `https://example.test${folder}${page}`).href);
  };
  const files = walkFiles(built).filter((path) => /\.(html|css)$/.test(path));
  assert.ok(files.includes("404.html") && files.some((path) => path.endsWith(".css")));
  let onSite = 0;
  for (const path of files) {
    const expected = addresses(built, "", path)
      .map((address) => address.replace(/^https:\/\/example\.test\//, () => { onSite += 1; return "https://example.test/shop/"; }));
    assert.deepEqual(addresses(moved, "/shop", path), expected, path);
  }
  assert.ok(onSite > 50, `only ${onSite} addresses`);
});

test("the preview of a new site starts and shows each page with no error and no warning", async () => {
  const port = await new Promise<number>((resolve) => {
    const server = createServer().listen(0, "127.0.0.1", () => {
      const { port } = server.address() as { port: number };
      server.close(() => resolve(port));
    });
  });
  // `--ignore-lock` keeps the server in this process group also where Astro would start it in the
  // background by itself, which it does when a coding agent runs it.
  const preview = spawn("npx", ["astro", "dev", "--ignore-lock", "--host", "127.0.0.1", "--port", String(port)], { cwd: site, detached: true });
  let output = "";
  for (const stream of [preview.stdout, preview.stderr]) stream.on("data", (chunk) => { output += String(chunk); });
  try {
    const get = async (path: string): Promise<number> => (await fetch(`http://127.0.0.1:${port}${path}`)).status;
    for (let attempt = 0; ; attempt += 1) {
      try {
        await get("/");
        break;
      } catch (error) {
        if (attempt === 120) throw new Error(`the preview didn't start: ${output}`, { cause: error });
        await new Promise((resolve) => setTimeout(resolve, 250));
      }
    }
    for (const page of ["/", "/about/", "/blog/", "/blog/make-this-site-yours/", "/indiemark/", "/rss.xml"]) {
      assert.equal(await get(page), 200, page);
    }
    output = stripVTControlCharacters(output);
    assert.match(output, /\/blog\/make-this-site-yours\//, "the log has each request");
    assert.deepEqual(complaints(output), []);
  } finally {
    process.kill(-preview.pid!, "SIGTERM");
  }
});
