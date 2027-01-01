import test from "node:test";
import assert from "node:assert/strict";
import { collapses, currentState, isFolder, parseMenu, settingsMenu } from "./site-menu.ts";

const hours = { label: "Hours", path: "/hours/" };

test("a menu has links and folders, in the order of the file", () => {
  const menu = [{ label: "News", path: "/news/" }, { label: "Visit", links: [hours] }];
  assert.deepEqual(parseMenu(menu), menu);
  assert.deepEqual(menu.map((entry) => isFolder(entry as never)), [false, true]);
});

test("a file that isn't a list is no menu, and an empty list is a menu with no links", () => {
  for (const value of [undefined, null, {}, "News", 4]) assert.equal(parseMenu(value), undefined);
  assert.deepEqual(parseMenu([]), []);
});

test("an entry that would do nothing is left out", () => {
  assert.deepEqual(
    parseMenu([
      null,
      "News",
      { label: "No address" },
      { label: " ", path: "/blank/" },
      { path: "/no-label/" },
      { label: "Empty folder", links: [] },
      { label: "Folder with no address", links: [{ label: "Hours" }] },
      { label: "", links: [hours] },
      { label: " Hours ", path: " /hours/ " },
    ]),
    [hours],
  );
});

test("an address can be a page, a place on a page, another site, an email address or a phone number", () => {
  const paths = ["/hours/", "#hours", "/visit/#parking", "hours/", "https://example.com/", "mailto:hello@example.com", "tel:+15555550100"];
  assert.deepEqual(parseMenu(paths.map((path) => ({ label: "Link", path })))?.length, paths.length);
  for (const path of ["javascript:alert(1)", "JavaScript:alert(1)", "data:text/html,x"]) {
    assert.deepEqual(parseMenu([{ label: "Link", path }]), [], path);
  }
});

test("a folder in a folder gives its links to the outer one", () => {
  const inner = { label: "Prices", path: "/prices/" };
  assert.deepEqual(parseMenu([{ label: "Visit", links: [hours, { label: "More", links: [inner] }] }]), [
    { label: "Visit", links: [hours, inner] },
  ]);
});

test("the older settings give up to four links", () => {
  const settings: Record<string, string> = {
    MENU_ITEM_1_LABEL: "Home", MENU_ITEM_1_PATH: "/",
    MENU_ITEM_2_LABEL: "No address",
    MENU_ITEM_4_LABEL: "Blog", MENU_ITEM_4_PATH: "/blog",
    MENU_ITEM_5_LABEL: "Never", MENU_ITEM_5_PATH: "/never/",
  };
  assert.deepEqual(settingsMenu((key) => settings[key]), [{ label: "Home", path: "/" }, { label: "Blog", path: "/blog" }]);
});

test("a link says that it is this page, or the part of the site that this page is in", () => {
  assert.equal(currentState("/blog/", "/blog/"), "page");
  assert.equal(currentState("/blog", "/blog/"), "page");
  assert.equal(currentState("/blog/", "/blog/first-post/"), "true");
  assert.equal(currentState("/blog", "/blogroll/"), undefined);
  assert.equal(currentState("/", "/blog/"), undefined);
  assert.equal(currentState("/", "/"), "page");
  assert.equal(currentState("https://example.com/", "/"), undefined);
});

test("a phone shows a Menu button for a folder or for more than four links", () => {
  assert.equal(collapses([hours, hours, hours, hours]), false);
  assert.equal(collapses([hours, hours, hours, hours, hours]), true);
  assert.equal(collapses([{ label: "Visit", links: [hours] }]), true);
});
