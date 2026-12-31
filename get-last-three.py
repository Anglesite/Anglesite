#!/usr/bin/env python3
"""Get the photos for the last three kinds from Wikimedia Commons, with their credits.

Standard library and `sips` (macOS) only. It writes last-three/<kind>.jpg and last-three/credits.json,
and it deletes nothing but its own ".orig" files. It stops if a license is not one of the free ones.
"""
import html, json, pathlib, re, subprocess, time, urllib.parse, urllib.request

HEAD = {"User-Agent": "starter-pictures/1.0 (one-time download with credits)"}
GOOD = re.compile(r"^(cc0|public domain|pd\b|cc by( |-sa |$))", re.I)
FILES = {
    "hair-salon": "Hair salon - Arlington, MA.jpg",
    "ambulance": "Inside the Back of an Ambulance.jpg",
    "window-and-glass": "14. Window Sash Installation. (36485d7a-ad14-48cc-abb6-dba87ff3ffb8).jpg",
}
out = pathlib.Path("last-three"); out.mkdir(exist_ok=True)

def get(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers=HEAD), timeout=60) as r:
        return r.read()

text = lambda s: re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]+>", " ", s or ""))).strip()
credits = []
for kind, name in FILES.items():
    q = dict(action="query", format="json", formatversion=2, titles="File:" + name, prop="imageinfo",
             iiprop="url|size|mime|sha1|extmetadata")
    page = json.loads(get("https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode(q)))["query"]["pages"][0]
    info = page["imageinfo"][0]
    m = {k: text(v.get("value")) for k, v in info["extmetadata"].items() if isinstance(v.get("value"), str)}
    if not GOOD.match(m.get("LicenseShortName", "")):
        raise SystemExit(f"Stopped: {name} has the license {m.get('LicenseShortName')!r}")
    raw = out / (kind + ".orig")
    raw.write_bytes(get(info["url"]))
    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "85", "-Z", "2400", str(raw), "--out", str(out / (kind + ".jpg"))],
                   check=True, capture_output=True)
    raw.unlink()
    credits.append(dict(kind=kind, title=name, author=m.get("Artist", ""), credit=m.get("Credit", ""), license=m["LicenseShortName"],
                        licenseUrl=m.get("LicenseUrl", ""), source=info["descriptionurl"], description=m.get("ImageDescription", "")[:400],
                        width=info["width"], height=info["height"], sha1=info.get("sha1", "")))
    (out / "credits.json").write_text(json.dumps(credits, ensure_ascii=False, indent=1), encoding="utf-8")
    print("Done:", kind, "-", m["LicenseShortName"], flush=True)
    time.sleep(2)
