import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { describe, it } from "node:test";
import { fork } from "css-tree";
import { TYPES, buildCatalog, levelOf, moduleOf, serialize } from "./generate.mjs";
import { singleValues } from "./grammar.mjs";

const none = () => undefined;

describe("singleValues", () => {
  it("gives the keywords and the kinds that are complete alone", () => {
    assert.deepEqual(singleValues("auto | <length-percentage [0,∞]>{1,4}", none), {
      keywords: ["auto"],
      kinds: ["length", "percentage"],
      min: 0,
    });
  });

  it("leaves out the parts that need another one", () => {
    assert.deepEqual(singleValues("none | <angle> | [ x | y ] && <angle> | <length>{2}", none), { keywords: ["none"], kinds: ["angle"] });
  });

  it("takes a part when all the others can be left out", () => {
    assert.deepEqual(singleValues("<length> <color>? | bold && small?", none), { keywords: ["bold"], kinds: ["length"] });
    assert.deepEqual(singleValues("<image>#? , <color>", none), { keywords: [], kinds: ["color"] });
  });

  it("follows types and properties, also one that names itself", () => {
    const definitions = { "type size": "small | <size>", "property width": "auto | <size>" };
    assert.deepEqual(singleValues("<'width'> | <length [1,∞]>", (kind, name) => definitions[`${kind} ${name}`]), {
      keywords: ["auto", "small"],
      kinds: ["length"],
      min: 1,
    });
  });

  it("gives no minimum when one of the numbers can be negative", () => {
    assert.equal(singleValues("<length> | <number [0,∞]>", none).min, undefined);
  });

  it("reads a minimum with a unit only when it is zero", () => {
    assert.equal(singleValues("<time [0s,∞]> | <number [0,∞]>", none).min, 0);
    assert.equal(singleValues("<angle [-90deg,90deg]>", none).min, undefined);
  });

  it("leaves out the keywords that each property has", () => {
    assert.deepEqual(singleValues("auto | <integer> | inherit", none), { keywords: ["auto"], kinds: ["integer"] });
  });
});

describe("moduleOf", () => {
  it("drops the level, and has one module for SVG", () => {
    assert.equal(moduleOf("https://drafts.csswg.org/css-box-4/#propdef-padding"), "css-box");
    assert.equal(moduleOf("https://w3c.github.io/svgwg/svg2-draft/painting.html#FillProperty"), "svg");
    assert.equal(moduleOf("https://compat.spec.whatwg.org/#touch-action"), "compat.spec.whatwg.org");
  });
});

describe("levelOf", () => {
  const snapshot = new Set(["color", "clip", "voice-rate"]);
  const baseline = new Map([["gap", "high"], ["color", "low"], ["backdrop-filter", "low"], ["clip", false]]);
  it("needs all browsers, and then the Snapshot or 30 months", () => {
    assert.deepEqual(
      ["color", "gap", "backdrop-filter", "clip", "voice-rate"].map((name) => levelOf(name, snapshot, baseline)),
      ["standard", "standard", "new", "draft", "draft"],
    );
  });
});

describe("buildCatalog", () => {
  const href = "https://drafts.csswg.org/css-box-4/#x";
  const input = {
    css: {
      types: [],
      properties: [
        { name: "padding", href, syntax: "<'padding-top'>{1,4}", initial: "See individual properties", inherited: "no", longhands: ["padding-top"] },
        { name: "padding-top", href, syntax: "<length-percentage [0,∞]>", initial: "0", inherited: "no" },
        { name: "old-padding", href, legacyAliasOf: "padding" },
      ],
    },
    features: {},
    snapshot: { snapshot: "https://www.w3.org/TR/css-2026/", properties: ["padding"] },
    modules: { "css-box": "Box Model" },
  };

  it("keeps an alias as a pointer, and leaves out what says nothing", () => {
    assert.deepEqual(buildCatalog(input).properties, [
      { name: "old-padding", module: "css-box", href, aliasOf: "padding" },
      { name: "padding", module: "css-box", href, level: "draft", syntax: "<'padding-top'>{1,4}", longhands: ["padding-top"], kinds: ["length", "percentage"], min: 0 },
      { name: "padding-top", module: "css-box", href, level: "draft", syntax: "<length-percentage [0,∞]>", initial: "0", kinds: ["length", "percentage"], min: 0 },
    ]);
  });

  it("takes what a shorthand says about its longhands from them", () => {
    const property = (name, inherited, longhands) => ({ name, href, inherited, longhands });
    const properties = [
      property("white-space", "see individual properties", ["collapse", "wrap"]),
      property("mixed", "see individual properties", ["wrap", "size"]),
      property("collapse", "yes"),
      property("wrap", "see individual properties", ["collapse"]),
      property("size", "no"),
    ];
    const made = buildCatalog({ ...input, css: { types: [], properties } }).properties;
    assert.deepEqual(made.filter((entry) => entry.inherited).map((entry) => entry.name), ["collapse", "white-space", "wrap"]);
  });

  it("asks for a title when a module is new", () => {
    assert.throws(() => buildCatalog({ ...input, modules: {} }), /no title for "css-box"/);
  });

  it("writes JSON with one property on each line", () => {
    const text = serialize(buildCatalog(input));
    assert.equal(JSON.parse(text).properties.length, 3);
    assert.equal(text.split("\n").filter((line) => line.includes('"name"')).length, 3);
  });
});

describe("the file that ships", () => {
  const json = (path) => JSON.parse(readFileSync(new URL(path, import.meta.url), "utf8"));
  const offered = json("../../Resources/CSSProperties/properties.json").properties.filter(({ level }) => level && level !== "draft");

  it("has an initial value only when CSS accepts it", () => {
    const css = json("node_modules/@webref/css/css.json");
    const syntaxes = (items) => Object.fromEntries(items.filter((item) => item.syntax).map((item) => [item.name, item.syntax]));
    const { lexer } = fork({ types: { ...syntaxes(css.types), ...TYPES }, properties: syntaxes(css.properties) });
    const wrong = offered.filter(({ name, initial }) => initial && lexer.matchProperty(name, initial).error);
    assert.deepEqual(wrong.map(({ name, initial }) => `${name}: ${initial}`), []);
  });
});
