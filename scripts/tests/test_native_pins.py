import json
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


def _read(path):
    return (ROOT / path).read_text()


class NativePinTests(unittest.TestCase):
    """flake.nix fetches from these JSON pins; the build hooks verify against
    the hashes compiled into their Dart sources. A pin that drifts from the
    Dart hash fetches a file the hook then refuses."""

    def test_openssl3_pins_match_the_compiled_manifest(self):
        manifest = _read("third_party/openssl3/lib/src/manifest.dart")
        pins = json.loads(_read("third_party/openssl3/hook/openssl3_archives.json"))
        self.assertEqual(
            pins["release"],
            re.search(r"const String releaseTag = '([^']+)'", manifest)[1],
        )
        self.assertEqual(
            pins["sha256"],
            dict(re.findall(r"file: '([^']+)',\s*sha256: '([0-9a-f]{64})'", manifest)),
        )
        self.assertEqual(
            pins["source"],
            {
                "version": re.search(r"opensslVersion: '([^']+)'", manifest)[1],
                "sha256": re.search(r"sourceTarballSha256: '([0-9a-f]{64})'", manifest)[1],
            },
        )

    def test_sqlite3_pins_match_the_asset_hashes_and_ios_source(self):
        hashes = _read("third_party/sqlite3/lib/src/hook/asset_hashes.dart")
        ios = _read("third_party/sqlite3/hook/ios.dart")
        pins = json.loads(_read("third_party/sqlite3/hook/sqlite3_archives.json"))
        self.assertEqual(pins["release"], re.search(r"releaseTag = '([^']+)'", hashes)[1])
        self.assertEqual(
            pins["sha256"],
            {
                name: digest
                for name, digest in re.findall(r"'([^']+)': '([0-9a-f]{64})'", hashes)
                if name.startswith("libsqlite3.")
            },
        )
        zip_name = pathlib.PurePosixPath(pins["amalgamation"]["url"]).name
        self.assertIn(f"/{zip_name}'", ios)
        self.assertEqual(
            pins["amalgamation"]["sha256"],
            re.search(r"_archiveHash =\s*'([0-9a-f]{64})'", ios)[1],
        )


if __name__ == "__main__":
    unittest.main()
