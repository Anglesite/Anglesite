#!/usr/bin/env bash
# Checks the user-facing texts of the Mac app in the code, and the String Catalogs of the repo.
#
# The texts are the string literals in Sources/AnglesiteApp. Sources/AnglesiteApp/Localizable.xcstrings
# is where their translations live. A pull request doesn't add its texts to that file: when each one
# did, most of them conflicted with each other (CONTRIBUTING.md, "Leave the String Catalogs alone").
# So this script doesn't ask for a text to be in the catalog. It reads the texts in the code.
#
# This is a static, heuristic check (not a real extraction): it scans Sources/AnglesiteApp for
# common SwiftUI call sites whose first positional argument is a LocalizedStringKey-typed string
# literal (see CALL_NAMES and MODIFIER_NAMES below) plus explicit String(localized:),
# LocalizedStringKey(...) and LocalizedStringResource calls. It does NOT type-check call sites (so a
# same-named local type/function would false-positive) and does NOT catch every extraction vector
# Xcode recognizes (e.g. a custom view whose init parameter happens to be typed
# LocalizedStringKey). It also only recognizes standard double-quoted literals, not multi-line
# (`"""..."""`) or raw (`#"..."#`) ones. Treat a pass here as necessary, not sufficient. What it
# can't see in the code, it sees in the catalog later, and then it prints a warning (see "First").
#
# First, it lints the texts for owner-surface vocabulary the product direction forbids
# (#1963, decision D1 in docs/specs/2026-09-08-product-direction-review-decisions.md): git,
# commit, push, branch, SHA, packfile, bundle, npm, semver, package.json, wrangler, MCP,
# "dev server", Astro, `.git`/`.json`/`.toml` file names, `Source/`/`Config/` layout, and exit
# codes (see OWNER_VOCABULARY below). The Debug pane (Sources/AnglesiteApp/DebugPaneView*.swift) is
# exempt - that surface is for developers by definition. Reviewed exceptions live one per line in
# scripts/lib/owner-vocabulary-allowlist.txt (the exact text as a catalog key, so `%@` for an
# interpolation; `#` comments and blank lines ignored). An allowlist entry that is in neither the code
# nor the catalog is reported as a warning so the list can be pruned, not as a failure.
# A catalog key with such a word that the code scan did not find is a warning too. It isn't a failure,
# because the pull request that fails would be the one that collects the texts, not the one that wrote it.
#
# Second, it flags model-layer error/status properties (see ERROR_PROPERTY_NAMES below)
# assigned a bare string literal instead of going through `String(localized:)` — that shape has
# no SwiftUI call site for either Xcode's real extractor or the checks above to see, so it
# silently ships untranslated (#1800, #1852).
#
# Third, it flags a key that is two times in one object of any committed *.xcstrings, which is what a
# merge of two changes that add the same key can leave. JSON readers keep only the last one, so a
# translation or a comment on the other is lost with no error.
#
# Fourth, in the CI run of a pull request, scripts/check-catalog-edits.py makes sure that the pull
# request changes only translations in a catalog.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"

sources_root="Sources/AnglesiteApp"
catalog="$sources_root/Localizable.xcstrings"

allowlist="scripts/lib/owner-vocabulary-allowlist.txt"

if [[ ! -f "$catalog" ]]; then
  echo "error: $catalog not found." >&2
  exit 1
fi

# Both checks run, so that one failure doesn't hide the other.
status=0
python3 "$script_dir/check-catalog-edits.py" || status=1

python3 - "$sources_root" "$catalog" "$allowlist" <<'PY' || status=1
import json
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

sources_root, catalog_path, allowlist_path = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])

with open(catalog_path, encoding="utf-8") as f:
    catalog_keys = set(json.load(f)["strings"].keys())


class CatalogObject(dict):
    """A JSON object that remembers which keys it had two or more times."""

    def __init__(self, pairs):
        super().__init__(pairs)
        counts = Counter(key for key, _value in pairs)
        self.repeats = [key for key, count in counts.items() if count > 1]


def repeated_paths(obj, path=()):
    for key in obj.repeats:
        yield path + (key,)
    for key, value in obj.items():
        if isinstance(value, CatalogObject):
            yield from repeated_paths(value, path + (key,))


# Each catalog of the repo: the one above, and those of the other targets.
tracked = subprocess.run(
    ["git", "ls-files", "-z", "--", "*.xcstrings"], check=True, capture_output=True, text=True
).stdout.split("\0")
repeated_keys = []
for path in sorted({str(catalog_path), *filter(None, tracked)}):
    if Path(path).exists():
        with open(path, encoding="utf-8") as f:
            catalog = json.load(f, object_pairs_hook=CatalogObject)
        repeated_keys += [(path, where) for where in repeated_paths(catalog)]

# First-positional-argument call sites whose parameter is LocalizedStringKey in stock SwiftUI.
CALL_NAMES = [
    "Text", "Button", "Label", "Toggle", "TextField", "SecureField",
    "Menu", "Section", "Picker", "GroupBox", "ContentUnavailableView",
    "Link", "LabeledContent", "DisclosureGroup", "ProgressView", "DatePicker", "Stepper",
    "ColorPicker", "CommandMenu", "Window", "WindowGroup",
    # The app's own status message view (#2294); its literal init takes a LocalizedStringKey.
    "StatusLabel",
]
# The same, for view modifiers.
MODIFIER_NAMES = [
    "accessibilityLabel", "accessibilityHint", "accessibilityValue", "help", "alert",
    "confirmationDialog", "navigationTitle", "navigationSubtitle",
]
# These only match up to and including the opening quote - the scanner below (which
# understands nested string literals inside `\(...)` interpolations, e.g.
# `\(x.joined(separator: ", "))`) finds the true end of the literal.
TEXT_PATTERNS = [
    re.compile(r'\b(?:' + "|".join(CALL_NAMES) + r')\(\s*"'),
    re.compile(r'\.(?:' + "|".join(MODIFIER_NAMES) + r')\(\s*"'),
    re.compile(r'\bString\(\s*localized:\s*"'),
    re.compile(r'\bLocalizedStringKey\(\s*"'),
    re.compile(r'\bLocalizedStringResource(?:\(\s*|\s*=\s*)"'),
]

# Model-layer error/status properties assigned a bare string literal instead of
# String(localized: "...") are invisible to every pattern above (they're not one of the
# recognized call sites, and Xcode's real extractor never sees them either) - so they ship
# untranslated the moment a second locale lands (#1800). This list is deliberately just the
# handful of property names audited so far, not a general "*Error" heuristic - matching on name
# suffix alone would also flag every other similarly-named error property that hasn't been
# migrated yet, which would fail this check for code no current change touches. Extend this list
# deliberately as more properties are migrated (#1800 added the first batch, #1852 the second).
ERROR_PROPERTY_NAMES = [
    "errorMessage", "lastError", "loadError", "saveError", "renameError",
    "licenseGateError", "workerNameConflictError", "redirectsError", "utmCodesError",
    "licensingError", "langError", "mtaStsError", "securityReportingError", "deleteError",
    "redirectSaveError", "contentActionError",
]
BARE_ERROR_ASSIGN_PATTERN = re.compile(r'\b(?:' + "|".join(ERROR_PROPERTY_NAMES) + r')\s*=\s*"')

# Xcode's extractor turns each interpolation (`\(expr)`) into a format specifier: %@, %lld, %ld, %d,
# %f, %u, or a positional variant (%1$@ etc.), chosen from the type of the expression. This script
# can't type-check, so it matches any of them.
FORMAT_SPEC = r"%(?:[0-9]+\$)?[a-zA-Z@]+"

# Owner-surface vocabulary the primary UI must not use (#1963, D1). Word-bounded and
# case-insensitive; the file-name/layout entries deliberately match the extension or trailing
# slash so "anglesite.json" and "Source/" are caught but "JSON feed" or "source code" are not.
OWNER_VOCABULARY = re.compile(
    r"\bgit\b|\bcommit(?:s|ted|ting)?\b|\bpush(?:es|ed|ing)?\b|\bpull(?:s|ed|ing)?\b"
    r"|\bbranch(?:es)?\b|\bSHA\b|packfile|\bbundles?\b|\bnpm\b|\bsemver\b|package\.json"
    r"|\bwrangler\b|\bMCP\b|\bdev[ -]server\b|\bAstro\b|\.git\b|\.json\b|\.toml\b"
    r"|\bSource/|\bConfig/|\bexit code\b|\(exit ",
    re.IGNORECASE,
)
# The Debug pane is a developer surface - every key whose call sites are all in these files
# is exempt (matched against the pane's own string literals, interpolations and all).
DEBUG_PANE_GLOB = "DebugPaneView*.swift"

ESCAPES = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "'": "'", "0": "\0"}


def scan_literal(text, start):
    """text[start] is the character right after a string literal's opening quote.
    Returns (tokens, end_index): end_index is the closing quote's index, and tokens
    alternates ('text', decoded_str) / ('interp', raw_expr_str). Recurses into nested
    string literals inside `\\(...)` interpolations so an embedded quote (e.g.
    `\\(x.joined(separator: ", "))`) doesn't end the outer literal early."""
    tokens, buf, i, n = [], [], start, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            tokens.append(("text", "".join(buf)))
            return tokens, i
        if c == "\\" and i + 1 < n:
            nc = text[i + 1]
            if nc == "(":
                tokens.append(("text", "".join(buf)))
                buf = []
                expr, after = scan_interpolation(text, i + 2)
                tokens.append(("interp", expr))
                i = after
                continue
            if nc == "u" and i + 2 < n and text[i + 2] == "{":
                close = text.find("}", i + 3)
                if close != -1:
                    try:
                        buf.append(chr(int(text[i + 3 : close], 16)))
                        i = close + 1
                        continue
                    except ValueError:
                        pass
            if nc in ESCAPES:
                buf.append(ESCAPES[nc])
                i += 2
                continue
            # Unrecognized escape - best effort, keep the backslash literally.
            buf.append(c)
            i += 1
            continue
        buf.append(c)
        i += 1
    # Unterminated literal (shouldn't happen in valid Swift) - return what we have.
    tokens.append(("text", "".join(buf)))
    return tokens, n


def scan_interpolation(text, start):
    """text[start] is the character right after `\\(`. Returns (raw_expr, index_after_close_paren)."""
    depth, i, n = 1, start, len(text)
    while i < n:
        c = text[i]
        if c == '"':
            _tokens, end = scan_literal(text, i + 1)
            i = end + 1
            continue
        if c == "(":
            depth += 1
            i += 1
            continue
        if c == ")":
            depth -= 1
            i += 1
            if depth == 0:
                return text[start : i - 1], i
            continue
        if c == "\\" and i + 1 < n:
            i += 2
            continue
        i += 1
    return text[start:i], i


def render(tokens):
    """Best-effort human-readable reconstruction of a token list, for error messages."""
    return "".join(val if kind == "text" else f"\\({val})" for kind, val in tokens)


def is_empty(tokens):
    return all(kind == "text" and not val for kind, val in tokens)


def key_pattern(tokens):
    """Matches the catalog key of a literal."""
    if not any(kind == "interp" for kind, _ in tokens):
        return re.compile(re.escape("".join(val for _, val in tokens)))
    # A string with interpolation is extracted as a format string, so any literal `%`
    # in the text portions is escaped to `%%` in the catalog key.
    return re.compile("".join(
        re.escape(val.replace("%", "%%")) if kind == "text" else FORMAT_SPEC for kind, val in tokens))


allowlisted = set()
if allowlist_path.exists():
    for raw in allowlist_path.read_text(encoding="utf-8").splitlines():
        line = raw.rstrip("\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        allowlisted.add(line)

vocabulary_hits = []
bare_assignments = []
# What the scan saw with a forbidden word, reviewed or not: a catalog key that one of these matches
# needs no second message.
seen = []
in_code = set()  # the allowlist entries that the code still has
for path in sorted(sources_root.rglob("*.swift")):
    is_debug_pane_file = path.match(DEBUG_PANE_GLOB)
    text = path.read_text(encoding="utf-8")
    for pattern in TEXT_PATTERNS:
        for m in pattern.finditer(text):
            tokens, _end = scan_literal(text, m.end())
            # Each part by itself: a word can't go across an interpolation, and the code inside one
            # is not shown to the owner.
            word = next((hit for kind, val in tokens if kind == "text" and (hit := OWNER_VOCABULARY.search(val))), None)
            if word is None:
                continue
            key = key_pattern(tokens)
            seen.append(key)
            reviewed = {entry for entry in allowlisted if key.fullmatch(entry)}
            in_code |= reviewed
            if not reviewed and not is_debug_pane_file:
                line = text.count("\n", 0, m.start()) + 1
                vocabulary_hits.append((str(path), line, word.group(0), render(tokens)))
    for m in BARE_ERROR_ASSIGN_PATTERN.finditer(text):
        tokens, _end = scan_literal(text, m.end())
        if is_empty(tokens):
            continue
        line = text.count("\n", 0, m.start()) + 1
        bare_assignments.append((str(path), line, render(tokens)))

unseen_keys = [
    (key, m.group(0)) for key in sorted(catalog_keys)
    if (m := OWNER_VOCABULARY.search(key)) and key not in allowlisted
    and not any(pattern.fullmatch(key) for pattern in seen)
]
stale_allowlist = sorted(allowlisted - in_code - catalog_keys)

had_error = False

if repeated_keys:
    had_error = True
    print(f"error: {len(repeated_keys)} key(s) are two or more times in the same place:", file=sys.stderr)
    for path, where in repeated_keys:
        print(f"  {path}: {' > '.join(json.dumps(key, ensure_ascii=False) for key in where)}", file=sys.stderr)
    print("\nKeep one of them, with its comment and its translations.", file=sys.stderr)

if bare_assignments:
    had_error = True
    bare_assignments.sort()
    print(
        f"error: {len(bare_assignments)} assignment(s) in {sources_root} give "
        + "/".join(ERROR_PROPERTY_NAMES)
        + " a bare string literal instead of String(localized: \"...\") (#1800, #1852):",
        file=sys.stderr,
    )
    for path, line, raw in bare_assignments:
        print(f"  {path}:{line}: \"{raw}\"", file=sys.stderr)
    print(
        "\nWrap the literal in String(localized: \"...\") so Xcode's extractor - and this "
        "script's own checks above - can see it.",
        file=sys.stderr,
    )

if vocabulary_hits:
    had_error = True
    print(
        f"error: {len(vocabulary_hits)} text(s) in {sources_root} use git/npm/wrangler/MCP/file-layout "
        "vocabulary on the owner-facing surface (#1963, decision D1):",
        file=sys.stderr,
    )
    for path, line, word, raw in sorted(vocabulary_hits):
        print(f"  {path}:{line}: {word!r} in \"{raw}\"", file=sys.stderr)
    print(
        "\nRewrite the string in owner terms (what happened to the site, never git/npm/file "
        "layout) and keep the technical detail under a Details disclosure or in the Debug pane. "
        f"A reviewed exception goes in {allowlist_path}, one exact catalog key per line (%@ or %lld for "
        "an interpolation).",
        file=sys.stderr,
    )

if unseen_keys:
    print(
        f"warning: {len(unseen_keys)} {catalog_path} key(s) use the same vocabulary, in code that this "
        "script can't read as a text. Rewrite the text in the code:",
        file=sys.stderr,
    )
    for key, word in unseen_keys:
        print(f"  {word!r} in {json.dumps(key, ensure_ascii=False)}", file=sys.stderr)

if stale_allowlist:
    print(
        f"warning: {len(stale_allowlist)} {allowlist_path} entr{'y' if len(stale_allowlist) == 1 else 'ies'} "
        "no longer match any text - prune:",
        file=sys.stderr,
    )
    for entry in stale_allowlist:
        print(f"  {json.dumps(entry, ensure_ascii=False)}", file=sys.stderr)

if had_error:
    sys.exit(1)

print(
    f"✓ no text in {sources_root} uses owner-surface vocabulary outside {allowlist_path} or the Debug pane, "
    "no error property gets a bare string, and no catalog has a key two times."
)
PY
exit "$status"
