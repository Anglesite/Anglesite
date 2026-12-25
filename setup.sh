#!/bin/sh
# Test lab for Anglesite/Anglesite#1241: the site's Worker, and Caddy for TLS, on a closed Docker network.
# Usage: TEMPLATE=/path/to/anglesite/Resources/Template sh setup.sh   (run `npm ci --ignore-scripts` in TEMPLATE first)
# All keys and passwords are made here or are for this lab alone.
set -e
cd "$(dirname "$0")"; LAB=$PWD; export LAB
: "${TEMPLATE:?set TEMPLATE}"; export TEMPLATE
docker info >/dev/null 2>&1 || { (setsid dockerd >/tmp/dockerd.log 2>&1 &); sleep 5; }
docker network inspect fedi >/dev/null 2>&1 || docker network create --internal --subnet 10.77.0.0/24 --gateway 10.77.0.1 fedi
mkdir -p certs caddy/logs
if [ ! -f certs/lab.crt ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=lab CA" -addext "keyUsage=critical,keyCertSign,cRLSign" -keyout certs/ca.key -out certs/ca.crt
  openssl req -newkey rsa:2048 -nodes -subj "/CN=lab" -keyout certs/lab.key -out certs/lab.csr
  printf 'subjectAltName=DNS:my-site.test,DNS:pixelfed.test\nextendedKeyUsage=serverAuth\nauthorityKeyIdentifier=keyid\n' > certs/ext
  openssl x509 -req -in certs/lab.csr -CA certs/ca.crt -CAkey certs/ca.key -CAcreateserial -days 30 -extfile certs/ext -out certs/lab.crt
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out certs/ap.key
  openssl pkey -in certs/ap.key -pubout -out certs/ap.pub
  cat /etc/ssl/certs/ca-certificates.crt certs/ca.crt > certs/bundle.crt
  chmod 644 certs/lab.key
fi
for f in experiments.json mcp-config.json; do [ -f "$TEMPLATE/worker/$f" ] || echo "missing $TEMPLATE/worker/$f: see README"; done
grep -q my-site.test /etc/hosts || echo "10.77.0.10 my-site.test pixelfed.test" >> /etc/hosts
docker rm -f caddy >/dev/null 2>&1 || true
docker run -d --name caddy --network fedi --ip 10.77.0.10 --network-alias my-site.test --network-alias pixelfed.test \
  -v "$LAB/caddy/Caddyfile:/etc/caddy/Caddyfile:ro" -v "$LAB/certs:/certs:ro" -v "$LAB/caddy/logs:/logs" caddy:2 >/dev/null
[ -f site/pid ] && kill "$(cat site/pid)" 2>/dev/null || true
NODE_EXTRA_CA_CERTS=$LAB/certs/ca.crt nohup node site/run.mjs > site/run.log 2>&1 & echo $! > site/pid
for i in $(seq 40); do grep -q '^ready' site/run.log && break; sleep 1; done
tail -2 site/run.log
curl -s --noproxy '*' --cacert certs/ca.crt "https://my-site.test/.well-known/webfinger?resource=acct:my-site.test@my-site.test"; echo
