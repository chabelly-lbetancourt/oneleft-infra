"""Unit tests of check-volume-users.py (backend#167). Standard library only: the CI does not need the generated file.

Run from docker/: python3 -m unittest discover -s keycloak -p 'test_check_volume_users.py'
"""
import contextlib
import importlib.util
import io
import json
import tempfile
import unittest
from pathlib import Path

_SPEC = importlib.util.spec_from_file_location("check_volume_users", Path(__file__).with_name("check-volume-users.py"))
check = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(check)

# Java UUID.nameUUIDFromBytes("oneleft:volume:person:07"), the value the backend seeder stores for person 07
PERSON_07_ID = "407d37aa-31f7-38f1-93b1-47f38c2fead3"


def valid_user(number: int) -> dict:
    email = f"vol{number:02d}@oneleft.test"
    return {"id": check.person_id(number), "username": email, "email": email, "firstName": "Vol",
            "lastName": f"Person {number:02d}", "enabled": True, "emailVerified": True, "realmRoles": ["user"]}


def valid_document() -> dict:
    users = [valid_user(number) for number in range(1, check.PEOPLE + 1)]
    return {"format": check.FORMAT, "version": check.VERSION, "worldHash": "a" * 64, "users": users}


class PersonIdTest(unittest.TestCase):

    def test_person_07_matches_java_name_uuid(self):
        self.assertEqual(PERSON_07_ID, check.person_id(7))


class FileErrorsTest(unittest.TestCase):

    def assert_error(self, document: object, fragment: str):
        errors = check.file_errors(document)
        self.assertTrue(any(fragment in error for error in errors), errors)

    def test_valid_document_passes(self):
        self.assertEqual([], check.file_errors(valid_document()))

    def test_not_an_object(self):
        self.assert_error([], "JSON object")

    def test_49_users(self):
        document = valid_document()
        document["users"].pop()
        self.assert_error(document, f"list of {check.PEOPLE}")

    def test_extra_field_credentials(self):
        document = valid_document()
        document["users"][0]["credentials"] = [{"type": "password", "value": "not-a-secret"}]
        self.assert_error(document, "user 01: fields ['credentials']")

    def test_extra_field_required_actions(self):
        document = valid_document()
        document["users"][1]["requiredActions"] = ["UPDATE_PASSWORD"]
        self.assert_error(document, "user 02: fields ['requiredActions']")

    def test_wrong_id(self):
        document = valid_document()
        document["users"][2]["id"] = check.person_id(4)
        self.assert_error(document, f"user 03: id must be {check.person_id(3)}")

    def test_wrong_email(self):
        document = valid_document()
        document["users"][3]["email"] = "someone@oneleft.test"
        self.assert_error(document, "user 04: username and email")

    def test_realm_roles_other_than_user(self):
        document = valid_document()
        document["users"][4]["realmRoles"] = ["user", "admin"]
        self.assert_error(document, "user 05: realmRoles")

    def test_email_not_verified(self):
        document = valid_document()
        document["users"][5]["emailVerified"] = False
        self.assert_error(document, "user 06: enabled and emailVerified")

    def test_blank_last_name(self):
        document = valid_document()
        document["users"][6]["lastName"] = " "
        self.assert_error(document, "user 07: firstName and lastName")

    def test_full_name_longer_than_50(self):
        document = valid_document()
        document["users"][7]["firstName"] = "F" * 25
        document["users"][7]["lastName"] = "L" * 25
        self.assert_error(document, f"user 08: the full name is longer than {check.MAX_FULL_NAME}")

    def test_full_name_of_50_passes(self):
        document = valid_document()
        document["users"][7]["firstName"] = "F" * 24
        document["users"][7]["lastName"] = "L" * 25
        self.assertEqual([], check.file_errors(document))

    def test_malformed_world_hash(self):
        for world_hash in ("A" * 64, "a" * 63, 42):
            with self.subTest(world_hash=world_hash):
                document = valid_document()
                document["worldHash"] = world_hash
                self.assert_error(document, "worldHash")

    def test_wrong_format_or_version(self):
        for key, value in (("format", "oneleft-realm"), ("version", 2)):
            with self.subTest(key=key):
                document = valid_document()
                document[key] = value
                self.assert_error(document, "format must be")

    def test_user_not_an_object(self):
        document = valid_document()
        document["users"][9] = "vol10@oneleft.test"
        self.assert_error(document, "user 10: not an object")


class MainTest(unittest.TestCase):

    def run_main(self, content: str) -> int:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory, "oneleft-volume-users.json")
            path.write_text(content, encoding="utf-8")
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                return check.main(["check-volume-users.py", str(path)])

    def test_valid_file_returns_0(self):
        self.assertEqual(0, self.run_main(json.dumps(valid_document())))

    def test_invalid_file_returns_1(self):
        document = valid_document()
        document["users"].pop()
        self.assertEqual(1, self.run_main(json.dumps(document)))

    def test_unreadable_json_returns_1(self):
        self.assertEqual(1, self.run_main("{not json"))

    def test_missing_file_returns_1(self):
        with tempfile.TemporaryDirectory() as directory:
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(1, check.main(["check-volume-users.py", str(Path(directory, "missing.json"))]))


if __name__ == "__main__":
    unittest.main()
