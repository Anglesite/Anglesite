home=${ANGLESITE_HOME:-/opt/anglesite}; tool=$home/publish-tool; cf=$tool/node_modules/cf/bin/cf
if [ ! -x "$cf" ]; then
  new=$(mktemp -d "$home/publish-tool.XXXXXX") && tar -tf "$home/baked-node-modules.tar" | node -e '
    // cf and every package it depends on, by the lockfile the image installed from.
    const packages = require(process.argv[1]).packages;
    const installed = new Set(require("fs").readFileSync(0, "utf8").split("\n").map((path) => path.replace(/\/$/, "")));
    const found = new Set(), queue = ["node_modules/cf"];
    while (queue.length) {
      const at = queue.pop();
      if (found.has(at)) continue;
      found.add(at);
      const { dependencies, optionalDependencies, peerDependencies } = packages[at];
      for (const name in { ...dependencies, ...optionalDependencies, ...peerDependencies }) {
        for (let from = at; ; from = from.slice(0, Math.max(0, from.lastIndexOf("/node_modules/")))) {
          const path = (from && from + "/") + "node_modules/" + name;
          if (packages[path] && installed.has(path)) { queue.push(path); break; }
          if (!from) break;
        }
      }
    }
    // A nested package comes with the one it is in.
    console.log([...found].filter((path) => !path.includes("/node_modules/")).join("\n"));
  ' "$home/baked/package-lock.json" > "$new/packages" \
    && tar -xf "$home/baked-node-modules.tar" -C "$new" -T "$new/packages" && mv -T "$new" "$tool"
  if [ -n "$new" ]; then rm -rf "$new"; fi
fi
if [ ! -x "$cf" ]; then echo "Anglesite couldn't get its publish tool ready in the site's container, so nothing was sent to Cloudflare. Restarting the preview and publishing again should fix this."; exit 8; fi
