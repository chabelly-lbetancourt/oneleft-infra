#!/usr/bin/env bash
# Removes the volume mode (backend#167): drops the six <svc>_volume databases (fixed list, nothing else), deletes the
# RabbitMQ vhost "volume" and empties Redis database 1. With --with-users it also deletes the 50 volN people from the
# development Keycloak (keycloak/sync-volume-users.sh --delete, which asks again). Asks for confirmation and refuses
# while any backend container is still in volume mode. Usage: volume/drop-volume.sh [--with-users]
# (from oneleft-infra/docker, with .env)
set -euo pipefail
cd "$(dirname "$0")/.."
set -a
# shellcheck source=/dev/null # .env is local and not in the repository
source .env
set +a
# shellcheck source=volume/common.sh
source volume/common.sh

WITH_USERS=false
case "${1:-}" in
  "") ;;
  --with-users) WITH_USERS=true ;;
  *) echo "Usage: $0 [--with-users]" >&2; exit 1 ;;
esac

require_running oneleft-postgres
require_running oneleft-rabbitmq
require_running oneleft-redis

in_volume_mode=""
for svc in "${BACKEND_SERVICES[@]}"; do
  # Only the name of the variable is searched: the environment of the container is never printed
  if docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "oneleft-$svc" 2>/dev/null \
      | grep -q '^ONELEFT_SEED_VOLUME_ANCHOR='; then
    in_volume_mode="$in_volume_mode $svc"
  fi
done
if [ -n "$in_volume_mode" ]; then
  echo "Refused: these containers are in volume mode:$in_volume_mode." >&2
  echo "Go back to development first (docker compose --profile backend up -d); nothing was changed" >&2
  exit 1
fi

echo "This drops the databases$(for svc in "${VOLUME_SERVICES[@]}"; do printf ' %s' "$svc$VOLUME_SUFFIX"; done),"
echo "deletes the RabbitMQ vhost '$VOLUME_VHOST' and empties Redis database $VOLUME_REDIS_DB."
read -r -p "Type volume to go on: " answer
if [ "$answer" != volume ]; then
  echo "Cancelled; nothing was changed"
  exit 1
fi

for svc in "${VOLUME_SERVICES[@]}"; do
  db="$svc$VOLUME_SUFFIX"
  require_volume_database "$db"
  docker exec oneleft-postgres dropdb -U "$POSTGRES_USER" --if-exists "$db"
done
delete_volume_vhost
flush_volume_redis
echo "Volume databases, vhost and Redis database $VOLUME_REDIS_DB removed"

if [ "$WITH_USERS" = true ]; then
  keycloak/sync-volume-users.sh --delete
fi
