#!/bin/sh
# Pixelfed v0.15.2 beside the lab site. All passwords are for this lab alone.
set -e
cd "$(dirname "$0")"; LAB=$PWD; mkdir -p pf; IMG=ghcr.io/pixelfed/pixelfed:v0.15.2
# The one code change: Pixelfed permits only global addresses. Permit also the lab network.
docker create --name pfsrc $IMG >/dev/null; docker cp -q pfsrc:/var/www/html/app/Util/ActivityPub/Helpers.php pf/Helpers.orig.php; docker rm pfsrc >/dev/null
python3 -I - pf/Helpers.orig.php pf/Helpers.php <<'PY'
import sys
s=open(sys.argv[1]).read(); a="    public static function isPublicIp(string $ip): bool\n    {\n"
assert s.count(a)==1
open(sys.argv[2],'w').write(s.replace(a,a+"        if (str_starts_with($ip, '10.77.0.')) { return true; } // lab network only\n\n"))
PY
diff pf/Helpers.orig.php pf/Helpers.php || true
cat > pf/env <<ENV
APP_NAME=Pixelfed
APP_ENV=production
APP_KEY=base64:$(openssl rand -base64 32)
APP_DEBUG=false
APP_URL=https://pixelfed.test
APP_DOMAIN=pixelfed.test
ADMIN_DOMAIN=pixelfed.test
SESSION_DOMAIN=pixelfed.test
TRUST_PROXIES=*
OPEN_REGISTRATION=false
ENFORCE_EMAIL_VERIFICATION=false
OAUTH_ENABLED=true
OAUTH_PAT_ENABLED=true
IMAGE_DRIVER=vips
DB_CONNECTION=mysql
DB_HOST=pf-db
DB_PORT=3306
DB_DATABASE=pixelfed
DB_USERNAME=pixelfed
DB_PASSWORD=lab-db
REDIS_CLIENT=predis
REDIS_SCHEME=tcp
REDIS_HOST=pf-redis
REDIS_PORT=6379
SESSION_DRIVER=database
CACHE_STORE=redis
CACHE_DRIVER=redis
QUEUE_DRIVER=redis
BROADCAST_DRIVER=log
LOG_CHANNEL=stack
HORIZON_PREFIX=horizon-
MAIL_DRIVER=log
ACTIVITY_PUB=true
AP_REMOTE_FOLLOW=true
AP_INBOX=true
AP_OUTBOX=true
AP_SHAREDINBOX=true
SSL_MODE=off
AUTORUN_ENABLED=false
ENV
docker volume create pf-storage >/dev/null
docker run -d --name pf-db --network fedi -e MARIADB_DATABASE=pixelfed -e MARIADB_USER=pixelfed -e MARIADB_PASSWORD=lab-db -e MARIADB_ROOT_PASSWORD=lab-root mariadb:11.4 >/dev/null
docker run -d --name pf-redis --network fedi redis:7-alpine >/dev/null
V="-v pf-storage:/var/www/html/storage -v $LAB/pf/Helpers.php:/var/www/html/app/Util/ActivityPub/Helpers.php:ro -v $LAB/certs/bundle.crt:/etc/ssl/certs/ca-certificates.crt:ro"
for i in $(seq 60); do docker exec pf-db healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1 && break; sleep 1; done
docker run -d --name pixelfed --network fedi --env-file pf/env $V $IMG >/dev/null
sleep 3
A="docker exec pixelfed php artisan"
$A migrate --force > pf/migrate.log 2>&1 || { tail -30 pf/migrate.log; exit 1; }
tail -2 pf/migrate.log
$A passport:keys --force; $A storage:link || true; $A instance:actor || true
# The first user is a spare: Passport refuses a token when the user and the OAuth client have the same id (1).
docker cp -q pf-token.php pixelfed:/tmp/pf-token.php
for u in alice bob carol; do
  $A user:create --name=$u --username=$u --email=$u@pixelfed.test --password=lab-password-$u --is_admin=0 --confirm_email=1 --no-interaction | tail -1
  docker exec pixelfed php /tmp/pf-token.php $u > pf/$u.tok
done
docker run -d --name pf-horizon --network fedi --env-file pf/env $V $IMG php artisan horizon >/dev/null
docker run -d --name pf-scheduler --network fedi --env-file pf/env $V $IMG php artisan schedule:work >/dev/null
docker ps --format '{{.Names}} {{.Status}}'
