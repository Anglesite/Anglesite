#!/usr/bin/env python3
"""Tests for build-industry-help.py, and for the help text against the app's own menus.

Run directly: `python3 scripts/test-build-industry-help.py`. scripts/check-help-links.sh runs it
too, which is how CI's Help Book lane does. Standard library only.
"""
import copy
import html
import importlib.util
import json
import re
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("industry_help", HERE / "build-industry-help.py")
help_ = importlib.util.module_from_spec(spec)
spec.loader.exec_module(help_)

BOLD = re.compile(r"\*\*(.+?)\*\*")


class ShippedData(unittest.TestCase):
    maxDiff = None

    @classmethod
    def setUpClass(cls):
        cls.data = help_.load()
        cls.kinds, cls.tasks, _, _ = cls.data
        cls.ids = {kind["id"] for kind in cls.kinds["kinds"]}
        cls.pages = help_.pages(*cls.data)
        cls.literals = help_.app_literals()

    def test_the_data_has_no_problems(self):
        self.assertEqual(help_.check(*self.data), [])

    def test_each_industry_has_a_page_that_the_app_can_open(self):
        for industry_id in self.ids:
            page = self.pages["industry/%s.html" % industry_id]
            self.assertIn('<a name="industry-%s"></a>' % industry_id, page)
            self.assertIn('content="ANCHORS"', page)
            self.assertNotRegex(page, r"\{\w+\}|\*\*")

    def test_each_change_of_a_kind_changes_its_page(self):
        kinds, _, groups, industries = self.data
        for kind in kinds["kinds"]:
            own = industries[kind["id"]]
            shown = self.pages["industry/%s.html" % kind["id"]]
            for key in set(own) - {"plural"}:
                changes = [dict(own, replace={k: v for k, v in own["replace"].items() if k != task_id})
                           for task_id in own["replace"]] if key == "replace" else [{k: v for k, v in own.items() if k != key}]
                for without in changes:
                    help_text = help_.merged(kind, groups, dict(industries, **{kind["id"]: without}))
                    page = help_.industry_page(kind["id"], help_text, self.tasks["tasks"])
                    self.assertTrue(page != shown, "%s: %s has no effect" % (kind["id"], key))

    def test_the_chat_and_siri_get_the_text_of_each_page(self):
        topics = help_.topics(*self.data)
        self.assertEqual(len(topics), len(self.data[0]["kinds"]) + 1)
        for name, text in topics.items():
            self.assertNotRegex(text, r"\{\w+\}|\*\*|`", name)
            for topic in json.loads(text)["topics"]:
                self.assertTrue(topic["title"] and topic["words"] and topic["steps"], name)
        bakery = json.loads(topics["topics/bakery.json"])["topics"]
        self.assertIn({"title": "Menu", "lines": ["Country loaf: your price, Each day",
                                                 "Morning bun: your price, Until we have no more",
                                                 "Birthday cake: from your price, Order three days before"]},
                      [topic.get("example") for topic in bakery])
        # A task that is not on the bakery's page, with no example.
        self.assertIn("Ask for donations", [topic["title"] for topic in bakery if "example" not in topic])

    def test_the_list_and_the_home_page_link_to_everything(self):
        listed = set(re.findall(r'\.\./industry/([a-z0-9-]+)\.html', self.pages["pages/help-by-industry.html"]))
        self.assertEqual(listed, self.ids)
        home = (help_.LPROJ / "index.html").read_text(encoding="utf-8")
        self.assertEqual(set(re.findall(r'href="tasks/([a-z]+)\.html"', home)), set(self.tasks["tasks"]))
        self.assertIn('href="pages/help-by-industry.html"', home)

    def test_each_step_names_a_control_that_the_app_has(self):
        bold = [text for task in self.tasks["tasks"].values() for step in task["steps"] for text in BOLD.findall(step)]
        self.assertGreater(len(bold), 20)
        self.assertEqual(help_.missing_controls(bold, self.literals), [])

    def test_each_menu_path_in_the_general_pages_exists(self):
        problems = []
        for path in sorted((help_.LPROJ / "pages").glob("*.html")):
            if path.name == "help-by-industry.html":
                continue
            source = path.read_text(encoding="utf-8")
            texts = [html.unescape(re.sub(r"<[^>]+>", "", text)) for text in re.findall(r"<strong>(.*?)</strong>", source, re.S)]
            # "Preferences" is a menu of the old Mastodon server, not of the app.
            paths = [text for text in texts if "▸" in text and not text.startswith("Preferences ▸")]
            problems += [path.name + ": " + problem for problem in help_.missing_controls(paths, self.literals)]
        self.assertEqual(problems, [])


class Problems(unittest.TestCase):
    """Each fault in the data stops the build with a line that names it."""

    def setUp(self):
        self.data = copy.deepcopy(help_.load())
        self.kinds, self.tasks, self.groups, self.industries = self.data

    def assertProblem(self, text):
        found = help_.check(*self.data)
        self.assertTrue(any(text in problem for problem in found), found)

    def test_a_new_kind_of_site_needs_only_its_plural(self):
        self.kinds["kinds"].append({"id": "beekeeper", "name": "Beekeeper", "starter": "experience", "also": []})
        self.assertProblem("industry beekeeper: no plural")
        self.industries["beekeeper"] = {"plural": "beekeepers"}
        self.assertEqual(help_.check(*self.data), [])
        page = help_.pages(*self.data)["industry/beekeeper.html"]
        self.assertIn("<h1>Help for beekeepers</h1>", page)

    def test_a_starter_with_no_help(self):
        del self.groups["food"]
        self.assertProblem("group food: no help text for this starter")

    def test_help_for_a_kind_that_is_gone(self):
        self.kinds["kinds"] = [kind for kind in self.kinds["kinds"] if kind["id"] != "plumber"]
        self.assertProblem("industry plumber: no such kind of site")

    def test_a_group_with_no_words(self):
        del self.groups["food"]["customers"]
        self.assertProblem("group food: no customers")

    def test_an_unknown_task(self):
        self.groups["food"]["tasks"][0]["task"] = "reservations"
        self.assertProblem("group food: no task reservations")

    def test_an_empty_example(self):
        self.groups["food"]["tasks"][0]["example"] = {"title": "Menu"}
        self.assertProblem("group food: the example of prices is empty")
        del self.groups["food"]["tasks"][0]["example"]
        self.assertProblem("group food: the example of prices is empty")

    def test_a_rule_with_no_link_text(self):
        del self.groups["food"]["check"]["link"]
        self.assertProblem("group food: its check has no link")

    def test_a_kind_can_take_away_a_rule_and_a_task(self):
        self.industries["restaurant"] = {"plural": "restaurants", "check": None, "replace": {"event": None}}
        self.assertEqual(help_.check(*self.data), [])
        page = help_.pages(*self.data)["industry/restaurant.html"]
        self.assertNotIn("Allergens", page)
        self.assertNotIn("Live music", page)

    def test_a_replacement_for_a_task_that_the_starter_does_not_have(self):
        self.industries["restaurant"]["replace"] = {"podcast": None}
        self.assertProblem("industry restaurant: replace needs one task podcast")

    def test_like_needs_a_kind_with_its_own_help(self):
        self.industries["restaurant"]["like"] = "diner"
        self.assertProblem("industry restaurant: like needs a kind with its own help, not diner")

    def test_a_link_that_is_not_official(self):
        for url in ("https://example.com/rules", "http://cslb.ca.gov/", "https://cslb.ca.gov.example.com/"):
            self.groups["trades"]["check"]["url"] = url
            self.assertProblem("is not on the list of official sources")

    def test_a_dash_and_a_long_sentence(self):
        self.groups["food"]["lead"] = "Bread — and cake."
        self.assertProblem("not a dash")
        self.groups["food"]["lead"] = "word " * 26
        self.assertProblem("more than 25 words")

    def test_a_menu_command_that_the_app_does_not_have(self):
        found = help_.missing_controls(["Site ▸ Edit Page", "View ▸ Fly Away"], {"Edit Page"})
        self.assertEqual(len(found), 2)


if __name__ == "__main__":
    unittest.main()
