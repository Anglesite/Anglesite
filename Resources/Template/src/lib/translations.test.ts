import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { languageName, pageTranslations, readTranslationGroups, searchTag, statedInFile, type TranslationOptions } from "./translations.ts";

const ABOUT = { path: "/about/", file: "src/pages/about.astro" };
const ACERCA = { path: "/es/acerca-de/", file: "src/pages/es/acerca-de.astro", lang: "es" };
const APROPOS = { path: "/blog/a-propos/", file: "src/content/blog/a-propos.md" };
const FILES: Record<string, string> = {
  "src/pages/about.astro": '<BaseLayout title="About"><h1>About</h1></BaseLayout>',
  "src/pages/es/acerca-de.astro": '<BaseLayout title="Acerca de"><h1>Acerca de</h1></BaseLayout>',
  "src/content/blog/a-propos.md": '---\ntitle: "À propos"\nlang: fr\n---\n\nTexte.\n',
};

/** Calls `check` with the translations of a page in a site with these files and groups. */
function inSite(
  groups: unknown,
  check: (of: (path: string, options?: TranslationOptions) => ReturnType<typeof pageTranslations>, root: string) => void,
  files: Record<string, string> = {},
) {
  const root = mkdtempSync(join(tmpdir(), "anglesite-translations-"));
  try {
    const all = { ...FILES, "src/data/translations.json": JSON.stringify({ groups }), ...files };
    for (const [file, text] of Object.entries(all)) {
      mkdirSync(dirname(join(root, file)), { recursive: true });
      writeFileSync(join(root, file), text);
    }
    check((path, options) => pageTranslations(path, { root, siteLang: "en", drafts: false, ...options }), root);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

test("every page of a group has the same links, itself included", () => {
  inSite([[ABOUT, ACERCA, APROPOS]], (of) => {
    const about = of("/about/");
    assert.deepEqual(about.links.map(({ path, label, current }) => [path, label, current]), [
      ["/about/", "English", true], ["/es/acerca-de/", "Español", false], ["/blog/a-propos/", "Français", false],
    ]);
    assert.deepEqual(about.alternates, [
      { hreflang: "en", path: "/about/" },
      { hreflang: "es", path: "/es/acerca-de/" },
      { hreflang: "fr", path: "/blog/a-propos/" },
      { hreflang: "x-default", path: "/about/" },
    ]);
    for (const path of ["/es/acerca-de/", "/blog/a-propos/", "/about"]) {
      assert.deepEqual(of(path).alternates, about.alternates, path);
    }
    // The .astro page can't state its language, so the file does it.
    assert.equal(of("/es/acerca-de/").lang, "es");
  });
});

test("a page with no translation has no links", () => {
  inSite([[ABOUT, ACERCA]], (of) => assert.deepEqual(of("/visit/"), { links: [], alternates: [] }));
  inSite([[ABOUT]], (of) => assert.deepEqual(of("/about/").links, []));
});

test("a deleted page is not linked, and its last partner has no links", () => {
  inSite([[ABOUT, ACERCA, { path: "/de/", file: "src/pages/de.astro", lang: "de" }]], (of) =>
    assert.deepEqual(of("/about/").links.map((link) => link.lang), ["en", "es"]));
  inSite([[ABOUT, { path: "/de/", file: "src/pages/de.astro", lang: "de" }]], (of) =>
    assert.deepEqual(of("/about/").links, []));
});

test("a draft is linked in the preview and not in public", () => {
  const draft = { "src/content/blog/a-propos.md": "---\nlang: fr\ndraft: true\n---\n" };
  inSite([[ABOUT, APROPOS]], (of) => {
    assert.deepEqual(of("/about/").links, []);
    assert.equal(of("/about/", { drafts: true }).links.length, 2);
  }, draft);
});

test("a page that is hidden from search results keeps its link for visitors only", () => {
  const robots = { "src/data/robots-config.json": JSON.stringify({ noindex: [{ path: "/es/acerca-de/" }] }) };
  inSite([[ABOUT, ACERCA, APROPOS]], (of) => {
    assert.equal(of("/about/").links.length, 3);
    assert.deepEqual(of("/about/").alternates.map((link) => link.hreflang), ["en", "fr", "x-default"]);
    assert.deepEqual(of("/es/acerca-de/").alternates, []);
  }, robots);
});

test("two pages in one language: only the first counts, on every page", () => {
  inSite([[ABOUT, { ...ACERCA, lang: "en" }, APROPOS]], (of) => {
    assert.deepEqual(of("/about/").links.map((link) => link.lang), ["en", "fr"]);
    assert.deepEqual(of("/es/acerca-de/").links, []);
  });
});

test("without a page in the site's language there is no x-default", () => {
  inSite([[ACERCA, APROPOS]], (of) =>
    assert.deepEqual(of("/es/acerca-de/").alternates.map((link) => link.hreflang), ["es", "fr"]));
  inSite([[ABOUT, ACERCA]], (of) =>
    assert.deepEqual(of("/about/", { siteLang: "en-US" }).alternates.at(-1), { hreflang: "x-default", path: "/about/" }));
});

test("an address with an accent is found in both of its forms", () => {
  const page = { path: "/es/menú/", file: "src/pages/es/acerca-de.astro", lang: "es" };
  inSite([[ABOUT, page]], (of) => {
    assert.equal(of("/es/men%C3%BA/").links.length, 2);
    assert.equal(of("/es/menú/").links.length, 2);
  });
});

test("a missing or broken file has no groups", () => {
  assert.deepEqual(readTranslationGroups(join(tmpdir(), "anglesite-no-such-site")), []);
  for (const text of ["{", "[]", "null", '{"groups":7}', '{"groups":[7,{}]}']) {
    inSite([], (_, root) => assert.deepEqual(readTranslationGroups(root), [], text), { "src/data/translations.json": text });
  }
  inSite([[{ file: "src/pages/about.astro" }, null, 7, ABOUT]], (_, root) =>
    assert.deepEqual(readTranslationGroups(root), [[ABOUT]]));
});

test("statedInFile reads the language and the draft state from the page's own file", () => {
  assert.deepEqual(statedInFile("---\nlang: 'pt-BR' # Brazil\ndraft: true\n---\nlang: x\n", "a.md"), { lang: "pt-BR", draft: true });
  assert.deepEqual(statedInFile("---\r\nlang: es # Spanish\r\n---\r\n", "a.md"), { lang: "es", draft: false });
  assert.deepEqual(statedInFile('---\nlang: ""\ndraft: false\n---\n', "a.md"), { lang: undefined, draft: false });
  assert.deepEqual(statedInFile("lang: es\n", "a.md"), { lang: undefined, draft: false });
  assert.equal(statedInFile('<BaseLayout\n  title="A > B"\n  lang="es">', "a.astro").lang, "es");
  assert.equal(statedInFile('<BaseLayout title="A" lang="es">', "a.astro").lang, "es");
  assert.equal(statedInFile("<BaseLayout lang={'es'}>", "a.astro").lang, "es");
  assert.equal(statedInFile('<BaseLayout title="A"><p lang="es">Hola</p>', "a.astro").lang, undefined);
});

test("a language has its own name, with the country only when two pages need it", () => {
  assert.equal(languageName("es", false), "Español");
  assert.equal(languageName("en-US", false), "English");
  assert.equal(languageName("pt-BR", true), "Português (Brasil)");
  assert.notEqual(languageName("zh-Hant", false), languageName("zh-Hans", false));
  assert.equal(languageName("not a tag", false), "not a tag");
  inSite([[{ ...ABOUT, lang: "en-GB" }, { ...ACERCA, lang: "en-US" }]], (of) =>
    assert.deepEqual(of("/about/").links.map((link) => link.label), ["English (United Kingdom)", "English (United States)"]));
});

test("searchTag keeps only what search engines know", () => {
  assert.deepEqual(["es", "es-419", "en-US", "zh-Hant-TW"].map(searchTag), ["es", "es", "en-US", "zh-Hant-TW"]);
});
