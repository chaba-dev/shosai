"""Tests for the Shōsai catalog profile's schemas and snapshot validator.

The fixtures under packages/shosai_core/test/fixtures/catalog_profile are
three catalogs that share one work (Project Gutenberg and Standard Ebooks)
or none (Aozora Bunko), and documents each invalid for one reason.
"""

import hashlib
import importlib.util
import json
import pathlib
import shutil
import sys
import tempfile
import unittest


REPOSITORY = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = REPOSITORY / "scripts" / "validate_catalog_profile.py"
FIXTURES = REPOSITORY / "packages" / "shosai_core" / "test" / "fixtures" / "catalog_profile"
SNAPSHOTS = FIXTURES / "snapshots"
PROFILE = "https://shosai.dev/ns/catalog/1"


def load_validator():
    spec = importlib.util.spec_from_file_location("validate_catalog_profile", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


validator = load_validator()


def descriptor(root, name):
    return root / name / "descriptor.json"


def reseal(revision):
    """Rewrites the manifest's sizes and digests after a file was edited."""
    path = revision / "manifest.json"
    manifest = json.loads(path.read_text("utf-8"))
    for entry in manifest["files"]:
        data = (revision / entry["href"]).read_bytes()
        entry["sizeBytes"] = len(data)
        entry["sha256"] = hashlib.sha256(data).hexdigest()
    path.write_text(json.dumps(manifest), "utf-8")


class ValidSnapshotsTest(unittest.TestCase):
    def test_each_catalog_is_valid_with_the_others(self):
        names = ["gutenberg", "standardebooks", "aozora"]
        for name in names:
            others = [descriptor(SNAPSHOTS, o) for o in names if o != name]
            with self.subTest(name):
                self.assertEqual(
                    validator.validate(descriptor(SNAPSHOTS, name), others), []
                )

    def test_a_shared_work_keeps_each_catalogs_own_text(self):
        def work(name):
            catalog = validator.Catalog(descriptor(SNAPSHOTS, name))
            return catalog.works["gutenberg:102"]["metadata"]

        gutenberg, standard = work("gutenberg"), work("standardebooks")
        self.assertNotEqual(gutenberg["title"], standard["title"])
        self.assertNotEqual(gutenberg["description"], standard["description"])
        self.assertEqual(
            gutenberg[f"{PROFILE}#alsoIn"],
            [
                {
                    "catalog": "https://resources.shosai.dev/standardebooks/",
                    "edition": "standardebooks:mark-twain/the-shared-work",
                }
            ],
        )

    def test_a_pointer_needs_the_other_catalog(self):
        problems = validator.validate(descriptor(SNAPSHOTS, "gutenberg"), [])
        self.assertEqual(len(problems), 1)
        self.assertIn("alsoIn names https://resources.shosai.dev/standardebooks/", problems[0])


class InvalidSnapshotsTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = pathlib.Path(directory.name)
        shutil.copytree(SNAPSHOTS, self.root, dirs_exist_ok=True)

    def revision(self, name):
        return self.root / name / "revisions" / "1"

    def test_a_pointer_to_an_edition_the_other_catalog_lacks_fails(self):
        path = self.revision("standardebooks") / "publications" / "0.json"
        document = json.loads(path.read_text("utf-8"))
        link = document["publications"][0]["links"][0]
        link["properties"][f"{PROFILE}#identifier"] = "standardebooks:another"
        path.write_text(json.dumps(document), "utf-8")
        reseal(self.revision("standardebooks"))
        problems = validator.validate(
            descriptor(self.root, "gutenberg"),
            [descriptor(self.root, "standardebooks")],
        )
        self.assertEqual(len(problems), 1)
        self.assertIn(
            "edition standardebooks:mark-twain/the-shared-work, which", problems[0]
        )

    def test_a_file_that_differs_from_its_manifest_fails(self):
        path = self.revision("aozora") / "publications" / "0.json"
        data = path.read_bytes()
        path.write_bytes(data.replace("見本".encode(), "別本".encode(), 1))
        problems = validator.validate(descriptor(self.root, "aozora"), [])
        self.assertEqual(len(problems), 1)
        self.assertIn("SHA-256 differs", problems[0])

    def test_an_edition_without_an_identifier_fails_the_snapshot(self):
        shutil.copy(
            FIXTURES / "invalid" / "edition_without_identifier.json",
            self.revision("aozora") / "publications" / "0.json",
        )
        reseal(self.revision("aozora"))
        problems = validator.validate(descriptor(self.root, "aozora"), [])
        self.assertTrue(problems)
        self.assertTrue(all("identifier" in p for p in problems), problems)

    def test_a_name_missing_from_the_vocabulary_fails(self):
        path = self.revision("gutenberg") / "publications" / "0.json"
        document = json.loads(path.read_text("utf-8"))
        document["publications"][0]["metadata"][f"{PROFILE}#genre"] = ["literary", "adult"]
        path.write_text(json.dumps(document), "utf-8")
        reseal(self.revision("gutenberg"))
        problems = validator.validate(
            descriptor(self.root, "gutenberg"),
            [descriptor(self.root, "standardebooks")],
        )
        self.assertEqual(len(problems), 1)
        self.assertIn("'adult', not a genre", problems[0])

    def test_a_cover_the_manifest_does_not_list_fails(self):
        manifest = self.revision("standardebooks") / "manifest.json"
        document = json.loads(manifest.read_text("utf-8"))
        del document["images"]
        manifest.write_text(json.dumps(document), "utf-8")
        problems = validator.validate(descriptor(self.root, "standardebooks"), [])
        self.assertEqual(len(problems), 1)
        self.assertIn("cover covers/the-shared-work.jpg", problems[0])


class InvalidDocumentsTest(unittest.TestCase):
    cases = {
        "publication_without_identifier": ("publications", "'identifier' is a required"),
        "edition_without_identifier": ("publications", f"'{PROFILE}#identifier' is a required"),
        "manifest_other_profile": ("manifest", "was expected"),
        "manifest_file_over_limit": ("manifest", "25165825 is greater than the maximum"),
        "manifest_escaping_path": ("manifest", "does not match"),
    }

    def test_each_invalid_document_fails_for_its_own_reason(self):
        for name, (schema, message) in self.cases.items():
            document = json.loads((FIXTURES / "invalid" / f"{name}.json").read_text("utf-8"))
            errors = [e.message for e in validator.VALIDATORS[schema].iter_errors(document)]
            with self.subTest(name):
                self.assertEqual(len(errors), 1, errors)
                self.assertIn(message, errors[0])

    def test_a_descriptor_needs_the_profile_and_a_manifest(self):
        schema = validator.VALIDATORS["descriptor"]
        valid = json.loads((FIXTURES / "descriptor.json").read_text("utf-8"))
        self.assertEqual(list(schema.iter_errors(valid)), [])
        other = json.loads((FIXTURES / "descriptor_other_profile.json").read_text("utf-8"))
        self.assertNotEqual(list(schema.iter_errors(other)), [])
        valid["links"] = [link for link in valid["links"] if link["rel"] == "self"]
        self.assertNotEqual(list(schema.iter_errors(valid)), [])

    def test_a_live_feed_is_not_a_descriptor(self):
        feed = json.loads((FIXTURES / "feed_with_profile_fields.json").read_text("utf-8"))
        self.assertFalse(any(link.get("rel") == "next" for link in feed["links"]))
        self.assertNotEqual(list(validator.VALIDATORS["descriptor"].iter_errors(feed)), [])


if __name__ == "__main__":
    unittest.main()
