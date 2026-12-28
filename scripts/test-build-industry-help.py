#!/usr/bin/env python3
"""Tests for build-industry-help.py, and for the help text against the app's own menus.

Run directly: `python3 scripts/test-build-industry-help.py`. scripts/check-help-links.sh runs it
too, which is how CI's Help Book lane does. Standard library only.
"""
import copy
import html
import importlib.util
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
        cls.tasks, cls.groups, cls.industries = cls.data
        cls.pages = help_.pages(*cls.data)
        cls.literals = help_.app_literals()

    def test_the_data_has_no_problems(self):
        self.assertEqual(help_.check(*self.data), [])

    def test_each_industry_has_a_page_that_the_app_can_open(self):
        for industry_id in self.industries:
            page = self.pages["industry/%s.html" % industry_id]
            self.assertIn('<a name="industry-%s"></a>' % industry_id, page)
            self.assertIn('content="ANCHORS"', page)
            self.assertNotRegex(page, r"\{\w+\}|\*\*")

    def test_the_list_and_the_home_page_link_to_everything(self):
        listed = set(re.findall(r'\.\./industry/([a-z0-9-]+)\.html', self.pages["pages/help-by-industry.html"]))
        self.assertEqual(listed, set(self.industries))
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
        self.tasks, self.groups, self.industries = copy.deepcopy(help_.load())

    def assertProblem(self, text):
        found = help_.check(self.tasks, self.groups, self.industries)
        self.assertTrue(any(text in problem for problem in found), found)

    def test_a_new_industry_needs_only_a_name_and_a_group(self):
        self.industries["beekeeper"] = {"name": "Beekeeper", "plural": "beekeepers", "group": "experience"}
        self.assertEqual(help_.check(self.tasks, self.groups, self.industries), [])
        page = help_.pages(self.tasks, self.groups, self.industries)["industry/beekeeper.html"]
        self.assertIn("<h1>Help for beekeepers</h1>", page)

    def test_an_industry_with_no_group(self):
        self.industries["plumber"]["group"] = "pipes"
        self.assertProblem("industry plumber: no group pipes")

    def test_an_industry_with_no_plural(self):
        del self.industries["plumber"]["plural"]
        self.assertProblem("industry plumber: no plural")

    def test_a_group_with_no_words(self):
        del self.groups["food"]["customers"]
        self.assertProblem("group food: no customers")

    def test_an_unknown_task(self):
        self.groups["food"]["tasks"][0]["task"] = "reservations"
        self.assertProblem("group food: no task reservations")

    def test_an_empty_example(self):
        self.groups["food"]["tasks"][0]["example"] = {"title": "Menu"}
        self.assertProblem("group food: the example of prices is empty")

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
