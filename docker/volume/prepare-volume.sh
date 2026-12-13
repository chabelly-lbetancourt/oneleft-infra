#!/usr/bin/env bash
# Prepares the volume mode (backend#167) once: the six <svc>_volume databases (PostGIS in plans_volume) and the
# RabbitMQ vhost "volume". Creates only what is missing and never deletes anything: safe to repeat. It does not start
# containers: PostgreSQL and RabbitMQ must be running (docker compose up -d).
# Usage: volume/prepare-volume.sh   (from oneleft-infra/docker, with .env)
set -euo pipefail
cd "$(dirname "$0")/.."
set -a
# shellcheck source=/dev/null # .env is local and not in the repository
source .env
set +a
# shellcheck source=volume/common.sh
source volume/common.sh

require_running oneleft-postgres
require_running oneleft-rabbitmq

created=0
existing=0
for svc in "${VOLUME_SERVICES[@]}"; do
  db="$svc$VOLUME_SUFFIX"
  require_volume_database "$db"
  if ! database_exists "$db"; then
    docker exec oneleft-postgres createdb -U "$POSTGRES_USER" "$db"
    created=$((created + 1))
  else
    existing=$((existing + 1))
  fi
done
psql_volume "plans$VOLUME_SUFFIX" "CREATE EXTENSION IF NOT EXISTS postgis" >/dev/null
echo "volume databases: $created created, $existing already there"

create_volume_vhost
echo "RabbitMQ vhost '$VOLUME_VHOST' ready for $RABBITMQ_USER"
echo "Next: keycloak/sync-volume-users.sh (once) and volume/run-volume.sh"
