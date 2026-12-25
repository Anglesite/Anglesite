#!/bin/sh
# restart-site.sh <cavage|shipped> [fresh]
cd "$(dirname "$0")"; export LAB=$PWD TEMPLATE; kill "$(cat site/pid)" 2>/dev/null; sleep 1
[ "$2" = fresh ] && { mv site/state "site/state-$(date +%s)"; rm -f site/*.tok; }
[ "$1" = cavage ] && export FORCE_CAVAGE=1
NODE_EXTRA_CA_CERTS=$LAB/certs/ca.crt nohup node site/run.mjs > site/run.log 2>&1 & echo $! > site/pid
for i in $(seq 60); do grep -q '^ready' site/run.log && break; sleep 0.5; done; grep -E 'cavage|^ready' site/run.log
