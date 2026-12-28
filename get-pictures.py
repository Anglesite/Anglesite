#!/usr/bin/env python3
"""Get the pictures in list.tsv from Wikimedia Commons, with their credits.

Only public domain, CC0, CC BY and CC BY-SA. Standard library only; `sips` (macOS) makes the web size.
Writes pictures/<kind>-<n>.jpg and pictures/credits.json in the current folder. It deletes nothing
but its own ".orig" files. Safe to run again: it keeps the pictures that it has a record of and gets only the rest.
"""
import csv, html, http.client, json, pathlib, re, subprocess, time, urllib.error, urllib.parse, urllib.request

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
            if e.code not in (429, 500, 502, 503, 504): raise
        except (OSError, http.client.HTTPException) as e:  # a timeout or a lost connection
            print("Trying again:", e, flush=True)
    raise RuntimeError("Commons did not answer: " + url)

def save():
    new = {c["file"] for c in credits}
    t = out / "credits.tmp"
    t.write_text(json.dumps(dict(pictures=credits + [c for c in old if c["kind"] not in done and c["file"] not in new], skipped=skipped), ensure_ascii=False, indent=1), encoding="utf-8")
    t.replace(out / "credits.json")

text = lambda s: re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", s or ""))).strip()
rows = [(k, f.split("|")) for k, f in csv.reader(open("list.tsv", encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE)]
credits, skipped, silent, done = [], [], 0, set()
old = json.loads((out / "credits.json").read_text(encoding="utf-8"))["pictures"] if (out / "credits.json").exists() else []
have = {(c["file"], c["title"]) for c in old}
for kind, files in rows:
    n = 0
    for f in files:
        if n == KEEP: break
        q = dict(action="query", format="json", formatversion=2, redirects=1, titles="File:" + f, prop="imageinfo|categories",
                 cllimit="max", iiprop="url|size|mime|sha1|extmetadata", iiurlwidth=960)
        try:
            page = json.loads(get(API + urllib.parse.urlencode(q)))["query"]["pages"][0]
        except RuntimeError:
            skipped.append([kind, f, "no answer"]); silent += 1
            if silent > 5: save(); raise SystemExit("Stopped: Commons does not answer. Run this again later.")
            continue
        info = (page.get("imageinfo") or [None])[0]
        if not info: skipped.append([kind, f, "not found"]); continue
        m = {k: text(v.get("value")) for k, v in info["extmetadata"].items() if isinstance(v.get("value"), str)}
        lic, cats = m.get("LicenseShortName", ""), " ".join(c["title"] for c in page.get("categories", []))
        why = (not GOOD.match(lic) and "license " + lic) or (re.search(r"AI[- ]generated|DALL|Midjourney|Stable Diffusion", cats) and "AI") \
            or (info["width"] < 800 and "small") or (not info["mime"].startswith("image/") and info["mime"])
        if why: skipped.append([kind, f, why]); continue
        n += 1
        name = re.sub(r"[^a-z0-9]+", "-", kind.lower().replace("é", "e")).strip("-") + f"-{n}"
        jpg = out / (name + ".jpg")
        if not (jpg.exists() and (jpg.name, f) in have):  # a picture with no record is downloaded again
            raw = out / (name + ".orig")
            try:
                raw.write_bytes(get(info.get("thumburl") or info["url"]))
            except RuntimeError:
                n -= 1; skipped.append([kind, f, "no answer"]); silent += 1; continue
            subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "68", "-Z", "1000", str(raw), "--out", str(jpg)],
                           check=True, capture_output=True)
            raw.unlink()
        credits.append(dict(kind=kind, file=name + ".jpg", title=f, author=m.get("Artist", ""), credit=m.get("Credit", ""), license=lic,
                            licenseUrl=m.get("LicenseUrl", ""), source=info["descriptionurl"], description=m.get("ImageDescription", "")[:400],
                            width=info["width"], height=info["height"], sha1=info.get("sha1", "")))
        save(); time.sleep(1)  # the record goes with each picture
    done.add(kind); save()
print(len(credits), "pictures,", len(skipped), "skipped,", len({k for k, _ in rows} - {c["kind"] for c in credits}), "kinds with none")
