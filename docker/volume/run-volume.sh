#!/usr/bin/env bash
# Starts the backend in volume mode (backend#167): 50 people and 500 plans in the <svc>_volume databases, with dates
# relative to this run. Every run takes a new anchor, so each service deletes what the previous run generated and
# generates it all again; a restart of a container keeps its anchor and regenerates nothing. Before that, it stops the
# backend, recreates the RabbitMQ vhost "volume" (no old messages with ids that repeat) and empties Redis database 1.
# Development databases, the vhost "/" and Redis database 0 are never touched. Prepare it once with
# volume/prepare-volume.sh. Usage: volume/run-volume.sh [--build]   (from oneleft-infra/docker, with .env)
set -euo pipefail
cd "$(dirname "$0")/.."
set -a
# shellcheck source=/dev/null # .env is local and not in the repository
source .env
set +a
# shellcheck source=volume/common.sh
source volume/common.sh

BUILD=()
case "${1:-}" in
  "") ;;
  --build) BUILD=(--build) ;;
  *) echo "Usage: $0 [--build]" >&2; exit 1 ;;
esac

require_running oneleft-postgres
require_running oneleft-rabbitmq
require_running oneleft-redis
for svc in "${VOLUME_SERVICES[@]}"; do
  if ! database_exists "$svc$VOLUME_SUFFIX"; then
    echo "Database $svc$VOLUME_SUFFIX is missing: run volume/prepare-volume.sh first" >&2
    exit 1
  fi
done

# Only compose.yaml here: the overlay needs the anchor, which does not exist yet
docker compose --profile backend stop "${BACKEND_SERVICES[@]}"
delete_volume_vhost
create_volume_vhost
flush_volume_redis

# The anchor comes from the clock of the Docker VM, the one the services compare with, right before starting them:
# each service only regenerates within 15 minutes of it
VOLUME_SEED_ANCHOR=$(docker exec oneleft-postgres date -u +%Y-%m-%dT%H:%M:%SZ)
if ! [[ "$VOLUME_SEED_ANCHOR" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
  echo "Unexpected clock of the Docker VM: $VOLUME_SEED_ANCHOR" >&2
  exit 1
fi
export VOLUME_SEED_ANCHOR
echo "volume anchor: $VOLUME_SEED_ANCHOR"

up_failed=0
docker compose -f compose.yaml -f compose.volume.yaml --profile backend up -d --wait ${BUILD[@]+"${BUILD[@]}"} \
  || up_failed=1

# Each service writes the anchor it applied in volume_seed_state, in the same transaction as its data
missing=""
for svc in "${VOLUME_SERVICES[@]}"; do
  applied=$(psql_volume "$svc$VOLUME_SUFFIX" \
    "SELECT anchor = '$VOLUME_SEED_ANCHOR'::timestamptz FROM volume_seed_state WHERE service = '$svc'" \
    2>/dev/null || true)
  [ "$applied" = t ] || missing="$missing $svc"
done
if [ -n "$missing" ]; then
  echo "Volume seed not applied in:$missing; see docker compose logs <service> and run volume/run-volume.sh again" >&2
  exit 1
fi
if [ "$up_failed" = 1 ]; then
  echo "The seed was applied, but some container is not healthy: see docker compose ps" >&2
  exit 1
fi
echo "Volume mode ready with anchor $VOLUME_SEED_ANCHOR: sign in as vol01@oneleft.test ... vol50@oneleft.test"
echo "Back to development: docker compose --profile backend up -d"
