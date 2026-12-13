#!/usr/bin/env bash
# Adds to the development Keycloak the 50 people of the volume mode (backend#167) from oneleft-volume-users.json,
# written by the generator of oneleft-backend with fixed ids, and gives them the test password VOLUME_USERS_PASSWORD
# of .env. Existing users keep their id and get the names and email of the file again. Safe to repeat.
# --delete removes those 50 users (by id, nobody else) after a confirmation.
# No secret goes in the arguments of a process: curl reads the bodies from stdin and the bearer token from a config
# file descriptor. Only counts are printed. Development only.
# Usage: keycloak/sync-volume-users.sh [--delete]   (from oneleft-infra/docker, with .env)
set -euo pipefail
cd "$(dirname "$0")/.."
set -a
# shellcheck source=/dev/null # .env is local and not in the repository
source .env
set +a
KC=http://localhost:8180
FILE=keycloak/oneleft-volume-users.json

DELETE=false
case "${1:-}" in
  "") : "${VOLUME_USERS_PASSWORD:?Set VOLUME_USERS_PASSWORD in .env}" ;;
  --delete) DELETE=true ;;
  *) echo "Usage: $0 [--delete]" >&2; exit 1 ;;
esac
python3 keycloak/check-volume-users.py "$FILE" >/dev/null

admin_token() {
  python3 -c 'import os, urllib.parse
print(urllib.parse.urlencode({"grant_type": "password", "client_id": "admin-cli",
    "username": os.environ["KEYCLOAK_ADMIN"], "password": os.environ["KEYCLOAK_ADMIN_PASSWORD"]}), end="")' \
    | curl -sS -f -X POST "$KC/realms/master/protocol/openid-connect/token" --data-binary @- \
    | python3 -c 'import json, sys; print(json.load(sys.stdin)["access_token"])'
}

kc() {  # method path [curl options]: a call to the admin API of the oneleft realm
  curl -sS --config <(printf 'header = "Authorization: Bearer %s"\n' "$TOKEN") -X "$1" \
    -H 'Content-Type: application/json' "${@:3}" "$KC/admin/realms/oneleft$2"
}

user_ids() {
  python3 -c 'import json, sys
for user in json.load(open(sys.argv[1], encoding="utf-8"))["users"]: print(user["id"])' "$FILE"
}

if [ "$DELETE" = true ]; then
  read -r -p "Type volume to delete the 50 volN@oneleft.test users from the development Keycloak: " answer
  if [ "$answer" != volume ]; then echo "Cancelled; nothing was changed"; exit 1; fi
  TOKEN=$(admin_token)
  deleted=0; absent=0
  while read -r id; do
    case "$(kc DELETE "/users/$id" -o /dev/null -w '%{http_code}')" in
      204) deleted=$((deleted + 1)) ;;
      404) absent=$((absent + 1)) ;;
      *) echo "Keycloak did not delete the volume user $id" >&2; exit 1 ;;
    esac
  done < <(user_ids)
  echo "volume users: $deleted deleted, $absent were not there"
  exit 0
fi

# The access tokens of admin-cli are short-lived: a new one for each step
TOKEN=$(admin_token)
python3 -c 'import json, sys
users = json.load(open(sys.argv[1], encoding="utf-8"))["users"]
print(json.dumps({"ifResourceExists": "SKIP", "users": users}))' "$FILE" \
  | kc POST /partialImport -f --data-binary @- \
  | python3 -c 'import json, sys; r = json.load(sys.stdin)
print("volume users:", r.get("added", 0), "added,", r.get("skipped", 0), "already there")'

# SKIP leaves the users that already existed as they were: their names and email come from the file again
TOKEN=$(admin_token)
updated=0
while IFS=$'\t' read -r id body; do
  printf '%s' "$body" | kc PUT "/users/$id" -f -o /dev/null --data-binary @-
  python3 -c 'import json, os
print(json.dumps({"type": "password", "value": os.environ["VOLUME_USERS_PASSWORD"], "temporary": False}))' \
    | kc PUT "/users/$id/reset-password" -f -o /dev/null --data-binary @-
  updated=$((updated + 1))
done < <(python3 -c 'import json, sys
for user in json.load(open(sys.argv[1], encoding="utf-8"))["users"]:
    fields = {key: user[key] for key in ("firstName", "lastName", "email", "emailVerified")}
    print(user["id"], json.dumps(fields, ensure_ascii=False), sep="\t")' "$FILE")
if [ "$updated" != "$(user_ids | wc -l | tr -d ' ')" ]; then
  echo "Only $updated volume users were updated: run the script again" >&2
  exit 1
fi
echo "volume users: $updated with the names of the file and the test password"

# Reads the 50 back and fails if any of them does not match the file
TOKEN=$(admin_token)
VERIFY='import json, sys
expected = {user["id"]: user for user in json.load(open(sys.argv[1], encoding="utf-8"))["users"]}
wrong = set(expected)
for line in sys.stdin:
    user_id, _, body = line.rstrip("\n").partition("\t")
    found = json.loads(body) if body else {}
    if all(found.get(key) == expected[user_id][key] for key in ("firstName", "lastName", "email", "emailVerified")):
        wrong.discard(user_id)
if wrong:
    sys.exit(f"{len(wrong)} volume users do not match {sys.argv[1]} in Keycloak")
print("volume users: the", len(expected), "match the file")'
while read -r id; do
  printf '%s\t' "$id"
  kc GET "/users/$id" | tr -d '\n'
  echo
done < <(user_ids) | python3 -c "$VERIFY" "$FILE"
