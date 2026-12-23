#!/usr/bin/env bash
# Build and start the whole production stack with throwaway secrets, then check it end to end.
# Used by CI (arm64, like the Oracle VM). Refuses to run where a real deploy/.env exists.
set -euo pipefail
cd "$(dirname "$0")"
[ ! -e .env ] && [ ! -e certs ] || { echo "deploy/.env or deploy/certs exists; not touching a real deployment" >&2; exit 1; }

export COMPOSE_PROJECT_NAME=seatlock-smoke
domain=seatlock.example.in
work="$(mktemp -d)"
finish() {
  status=$?
  if [ "$status" -ne 0 ]; then docker compose ps -a || true; docker compose logs --tail 60 || true; fi
  docker compose down -v --timeout 5 > /dev/null 2>&1 || true
  rm -rf .env certs "$work"
  exit "$status"
}
trap finish EXIT
step() { echo; echo "== $*"; }
manage() { docker compose exec -T api python manage.py "$@"; }

step "Configure from the example file"
db_password="$(openssl rand -hex 24)"; redis_password="$(openssl rand -hex 24)"
fernet_key="$(openssl rand -base64 32 | tr '+/' '-_')"
sed -e "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=$db_password|" \
    -e "s|SAME_AS_POSTGRES_PASSWORD|$db_password|" \
    -e "s|^REDIS_PASSWORD=.*|REDIS_PASSWORD=$redis_password|" \
    -e "s|SAME_AS_REDIS_PASSWORD|$redis_password|" \
    -e "s|^KAFKA_CLUSTER_ID=.*|KAFKA_CLUSTER_ID=MkU3OEVBNTcwNTJENDM2Qg|" \
    -e "s|^DJANGO_SECRET_KEY=.*|DJANGO_SECRET_KEY=$(openssl rand -hex 50)|" \
    -e "s|^ADMIN_TOTP_ENCRYPTION_KEY=.*|ADMIN_TOTP_ENCRYPTION_KEY=$fernet_key|" \
    -e "s|^BACKUP_PASSPHRASE=.*|BACKUP_PASSPHRASE=$(openssl rand -hex 24)|" \
    -e "s|^RCLONE_REMOTE=.*|RCLONE_REMOTE=$work/backups|" \
    .env.production.example > .env
mkdir certs
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=$domain" \
  -keyout certs/origin-key.pem -out certs/origin.pem 2> /dev/null

step "Build and start, following deploy/README.md"
docker compose --progress plain build > "$work/build.log" 2>&1 || { tail -n 60 "$work/build.log" >&2; exit 1; }
docker compose --progress quiet up -d --wait db redis kafka
docker compose run --rm -T api python manage.py migrate --noinput | tail -n 1
docker compose run --rm -T api python manage.py seed_reference_data
docker compose run --rm -T api python manage.py create_event_topics
docker compose --progress quiet up -d
# --wait refuses containers without a health check (scheduler, relay, consumer), so wait on these two;
# the last step checks that every container stayed up.
docker compose --progress quiet up -d --wait --wait-timeout 180 web api

web() { curl -sk --max-time 20 --resolve "$domain:443:127.0.0.1" "$@"; }

step "Pages, health and static files through Caddy"
web "https://$domain/readyz" | grep '"ready": true'
for path in /login /static/admin/css/base.css; do
  [ "$(web -o /dev/null -w '%{http_code}' "https://$domain$path")" = 200 ] || { echo "$path failed" >&2; exit 1; }
done

step "Sign-in request reaches Django with the real client IP, and it cannot be faked"
# No OTP sender is configured, so the right answer is a clean 503 after the limits have run.
web -X POST "https://$domain/api/proxy/auth/otp/request" -H "Origin: https://$domain" \
  -H 'Content-Type: application/json' -H 'CF-Connecting-IP: 6.6.6.6' -H 'X-Forwarded-For: 6.6.6.6' \
  -H 'X-Seatlock-Client-Ip: 6.6.6.6' -d '{"phone":"9000000077"}' | grep sms_unavailable
manage shell -c "
from django.core.cache import cache
from apps.accounts.abuse import subject_key
seen = {ip: cache.get('otp:ip:' + subject_key(ip)) for ip in ('172.28.0.1', '172.28.0.2', '172.28.0.10', '6.6.6.6')}
print(seen)
assert seen == {'172.28.0.1': 1, '172.28.0.2': None, '172.28.0.10': None, '6.6.6.6': None}
"

step "An event travels database -> outbox -> Kafka -> consumer -> metric"
manage shell -c "
from django.utils import timezone
from apps.accounts import abuse
for _ in range(5): abuse.record_hit('phone', '+919000000077', 'smoke_test', timezone.now())
"
for attempt in $(seq 1 30); do
  count="$(docker compose exec -T db psql -U seatlock -d seatlock -Atc "select count from events_dailymetric where name='otp_blocks'")"
  [ "$count" = 1 ] && break
  sleep 2
done
[ "$count" = 1 ] || { echo "event never reached the metric" >&2; exit 1; }
echo "otp_blocks=$count"

step "A second scheduler and a second relay are refused"
for command in run_scheduler run_outbox_relay; do
  if manage "$command" --once > "$work/out" 2>&1; then echo "second $command was allowed" >&2; exit 1; fi
  grep "Another" "$work/out"
done

step "Backup, then restore it into a scratch database"
./backup.sh
file="$(find "$work/backups" -name '*.gpg' | head -n 1)"
grep '^BACKUP_PASSPHRASE=' .env | cut -d= -f2- \
  | gpg --batch --quiet --pinentry-mode loopback --passphrase-fd 0 -d "$file" | gunzip > "$work/seatlock.dump"
docker compose exec -T db createdb -U seatlock restore_test
docker compose exec -T db pg_restore -U seatlock -d restore_test --no-owner < "$work/seatlock.dump"
restored="$(docker compose exec -T db psql -U seatlock -d restore_test -Atc "select count from events_dailymetric where name='otp_blocks'")"
[ "$restored" = 1 ] || { echo "restore lost data" >&2; exit 1; }

step "Nothing restarted or ran out of memory"
for id in $(docker compose ps -aq); do
  docker inspect -f '{{.Name}} {{.State.Status}} restarts={{.RestartCount}} oom={{.State.OOMKilled}}' "$id"
done | tee "$work/state"
healthy="$(grep -c 'running restarts=0 oom=false' "$work/state")"
[ "$healthy" = 9 ] || { echo "only $healthy of 9 containers are steady" >&2; exit 1; }
docker stats --no-stream --format '{{.Name}} {{.MemUsage}}'
echo; echo "Smoke test passed."
