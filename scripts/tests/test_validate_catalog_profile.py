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

    def edit_publications(self, name, change):
        path = self.revision(name) / "publications" / "0.json"
        document = json.loads(path.read_text("utf-8"))
        change(document["publications"][0])
        path.write_text(json.dumps(document), "utf-8")
        reseal(self.revision(name))

    def test_a_json_null_document_fails(self):
        for target in ("descriptor.json", "revisions/1/manifest.json"):
            with self.subTest(target):
                shutil.copytree(SNAPSHOTS / "aozora", self.root / "aozora", dirs_exist_ok=True)
                (self.root / "aozora" / target).write_text("null", "utf-8")
                problems = validator.validate(descriptor(self.root, "aozora"), [])
                self.assertEqual(len(problems), 1, problems)
                self.assertIn("None is not of type 'object'", problems[0])
        shutil.copytree(SNAPSHOTS / "aozora", self.root / "aozora", dirs_exist_ok=True)
        (self.revision("aozora") / "publications" / "0.json").write_text("null", "utf-8")
        reseal(self.revision("aozora"))
        problems = validator.validate(descriptor(self.root, "aozora"), [])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("publications schema", problems[0])

    def test_a_pointer_to_the_same_edition_of_another_work_fails(self):
        def move(publication):
            publication["metadata"]["identifier"] = "gutenberg:999"

        self.edit_publications("standardebooks", move)
        problems = validator.validate(
            descriptor(self.root, "gutenberg"),
            [descriptor(self.root, "standardebooks")],
        )
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("lacks for gutenberg:102", problems[0])

    def test_only_an_acquisition_link_is_an_edition(self):
        def demote(publication):
            edition = publication["links"][0]
            named = edition["properties"][f"{PROFILE}#identifier"]
            edition["properties"][f"{PROFILE}#identifier"] = "standardebooks:another"
            publication["links"].append(
                {
                    "rel": "self",
                    "href": "https://standardebooks.org/",
                    "properties": {f"{PROFILE}#identifier": named},
                }
            )

        self.edit_publications("standardebooks", demote)
        problems = validator.validate(
            descriptor(self.root, "gutenberg"),
            [descriptor(self.root, "standardebooks")],
        )
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("alsoIn names edition", problems[0])

    def test_a_descriptor_over_the_file_limit_is_not_read(self):
        path = descriptor(self.root, "aozora")
        with path.open("r+b") as file:
            file.truncate(validator.MAX_FILE_BYTES + 1)
        problems = validator.validate(path, [])
        self.assertEqual(problems, [f"{path}: 25165825 bytes, over 25165824"])

    def test_a_snapshot_declared_over_its_limit_is_not_read(self):
        manifest = self.revision("aozora") / "manifest.json"
        document = json.loads(manifest.read_text("utf-8"))
        entry = dict(document["files"][1], sizeBytes=validator.MAX_FILE_BYTES)
        document["files"] += [
            dict(entry, href=f"publications/{k}.json") for k in range(1, 23)
        ]
        manifest.write_text(json.dumps(document), "utf-8")
        problems = validator.validate(descriptor(self.root, "aozora"), [])
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("files total", problems[0])

    def test_a_listed_image_must_match_the_manifest(self):
        cover = self.revision("standardebooks") / "covers" / "the-shared-work.jpg"
        for change in (cover.unlink, lambda: cover.write_bytes(b"\0" * cover.stat().st_size)):
            with self.subTest(change):
                shutil.copytree(
                    SNAPSHOTS / "standardebooks", self.root / "standardebooks",
                    dirs_exist_ok=True,
                )
                change()
                problems = validator.validate(descriptor(self.root, "standardebooks"), [])
                self.assertEqual(len(problems), 2, problems)
                self.assertIn("the-shared-work.jpg", problems[0])
                self.assertIn("is not a verified manifest image", problems[1])

    def test_an_integral_size_written_as_a_number_reads(self):
        manifest = self.revision("aozora") / "manifest.json"
        document = json.loads(manifest.read_text("utf-8"))
        document["files"][0]["sizeBytes"] = float(document["files"][0]["sizeBytes"])
        manifest.write_text(json.dumps(document), "utf-8")
        self.assertEqual(validator.validate(descriptor(self.root, "aozora"), []), [])

    def test_a_native_identifier_is_kept_as_written(self):
        def rename(publication):
            publication["metadata"]["identifier"] = "urn:example:a%41"

        self.edit_publications("aozora", rename)
        self.assertEqual(validator.validate(descriptor(self.root, "aozora"), []), [])
        catalog = validator.Catalog(descriptor(self.root, "aozora"))
        self.assertEqual(list(catalog.works), ["urn:example:a%41"])

    def test_a_vocabulary_id_listed_twice_fails(self):
        path = self.revision("gutenberg") / "vocabulary.json"
        document = json.loads(path.read_text("utf-8"))
        document["sources"].append(dict(document["sources"][0], name="Another name"))
        path.write_text(json.dumps(document), "utf-8")
        reseal(self.revision("gutenberg"))
        problems = validator.validate(
            descriptor(self.root, "gutenberg"),
            [descriptor(self.root, "standardebooks")],
        )
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("sources lists 'gutenberg' twice", problems[0])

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

    def test_values_the_catalog_database_cannot_hold_fail(self):
        base = json.loads(
            (SNAPSHOTS / "gutenberg" / "revisions" / "1" / "publications" / "0.json")
            .read_text("utf-8")
        )
        schema = validator.VALIDATORS["publications"]
        self.assertEqual(list(schema.iter_errors(base)), [])

        def images(p):
            p["images"] = []

        def link_language(p):
            p["links"][0]["language"] = 42

        def joined_languages(p):
            p["metadata"]["language"] = "de; en"

        def fractional_position(p):
            p["metadata"]["belongsTo"]["series"][0]["position"] = 1.5

        def impossible_date(p):
            p["metadata"][f"{PROFILE}#released"] = "2026-02-31"

        def image_without_a_format(p):
            p["images"] = [{"href": "cover.svg", "type": "image/svg+xml"}]

        def extension_without_a_value(p):
            p["links"][0]["language"] = "en-a"

        def two_fragments(p):
            p["metadata"]["identifier"] = "urn:example:a#first#second"

        def bracket_in_a_path(p):
            p["metadata"]["author"][0]["identifier"] = "gutenberg:Writer[ed]"

        for change in (images, link_language, joined_languages,
                       fractional_position, impossible_date, image_without_a_format,
                       extension_without_a_value, two_fragments, bracket_in_a_path):
            document = json.loads(json.dumps(base))
            change(document["publications"][0])
            with self.subTest(change.__name__):
                self.assertNotEqual(list(schema.iter_errors(document)), [])

        for tag in ("x-aozora", "i-klingon", "zh-Hant-TW", "sl-rozaj-biske", "en-a-bbb-x-a-ccc"):
            document = json.loads(json.dumps(base))
            publication = document["publications"][0]
            publication["metadata"]["language"] = [tag, "en"]
            publication["links"][0]["language"] = tag
            with self.subTest(tag):
                self.assertEqual(list(schema.iter_errors(document)), [])

    def test_every_pattern_is_valid_in_unicode_mode(self):
        """JSON Schema 2020-12 §6.4 recommends ECMA-262 regexes with the `u`
        flag, which refuses an escape of a character that is not syntax,
        such as `\\-` outside a class."""
        syntax = set("^$\\.*+?()[]{}|/")
        escapes = set("dDsSwWbBfnrtv0123456789cuxkpP")

        def patterns(value):
            if isinstance(value, dict):
                for key, item in value.items():
                    if key == "pattern" and isinstance(item, str):
                        yield item
                    else:
                        yield from patterns(item)
            elif isinstance(value, list):
                for item in value:
                    yield from patterns(item)

        for path in sorted((REPOSITORY / "docs" / "catalog-profile").glob("*.schema.json")):
            for pattern in patterns(json.loads(path.read_text("utf-8"))):
                in_class, index = False, 0
                while index < len(pattern):
                    char = pattern[index]
                    if char == "\\":
                        escaped = pattern[index + 1]
                        allowed = syntax | escapes | ({"-"} if in_class else set())
                        with self.subTest(path.name, pattern=pattern[:40]):
                            self.assertIn(escaped, allowed)
                        index += 2
                        continue
                    if char == "[":
                        in_class = True
                    elif char == "]":
                        in_class = False
                    index += 1

    def test_a_trailing_line_feed_is_not_part_of_a_value(self):
        base = json.loads(
            (SNAPSHOTS / "gutenberg" / "revisions" / "1" / "publications" / "0.json")
            .read_text("utf-8")
        )
        schema = validator.VALIDATORS["publications"]

        def language(p):
            p["metadata"]["language"] = "en\n"

        def identifier(p):
            p["metadata"]["identifier"] = "urn:example:a\n"

        for change in (language, identifier):
            document = json.loads(json.dumps(base))
            change(document["publications"][0])
            with self.subTest(change.__name__):
                self.assertNotEqual(list(schema.iter_errors(document)), [])

    def test_an_image_over_the_file_limit_fails(self):
        document = json.loads(
            (SNAPSHOTS / "standardebooks" / "revisions" / "1" / "manifest.json").read_text("utf-8")
        )
        document["images"][0]["sizeBytes"] = validator.MAX_FILE_BYTES + 1
        errors = [e.message for e in validator.VALIDATORS["manifest"].iter_errors(document)]
        self.assertEqual(errors, ["25165825 is greater than the maximum of 25165824"])

    def test_a_catalog_key_comes_back_from_its_identifier(self):
        for key in (
            "gutenberg:A lady",
            "gutenberg:A. V. K. [Translator]",
            "gutenberg:Aafjes, Sijtje, 1893-1972 [Illustrator]",
            "gutenberg:100% & more?#",
            "aozora:見本 太郎",
            "standardebooks:mark-twain/the-shared-work",
        ):
            identifier = validator.identifier_for(key)
            with self.subTest(key):
                self.assertEqual(validator.key_for(identifier), key)
                self.assertRegex(
                    identifier,
                    validator.VALIDATORS["publications"].schema["$defs"]["identifier"]["pattern"],
                )
                self.assertTrue(
                    validator.Draft202012Validator.FORMAT_CHECKER.conforms(identifier, "uri")
                )
        # Every key is encoded, so one that looks encoded stays distinct
        # from the key it would decode to.
        self.assertEqual(validator.identifier_for("gutenberg:A%20B"), "gutenberg:A%2520B")
        self.assertNotEqual(
            validator.identifier_for("gutenberg:A%20B"),
            validator.identifier_for("gutenberg:A B"),
        )
        self.assertEqual(validator.identifier_for("gutenberg:102"), "gutenberg:102")
        catalog = validator.Catalog(descriptor(SNAPSHOTS, "gutenberg"))
        author = catalog.works["gutenberg:102"]["metadata"]["author"][0]
        self.assertEqual(validator.key_for(author["identifier"]), "gutenberg:Twain, Mark, 1835-1910")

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
