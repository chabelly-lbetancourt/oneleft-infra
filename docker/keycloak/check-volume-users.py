#!/usr/bin/env python3
"""Checks keycloak/oneleft-volume-users.json, the 50 people of the volume mode (backend#167).

The file is written by the generator of oneleft-backend (generate.py --keycloak-out) and never by hand. Standard
library only and no .env, so the CI can run it. Usage: keycloak/check-volume-users.py [file]
"""
import hashlib
import json
import re
import sys
import uuid
from pathlib import Path

DEFAULT_FILE = Path(__file__).with_name("oneleft-volume-users.json")
FORMAT = "oneleft-volume-seed-keycloak"
VERSION = 1
PEOPLE = 50
MAX_FULL_NAME = 50
FIELDS = {"id", "username", "email", "firstName", "lastName", "enabled", "emailVerified", "realmRoles"}
WORLD_HASH = re.compile(r"^[0-9a-f]{64}$")


def person_id(number: int) -> str:
    """Same as Java UUID.nameUUIDFromBytes: MD5 of the name, version 3, without a namespace (not uuid.uuid3)."""
    name = f"oneleft:volume:person:{number:02d}"
    return str(uuid.UUID(bytes=hashlib.md5(name.encode("utf-8")).digest(), version=3))


def user_errors(number: int, user: dict) -> list[str]:
    where = f"user {number:02d}"
    email = f"vol{number:02d}@oneleft.test"
    errors = []
    if set(user) != FIELDS:
        errors.append(f"{where}: fields {sorted(set(user) ^ FIELDS)} are missing or not allowed")
    if user.get("id") != person_id(number):
        errors.append(f"{where}: id must be {person_id(number)}")
    if user.get("username") != email or user.get("email") != email:
        errors.append(f"{where}: username and email must be {email}")
    if user.get("enabled") is not True or user.get("emailVerified") is not True:
        errors.append(f"{where}: enabled and emailVerified must be true")
    if user.get("realmRoles") != ["user"]:
        errors.append(f"{where}: realmRoles must be [\"user\"]")
    first, last = user.get("firstName"), user.get("lastName")
    if not isinstance(first, str) or not first.strip() or not isinstance(last, str) or not last.strip():
        errors.append(f"{where}: firstName and lastName must not be blank")
    elif len(f"{first} {last}") > MAX_FULL_NAME:
        errors.append(f"{where}: the full name is longer than {MAX_FULL_NAME} characters")
    return errors


def file_errors(document: object) -> list[str]:
    if not isinstance(document, dict):
        return ["the file must hold a JSON object"]
    errors = []
    if document.get("format") != FORMAT or document.get("version") != VERSION:
        errors.append(f"format must be {FORMAT} and version {VERSION}")
    if not isinstance(document.get("worldHash"), str) or not WORLD_HASH.match(document["worldHash"]):
        errors.append("worldHash must be 64 lower-case hexadecimal characters")
    users = document.get("users")
    if not isinstance(users, list) or len(users) != PEOPLE:
        return [*errors, f"users must be a list of {PEOPLE}"]
    for number, user in enumerate(users, start=1):
        errors.extend(user_errors(number, user) if isinstance(user, dict) else [f"user {number:02d}: not an object"])
    return errors


def main(argv: list[str]) -> int:
    path = Path(argv[1]) if len(argv) > 1 else DEFAULT_FILE
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        print(f"{path}: cannot be read: {error}", file=sys.stderr)
        return 1
    errors = file_errors(document)
    for error in errors:
        print(f"{path}: {error}", file=sys.stderr)
    if not errors:
        print(f"{path}: {PEOPLE} volume users, worldHash {document['worldHash'][:8]}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
