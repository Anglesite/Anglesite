import re, sys, collections
variant, path = sys.argv[1:3]
files, size, core = {}, collections.Counter(), collections.Counter()
mode = None
for raw in open(path, encoding="utf-8", errors="replace"):
    line = raw.rstrip("\n")
    if line.startswith("# "):
        mode = line; continue
    if mode == "# Object files:":
        m = re.match(r"\[\s*(\d+)\] (.*)", line)
        if m: files[int(m[1])] = m[2].rsplit("/", 1)[-1]
    elif mode and (mode.startswith("# Symbols:") or mode.startswith("# Address")):
        m = re.match(r"0x[0-9A-Fa-f]+\s+0x([0-9A-Fa-f]+)\s+\[\s*(\d+)\] (.*)", line)
        if m:
            n = int(m[1], 16); f = files.get(int(m[2]), "?"); size[f] += n
            if f.startswith("AnglesiteCore"):
                core["mcp-named" if re.search(r"3MCP|MCP(Client|Transport|Bridge)|StdioTransport", m[3]) else "other"] += n
    elif mode and mode.startswith("# Dead"):
        break
for f, n in size.most_common(60): print(f"{n:>10} {f}")
top = " ".join(f"{f}={n}" for f, n in size.most_common(25))
print(f"::notice title=modules {variant}::total={sum(size.values())} {top}")
print(f"::notice title=core {variant}::{dict(core)}")
