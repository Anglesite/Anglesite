#!/usr/bin/env python3
"""Get the pictures in list.tsv from Wikimedia Commons, with their credits.

Only public domain, CC0, CC BY and CC BY-SA. Standard library only; `sips` (macOS) makes the web size.
Writes pictures/<kind>-<n>.jpg and pictures/credits.json in the current folder. It deletes nothing.
"""
import csv, html, json, pathlib, re, subprocess, time, urllib.parse, urllib.request

API = "https://commons.wikimedia.org/w/api.php?"
HEAD = {"User-Agent": "starter-pictures/1.0 (one-time download with credits)"}
GOOD = re.compile(r"^(cc0|public domain|pd\b|pdm|no restrictions|cc by( |-sa |$))", re.I)
KEEP = 2  # pictures for each kind
out = pathlib.Path("pictures"); out.mkdir(exist_ok=True)

def get(url):
    for wait in (0, 5, 20, 60):
        time.sleep(wait)
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=HEAD), timeout=60) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503): raise
    raise RuntimeError("Commons is busy: " + url)

text = lambda s: re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", s or ""))).strip()
rows = [(k, f.split("|")) for k, f in csv.reader(open("list.tsv", encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE)]
credits, skipped = [], []
for kind, files in rows:
    n = 0
    for f in files:
        if n == KEEP: break
        q = dict(action="query", format="json", formatversion=2, redirects=1, titles="File:" + f, prop="imageinfo|categories",
                 cllimit="max", iiprop="url|size|mime|extmetadata", iiurlwidth=960)
        page = json.loads(get(API + urllib.parse.urlencode(q)))["query"]["pages"][0]
        info = (page.get("imageinfo") or [None])[0]
        if not info: skipped.append([kind, f, "not found"]); continue
        m = {k: text(v.get("value")) for k, v in info["extmetadata"].items() if isinstance(v.get("value"), str)}
        lic, cats = m.get("LicenseShortName", ""), " ".join(c["title"] for c in page.get("categories", []))
        why = (not GOOD.match(lic) and "license " + lic) or (re.search(r"AI[- ]generated|DALL|Midjourney|Stable Diffusion", cats) and "AI") \
            or (info["width"] < 800 and "small") or (not info["mime"].startswith("image/") and info["mime"])
        if why: skipped.append([kind, f, why]); continue
        n += 1
        name = re.sub(r"[^a-z0-9]+", "-", kind.lower().replace("é", "e")).strip("-") + f"-{n}"
        raw = out / (name + ".orig"); raw.write_bytes(get(info.get("thumburl") or info["url"]))
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "68", "-Z", "1000", str(raw), "--out", str(out / (name + ".jpg"))],
                       check=True, capture_output=True)
        raw.unlink()
        credits.append(dict(kind=kind, file=name + ".jpg", title=f, author=m.get("Artist", ""), credit=m.get("Credit", ""), license=lic,
                            licenseUrl=m.get("LicenseUrl", ""), source=info["descriptionurl"], description=m.get("ImageDescription", "")[:400],
                            width=info["width"], height=info["height"], sha1=page.get("sha1", "")))
        time.sleep(1)
(out / "credits.json").write_text(json.dumps(dict(pictures=credits, skipped=skipped), ensure_ascii=False, indent=1), encoding="utf-8")
print(len(credits), "pictures,", len(skipped), "skipped,", len({k for k, _ in rows} - {c["kind"] for c in credits}), "kinds with none")
