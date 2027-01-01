import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { buildCatalog, levelOf, moduleOf, serialize } from "./generate.mjs";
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
});

describe("moduleOf", () => {
  it("drops the level, and has one module for SVG", () => {
    assert.equal(moduleOf("https://drafts.csswg.org/css-box-4/#propdef-padding"), "css-box");
    assert.equal(moduleOf("https://w3c.github.io/svgwg/svg2-draft/painting.html#FillProperty"), "svg");
    assert.equal(moduleOf("https://compat.spec.whatwg.org/#touch-action"), "compat.spec.whatwg.org");
  });
});

describe("levelOf", () => {
  const snapshot = new Set(["color"]);
  const baseline = new Map([["gap", "high"], ["backdrop-filter", "low"], ["zoom-x", false]]);
  it("reads the Snapshot first, then Baseline", () => {
    assert.deepEqual(
      ["color", "gap", "backdrop-filter", "zoom-x", "unknown"].map((name) => levelOf(name, snapshot, baseline)),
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
      { name: "padding", module: "css-box", href, level: "standard", syntax: "<'padding-top'>{1,4}", longhands: ["padding-top"], kinds: ["length", "percentage"], min: 0 },
      { name: "padding-top", module: "css-box", href, level: "draft", syntax: "<length-percentage [0,∞]>", initial: "0", kinds: ["length", "percentage"], min: 0 },
    ]);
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
