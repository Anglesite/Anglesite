import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  latestPriorOverrideKey, licenseDeclaration, planCarryForward, serializeOverrides,
} from "./carry-forward-attribution-overrides.mjs";

const noLicenseFile = () => null;
const pkgs = (...list) => new Map(list.map((pkg) => [`${pkg.name}@${pkg.version}`, { dir: pkg.name, pkg }]));

test("latestPriorOverrideKey picks the highest earlier version, numerically", () => {
  const overrides = {
    "wrangler@4.9.0": {}, "wrangler@4.169.0": {}, "wrangler@4.153.0": {},
    "miniflare@5.20261127.0-beta": {}, "@cloudflare/workers-types@5.20261127.1": {},
  };
  assert.equal(latestPriorOverrideKey(overrides, "wrangler", "4.171.0"), "wrangler@4.169.0");
  assert.equal(latestPriorOverrideKey(overrides, "miniflare", "5.20261201.0-beta"), "miniflare@5.20261127.0-beta");
  assert.equal(latestPriorOverrideKey(overrides, "@cloudflare/workers-types", "5.20261203.1"),
    "@cloudflare/workers-types@5.20261127.1");
  assert.equal(latestPriorOverrideKey(overrides, "workerd", "1.0.0"), null);
});

test("latestPriorOverrideKey does not match a package whose name only shares a prefix", () => {
  assert.equal(latestPriorOverrideKey({ "@scope/a-b@1.0.0": {} }, "@scope/a", "2.0.0"), null);
});

test("a package with the same license declaration as its prior override is carried", () => {
  const plan = planCarryForward(
    pkgs({ name: "wrangler", version: "4.171.0", license: "MIT OR Apache-2.0" }),
    { "wrangler@4.169.0": { licenseText: "t", licenseSPDXId: "MIT" } },
    () => ({ license: "MIT OR Apache-2.0" }),
    noLicenseFile,
  );
  assert.deepEqual(plan.carried, [{ key: "wrangler@4.171.0", from: "wrangler@4.169.0", license: '"MIT OR Apache-2.0"' }]);
  assert.deepEqual(plan.unresolved, []);
});

test("a changed license, a missing prior override, or a registry miss stays unresolved", () => {
  const plan = planCarryForward(
    pkgs(
      { name: "a", version: "2.0.0", license: "Apache-2.0" },
      { name: "b", version: "1.0.0", license: "MIT" },
      { name: "c", version: "2.0.0", license: "MIT" },
    ),
    { "a@1.0.0": {}, "c@1.0.0": {} },
    (key) => (key === "a@1.0.0" ? { license: "MIT" } : null),
    noLicenseFile,
  );
  assert.deepEqual(plan.carried, []);
  assert.deepEqual(plan.unresolved.map((u) => u.key), ["a@2.0.0", "b@1.0.0", "c@2.0.0"]);
  assert.match(plan.unresolved[0].reason, /license changed/);
});

test("packages with a license file or an existing override are left alone", () => {
  let asked = false;
  const plan = planCarryForward(
    pkgs({ name: "has-file", version: "2.0.0" }, { name: "has-key", version: "2.0.0" }, { name: "has-name", version: "3.0.0" }),
    { "has-key@2.0.0": {}, "has-name": {}, "has-file@1.0.0": {} },
    () => { asked = true; return null; },
    (dir) => (dir === "has-file" ? "license text" : null),
  );
  assert.deepEqual(plan, { carried: [], unresolved: [] });
  assert.equal(asked, false);
});

test("licenseDeclaration treats legacy `licenses` and a missing field distinctly", () => {
  assert.equal(licenseDeclaration({ license: "MIT" }), '"MIT"');
  assert.equal(licenseDeclaration({ licenses: [{ type: "MIT" }] }), '[{"type":"MIT"}]');
  assert.equal(licenseDeclaration({}), "null");
});

test("serializeOverrides round-trips the committed overrides file byte for byte", () => {
  const path = fileURLToPath(new URL("./attributions-overrides.json", import.meta.url));
  const text = readFileSync(path, "utf8");
  assert.equal(serializeOverrides(JSON.parse(text)), text);
});
