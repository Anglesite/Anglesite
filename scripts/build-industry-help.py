#!/usr/bin/env python3
"""Build the industry pages of the Anglesite Help Book from data.

The industries are the kinds of site that a new site starts from, and they come from the one list
of them, `Resources/Template/integrations/site-kinds/kinds.json`. The help text for them is in the
help book, at `Resources/Anglesite.help/Contents/Resources/en.lproj/data/`. The steps of a task are
written once, in `help-tasks.json`. A starter (a group of kinds) chooses its tasks and gives the
words and the examples (`help-groups.json`). A kind can change any part of its starter's help
(`help-industries.json`):

  plural                          The word in its title. Each kind has one.
  customers, goods, lead, tasks,  Its own value in place of the starter's. `"check": null` takes
  ask, check                      away a rule that is not about this kind.
  replace                         Its own version of one task of the starter, by the task's id.
                                  `null` takes the task away.
  like                            The id of another kind. Its help comes first, and then the changes
                                  of this kind.

    scripts/build-industry-help.py            # write the pages into en.lproj
    scripts/build-industry-help.py --check    # check the data and write nothing

The pages it writes are generated and gitignored, like the search index:

  industry/<id>.html              Help for one industry. Indexed for its anchor only (Apple's
                                  ROBOTS value ANCHORS), so that 183 pages with the same tasks do
                                  not fill the search results. The anchor is `industry-<id>`.
  tasks/<id>.html                 One general page for each task, which the search finds.
  pages/help-by-industry.html     All industries with links, so that a search for "plumber" works.
  topics/<id>.json                The same text for the chat and Siri (`SiteHelpTopics` in the app).
  topics/general.json             The tasks with no examples, for a site that has no kind.

Design: docs/specs/2026-12-27-industry-help-design.md.
Standard library only. It must run on the python3 that comes with Xcode.
"""
import argparse
import html
import json
import re
import shutil
import sys
from pathlib import Path
from urllib.parse import urlparse

REPO = Path(__file__).resolve().parent.parent
LPROJ = REPO / "Resources/Anglesite.help/Contents/Resources/en.lproj"
KINDS = REPO / "Resources/Template/integrations/site-kinds/kinds.json"

# The menus of the Mac app, and the windows that a step can name.
PLACES = {"Anglesite", "File", "Edit", "Insert", "Page", "Format", "Arrange", "View", "Website",
          "Window", "Help", "Settings", "Website Settings", "Add Site"}
# macOS makes these commands, so their names are not in the app's code.
SYSTEM_COMMANDS = {"Customize Toolbar…"}
# An industry page sends the owner to the source of a rule, and never states the rule itself.
OFFICIAL_HOSTS = {
    "ada.gov", "calbar.ca.gov", "cdph.ca.gov", "cslb.ca.gov", "dre.ca.gov", "fec.gov", "ftc.gov",
    "hhs.gov", "oag.ca.gov", "studentprivacy.ed.gov",
}
LONGEST_SENTENCE = 25
HELP_KEYS = {"customers", "goods", "lead", "tasks", "ask", "check"}
INDUSTRY_KEYS = HELP_KEYS | {"plural", "like", "replace"}
RULE_KEYS = ("title", "text", "link", "url")

HOME = ("../index.html", "Help home")
STYLE = """	<link rel="stylesheet" href="../shrd/help.css">"""


def load(lproj=LPROJ):
    """The kinds of site and the help text for them, as (kinds file, tasks file, groups, industries)."""
    def read(name):
        return json.loads((lproj / "data" / name).read_text(encoding="utf-8"))
    kinds_file = json.loads(KINDS.read_text(encoding="utf-8"))
    return kinds_file, read("help-tasks.json"), read("help-groups.json"), read("help-industries.json")


def merged(kind, groups, industries):
    """The help of a kind: its starter's, changed by the kind that it is like, and then by its own."""
    own = industries[kind["id"]]
    help_text = dict(groups[kind["starter"]])
    for layer in ([industries[own["like"]]] if "like" in own else []) + [own]:
        help_text.update({key: value for key, value in layer.items() if key in HELP_KEYS})
        changes = layer.get("replace", {})
        help_text["tasks"] = [changes.get(item["task"], item) for item in help_text["tasks"]
                              if changes.get(item["task"], item) is not None]
    help_text["plural"] = own["plural"]
    return help_text


def replace_problems(name, layer, items):
    """`replace` finds a task by its id, so the id must be there one time and stay the same."""
    problems = []
    for task_id, change in layer.get("replace", {}).items():
        if [item["task"] for item in items].count(task_id) != 1:
            problems.append("%s: replace needs one task %s to replace" % (name, task_id))
        if change is not None and change.get("task") != task_id:
            problems.append("%s: replace %s holds a different task" % (name, task_id))
    return problems


def fill(text, words):
    return re.sub(r"\{(\w+)\}", lambda match: words[match.group(1)], text)


def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for key, item in value.items():
            if key not in ("url", "task", "see", "words"):
                yield from strings(item)
    elif isinstance(value, list):
        for item in value:
            yield from strings(item)


def check(kinds_file, tasks_file, groups, industries, lproj=LPROJ):
    """Every problem in the data, as text. An empty list means that each industry gets a page."""
    problems = []
    tasks = tasks_file["tasks"]
    for task_id, task in tasks.items():
        if not (lproj / "pages" / (task["see"] + ".html")).exists():
            problems.append("task %s: no page %s" % (task_id, task["see"]))
        for key in ("steps", "words"):
            if not task.get(key):
                problems.append("task %s: no %s" % (task_id, key))

    def check_part(name, part):
        for key in ("customers", "goods", "lead", "tasks", "ask"):
            if not part.get(key):
                problems.append("%s: no %s" % (name, key))
        seen = set()
        for item in part.get("tasks", []):
            if item.get("task") not in tasks:
                problems.append("%s: no task %s" % (name, item.get("task")))
                continue
            title = item.get("title", tasks[item["task"]]["title"])
            if title in seen:
                problems.append("%s: two tasks with the title %s" % (name, title))
            seen.add(title)
            example = item.get("example", {})
            if not example.get("title") or not (example.get("rows") or example.get("lines")):
                problems.append("%s: the example of %s is empty" % (name, item["task"]))
        rule = part.get("check")
        missing = [key for key in RULE_KEYS if not rule.get(key)] if rule else []
        if missing:
            problems.append("%s: its check has no %s" % (name, ", ".join(missing)))
        elif rule:
            url = urlparse(rule["url"])
            host = re.sub(r"^www\.", "", url.hostname or "")
            if url.scheme != "https" or host not in OFFICIAL_HOSTS:
                problems.append("%s: %s is not on the list of official sources" % (name, rule["url"]))

    for group_id, group in groups.items():
        check_part("group " + group_id, group)
    for starter in kinds_file["starters"]:
        if starter["id"] not in groups:
            problems.append("group %s: no help text for this starter" % starter["id"])
    for extra in sorted(set(groups) - {starter["id"] for starter in kinds_file["starters"]}):
        problems.append("group %s: no such starter" % extra)
    kinds = {kind["id"]: kind for kind in kinds_file["kinds"]}
    for extra in sorted(set(industries) - set(kinds)):
        problems.append("industry %s: no such kind of site" % extra)
    for industry_id, kind in kinds.items():
        name = "industry " + industry_id
        if not re.match(r"^[a-z0-9-]+$", industry_id):
            problems.append("%s: an id has only a to z, digits and hyphens" % name)
        industry = industries.get(industry_id, {})
        if not industry.get("plural"):
            problems.append("%s: no plural" % name)
            continue
        extra = set(industry) - INDUSTRY_KEYS
        if extra:
            problems.append("%s: unknown keys %s" % (name, ", ".join(sorted(extra))))
        if kind["starter"] not in groups:
            continue
        items = groups[kind["starter"]].get("tasks", [])
        if "like" in industry:
            model = industries.get(industry["like"], {})
            if not model or "like" in model:
                problems.append("%s: like needs a kind with its own help, not %s" % (name, industry["like"]))
                continue
            faults = replace_problems(name, model, model.get("tasks", items))
            items = merged({**kind, "id": industry["like"]}, groups, industries)["tasks"] if not faults else items
        faults = replace_problems(name, industry, industry.get("tasks", items))
        problems += faults
        if not faults:
            check_part(name, merged(kind, groups, industries))

    for source in (tasks_file, groups, industries):
        for text in strings(source):
            if re.search("[\u2013\u2014]", text):
                problems.append("use a full stop or a comma, not a dash: " + text)
            for word in re.findall(r"\{(\w+)\}", text):
                if word not in ("customers", "goods"):
                    problems.append("unknown word {%s}: %s" % (word, text))
            for sentence in re.split(r"(?<=[.?!:])\s+", text):
                if len(sentence.split()) > LONGEST_SENTENCE:
                    problems.append("more than %d words: %s" % (LONGEST_SENTENCE, sentence))
    return problems


def app_literals(repo=REPO):
    """The text of the app's own controls: each string literal in the Swift code of the Mac app."""
    found = set()
    for folder in ("Sources/AnglesiteApp", "Sources/AnglesiteCore"):
        for path in (repo / folder).rglob("*.swift"):
            found.update(re.findall(r'"((?:[^"\\\n]|\\.)+)"', path.read_text(encoding="utf-8")))
    return found


def missing_controls(bold_texts, literals):
    """Names in bold text that the app does not have: a menu path, or the title of a control."""
    missing = []
    for text in bold_texts:
        parts = [part.strip() for part in text.split("▸")]
        if len(parts) > 1 and parts[0] not in PLACES:
            missing.append("%s: the app has no menu %s" % (text, parts[0]))
        for part in parts[1:] if len(parts) > 1 else parts:
            if part not in literals and part not in PLACES | SYSTEM_COMMANDS:
                missing.append("%s: the app has no command %s" % (text, part))
    return missing


def esc(text):
    return html.escape(text, quote=False)


def rich(text):
    """Escaped text with **bold** and `code`."""
    text = re.sub(r"\*\*(.+?)\*\*", r"<strong>\1</strong>", esc(text))
    return re.sub(r"`(.+?)`", r"<code>\1</code>", text)


def page_title(name, lproj=LPROJ):
    source = (lproj / "pages" / (name + ".html")).read_text(encoding="utf-8")
    return html.unescape(re.search(r"<h1>(.*?)</h1>", source, re.S).group(1))


def document(title, description, robots, body):
    return """<!DOCTYPE html>
<html lang="en">
<head>
	<meta charset="utf-8">
	<meta name="viewport" content="width=device-width, initial-scale=1">
%s	<meta name="description" content="%s">
	<title>%s — Anglesite Help</title>
%s
</head>
<body>
%s
</body>
</html>
""" % ('	<meta name="robots" content="%s">\n' % robots if robots else "",
       html.escape(description), esc(title), STYLE, body)


def steps(task):
    return "\t<ol>\n%s\n\t</ol>" % "\n".join("\t\t<li>%s</li>" % rich(step) for step in task["steps"])


def example(item):
    if "rows" in item:
        rows = "\n".join("\t\t\t<tr><th scope=\"row\">%s</th>%s</tr>" % (
            esc(row[0]), "".join("<td>%s</td>" % esc(cell) for cell in row[1:])) for row in item["rows"])
        inside = "\t\t<table>\n%s\n\t\t</table>" % rows
    else:
        inside = "\t\t<ul>\n%s\n\t\t</ul>" % "\n".join("\t\t\t<li>%s</li>" % rich(line) for line in item["lines"])
    return "\t<div class=\"example\">\n\t\t<p>Example: <strong>%s</strong></p>\n%s\n\t</div>" % (esc(item["title"]), inside)


def related(*links):
    """The "See also" line at the end of a page, from (address, title) pairs."""
    lines = "\n".join("\t\t<a href=\"%s\">%s</a>" % (address, esc(title)) for address, title in links)
    return "\t<p class=\"related\">\n\t\t<strong>See also:</strong>\n%s\n\t</p>" % lines


def industry_page(industry_id, industry, tasks, lproj=LPROJ):
    chosen = [(item, tasks[item["task"]]) for item in industry["tasks"]]
    titles = [fill(item.get("title", task["title"]), industry) for item, task in chosen]
    body = ["\t<a name=\"industry-%s\"></a>" % industry_id,
            "\t<h1>Help for %s</h1>" % esc(industry["plural"]),
            "\t<p class=\"lead\">%s</p>" % esc(fill(industry["lead"], industry)),
            "\t<nav>\n\t\t<ol>\n%s\n\t\t</ol>\n\t</nav>" % "\n".join(
                "\t\t\t<li><a href=\"#task-%d\">%s</a></li>" % (number, esc(title))
                for number, title in enumerate(titles, 1))]
    for number, ((item, task), title) in enumerate(zip(chosen, titles), 1):
        body += ["", "\t<h2 id=\"task-%d\">%s</h2>" % (number, esc(title)), steps(task), example(item["example"]),
                 "\t<p>Read more: <a href=\"../pages/%s.html\">%s</a></p>" % (task["see"], esc(page_title(task["see"], lproj)))]
    body += ["", "\t<h2>Ask the assistant</h2>",
             "\t<p>Choose <strong>View ▸ Show Chat</strong>. You can type, for example:</p>",
             "\t<ul>\n%s\n\t</ul>" % "\n".join("\t\t<li>%s</li>" % esc(fill(line, industry)) for line in industry["ask"])]
    rule = industry.get("check")
    if rule:
        body += ["", "\t<h2>%s</h2>" % esc(rule["title"]), "\t<p>%s</p>" % esc(rule["text"]),
                 "\t<p><a href=\"%s\">%s</a></p>" % (html.escape(rule["url"]), esc(rule["link"]))]
    body += ["", related(("../pages/deploying.html", "Deploying your site"),
                         ("../pages/help-by-industry.html", "Help by industry"), HOME)]
    title = "Help for " + industry["plural"]
    return document(title, title + ": tasks and examples for this kind of website.", "ANCHORS", "\n".join(body))


def task_page(task, general, lproj=LPROJ):
    title = fill(task["title"], general)
    body = ["\t<h1>%s</h1>" % esc(title), steps(task),
            "\t<p>For examples, open the page of your industry in <a href=\"../pages/help-by-industry.html\">Help by industry</a>.</p>",
            "", related(("../pages/%s.html" % task["see"], page_title(task["see"], lproj)), HOME)]
    return document(title, title + ", step by step.", None, "\n".join(body))


def list_page(kinds_file):
    body = ["\t<h1>Help by industry</h1>",
            "\t<p class=\"lead\">Find your kind of website. Its page has the first tasks, with examples.</p>",
            "\t<p>The app can open the page for you. Choose <strong>Help ▸ Help for This Website</strong>.</p>",
            "\t<p>To choose another kind of website, choose <strong>Help ▸ Kind of Website…</strong>.</p>"]
    for starter in kinds_file["starters"]:
        items = "\n".join("\t\t<li><a href=\"../industry/%s.html\">%s</a></li>" % (kind["id"], esc(kind["name"]))
                          for kind in kinds_file["kinds"] if kind["starter"] == starter["id"])
        body += ["", "\t<h2>%s</h2>" % esc(starter["name"]), "\t<ul class=\"columns\">\n%s\n\t</ul>" % items]
    body += ["", related(HOME)]
    return document("Help by industry", "Help with tasks and examples for your kind of website.", None, "\n".join(body))


def pages(kinds_file, tasks_file, groups, industries, lproj=LPROJ):
    """Each generated page, by its path in en.lproj."""
    tasks = tasks_file["tasks"]
    result = {"pages/help-by-industry.html": list_page(kinds_file)}
    for task_id, task in tasks.items():
        result["tasks/%s.html" % task_id] = task_page(task, tasks_file["general"], lproj)
    for kind in kinds_file["kinds"]:
        result["industry/%s.html" % kind["id"]] = industry_page(
            kind["id"], merged(kind, groups, industries), tasks, lproj)
    return result


def topic(title, task_id, task, item=None):
    """One task as plain text, with an example where there is one."""
    result = {"task": task_id, "title": title, "words": task["words"], "steps": [re.sub(r"\*\*|`", "", step) for step in task["steps"]]}
    if item:
        example_ = item["example"]
        lines = ["%s: %s" % (row[0], ", ".join(row[1:])) for row in example_["rows"]] if "rows" in example_ else example_["lines"]
        result["example"] = {"title": example_["title"], "lines": [re.sub(r"\*\*|`", "", line) for line in lines]}
    return result


def topics(kinds_file, tasks_file, groups, industries):
    """The help of each kind for the chat and Siri, by its path in en.lproj. The tasks that a kind does
    not have on its page come last, with no example."""
    tasks, general = tasks_file["tasks"], tasks_file["general"]

    def rest(used, words):
        return [topic(fill(task["title"], {**general, **words}), task_id, task) for task_id, task in tasks.items() if task_id not in used]
    result = {"topics/general.json": {"topics": rest(set(), {})}}
    for kind in kinds_file["kinds"]:
        help_text = merged(kind, groups, industries)
        own = [topic(fill(item.get("title", tasks[item["task"]]["title"]), help_text), item["task"], tasks[item["task"]], item)
               for item in help_text["tasks"]]
        words = {"customers": help_text["customers"]}
        result["topics/%s.json" % kind["id"]] = {
            "topics": own + rest({item["task"] for item in help_text["tasks"]}, words)}
    return {name: json.dumps(value, ensure_ascii=False) + "\n" for name, value in result.items()}


def main():
    parser = argparse.ArgumentParser(description="Build the industry pages of the Help Book.")
    parser.add_argument("--check", action="store_true", help="check the data and write nothing")
    parser.add_argument("--topics", type=Path, metavar="FOLDER", help="write only the topics, to this folder")
    options = parser.parse_args()
    data = load()
    problems = check(*data)
    if problems:
        print("\n".join("error: industry help: " + problem for problem in problems), file=sys.stderr)
        return 1
    built = pages(*data)
    if options.check:
        print("OK: %d pages from the industry help data." % len(built))
        return 0
    if options.topics:
        options.topics.mkdir(parents=True, exist_ok=True)
        for name, text in topics(*data).items():
            (options.topics / Path(name).name).write_text(text, encoding="utf-8")
        return 0
    for folder in ("industry", "tasks", "topics"):
        shutil.rmtree(LPROJ / folder, ignore_errors=True)
    for name, text in {**built, **topics(*data)}.items():
        path = LPROJ / name
        path.parent.mkdir(exist_ok=True)
        path.write_text(text, encoding="utf-8")
    print("Industry help built: %d pages." % len(built))
    return 0


if __name__ == "__main__":
    sys.exit(main())
