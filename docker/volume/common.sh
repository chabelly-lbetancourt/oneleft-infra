# shellcheck shell=bash
# Shared by the scripts of the volume mode (backend#167). Sourced, never run: the caller is in oneleft-infra/docker,
# has loaded .env (exported) and runs with set -euo pipefail. Nothing here prints a secret.

# Fixed lists: the scripts never build a database name from their input
VOLUME_SERVICES=(users plans notifications chat social reputation)
BACKEND_SERVICES=(gateway users plans notifications chat social reputation)
VOLUME_SUFFIX=_volume
VOLUME_VHOST=volume
VOLUME_REDIS_DB=1
RABBITMQ_API=http://127.0.0.1:15672/api

# Refuses (and stops the script) any database whose name does not end in _volume: the destructive steps only ever
# reach the databases of the volume mode, never the development ones
require_volume_database() {
  case "$1" in
    *"$VOLUME_SUFFIX") ;;
    *) echo "Refused: '$1' is not a *$VOLUME_SUFFIX database; nothing was changed" >&2; exit 1 ;;
  esac
}

require_running() {
  if [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" != true ]; then
    echo "$1 is not running: start the dependencies first (docker compose up -d)" >&2
    exit 1
  fi
}

psql_volume() {  # database sql: one value per line, unaligned, through the local socket of the container
  docker exec oneleft-postgres psql -U "$POSTGRES_USER" -d "$1" -v ON_ERROR_STOP=1 -tAc "$2"
}

database_exists() {
  [ "$(psql_volume postgres "SELECT 1 FROM pg_database WHERE datname = '$1'")" = 1 ]
}

# curl reads the RabbitMQ credentials from stdin as a config file, so they never appear in its arguments (ps)
rabbitmq_credentials() {
  python3 -c 'import json, os
print("user = " + json.dumps(os.environ["RABBITMQ_USER"] + ":" + os.environ["RABBITMQ_PASSWORD"], ensure_ascii=False))'
}

rabbitmq_call() {  # method path [body]: prints the HTTP status
  local body=${3:-}
  if [ -n "$body" ]; then
    rabbitmq_credentials | curl -sS --config - -o /dev/null -w '%{http_code}' -X "$1" \
      -H 'Content-Type: application/json' --data "$body" "$RABBITMQ_API$2"
  else
    rabbitmq_credentials | curl -sS --config - -o /dev/null -w '%{http_code}' -X "$1" "$RABBITMQ_API$2"
  fi
}

expect_status() {  # what status accepted...
  local what=$1 status=$2; shift 2
  for accepted in "$@"; do [ "$status" = "$accepted" ] && return 0; done
  echo "RabbitMQ answered $status to: $what" >&2
  exit 1
}

create_volume_vhost() {
  local user
  user=$(python3 -c 'import os, urllib.parse; print(urllib.parse.quote(os.environ["RABBITMQ_USER"], safe=""))')
  expect_status "create the vhost $VOLUME_VHOST" \
    "$(rabbitmq_call PUT "/vhosts/$VOLUME_VHOST" '{"description":"OneLeft volume seed (backend#167)"}')" 201 204
  expect_status "grant $RABBITMQ_USER on $VOLUME_VHOST" \
    "$(rabbitmq_call PUT "/permissions/$VOLUME_VHOST/$user" '{"configure":".*","write":".*","read":".*"}')" 201 204
}

delete_volume_vhost() {
  expect_status "delete the vhost $VOLUME_VHOST" "$(rabbitmq_call DELETE "/vhosts/$VOLUME_VHOST")" 204 404
}

flush_volume_redis() {
  if [ "$VOLUME_REDIS_DB" = 0 ]; then echo "Refused: Redis database 0 belongs to development" >&2; exit 1; fi
  docker exec oneleft-redis redis-cli -n "$VOLUME_REDIS_DB" FLUSHDB >/dev/null
}
