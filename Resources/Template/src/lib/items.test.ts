import test from "node:test";
import assert from "node:assert/strict";
import { groupItems, itemDescription, type ItemData } from "./items.ts";

const list = (...items: ItemData[]) => items.map((data) => ({ data }));
const shape = (items: ItemData[], sections?: string[]) =>
  groupItems(list(...items), sections).map((group) => [group.name, group.items.map((item) => item.data.name)]);

test("items with no order go by name, under their sections by name", () => {
  assert.deepEqual(
    shape([
      { name: "Tea", section: "Drinks" },
      { name: "Bread 10", section: "Bakery" },
      { name: "bread 9", section: "Bakery" },
      { name: "Gift card" },
    ]),
    [[undefined, ["Gift card"]], ["Bakery", ["bread 9", "Bread 10"]], ["Drinks", ["Tea"]]],
  );
});

test("order counts through the whole list, and a section stands where its first item does", () => {
  assert.deepEqual(
    shape([
      { name: "Cake", section: "Desserts", order: 4 },
      { name: "Stew", section: "Mains", order: 3 },
      { name: "Soup", section: "Starters", order: 1 },
      { name: "Salad", section: "Starters", order: 2 },
      { name: "Bread", section: "Starters", order: 0 },
      { name: "Apple", section: "Starters" },
    ]),
    [["Starters", ["Soup", "Salad", "Apple", "Bread"]], ["Mains", ["Stew"]], ["Desserts", ["Cake"]]],
  );
});

test("a page can say which sections come first", () => {
  assert.deepEqual(
    shape([{ name: "A", section: "Cuts" }, { name: "B", section: "Color" }, { name: "C", section: " Care " }], ["Cuts"]),
    [["Cuts", ["A"]], ["Care", ["C"]], ["Color", ["B"]]],
  );
});

test("no items give no sections, and the entries stay in the order they came in", () => {
  assert.deepEqual(groupItems([]), []);
  const entries = list({ name: "B" }, { name: "A" });
  groupItems(entries);
  assert.deepEqual(entries.map((entry) => entry.data.name), ["B", "A"]);
});

test("a description is the first paragraph as plain text", () => {
  const data = { name: "Soup", price: "$6" };
  assert.equal(
    itemDescription(data, "# Soup\n\n![A bowl](/images/soup.jpg)\n\nMade with *fresh* [tomatoes](/farm/)\nand basil.\n\nMore."),
    "Made with fresh tomatoes and basil.",
  );
  assert.equal(itemDescription(data, "- one\n- two"), "one two");
  assert.equal(itemDescription(data, "<!-- a note to myself -->"), "Soup, $6");
});

test("without text the description is the name and the price", () => {
  assert.equal(itemDescription({ name: "Soup", price: "$6" }), "Soup, $6");
  assert.equal(itemDescription({ name: "Soup", price: "" }, "\n\n"), "Soup");
});

test("a long description ends at a word", () => {
  const text = itemDescription({ name: "Soup" }, "word ".repeat(60));
  assert.ok(text.length <= 156, String(text.length));
  assert.match(text, /word…$/);
  assert.equal(itemDescription({ name: "Soup" }, "a".repeat(200)).length, 156);
});

test("a description has a reading in brackets", () => {
  assert.equal(itemDescription({ name: "Tea" }, "<ruby>抹茶<rt>まっちゃ</rt></ruby> from Uji."), "抹茶(まっちゃ) from Uji.");
});
