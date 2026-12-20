#!/usr/bin/env python3
"""Validate a Shōsai catalog profile snapshot (RFD 30) on disk.

    validate_catalog_profile.py DESCRIPTOR [--other DESCRIPTOR]...

Checks the descriptor, its manifest, every file and image the manifest lists
against the schemas in docs/catalog-profile, each file's size and SHA-256,
both limits, and the rules that span files: identifiers unique within the
catalog, vocabulary IDs unique and every reference to them resolving, and
each alsoIn pointer naming an edition of the same work in another catalog.
The other catalogs are given by their descriptors, matched to a pointer by
their `self` link. Exits 1 with one line for each problem.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import urllib.parse
from pathlib import Path

from jsonschema import Draft202012Validator

PROFILE = "https://shosai.dev/ns/catalog/1"
MAX_FILE_BYTES = 24 * 1024 * 1024
MAX_SNAPSHOT_BYTES = 512 * 1024 * 1024
SCHEMAS = Path(__file__).resolve().parent.parent / "docs" / "catalog-profile"
ACQUISITIONS = {
    "acquisition",
    "borrow",
    "buy",
    "preview",
    "subscribe",
    "http://opds-spec.org/acquisition",
    "http://opds-spec.org/acquisition/buy",
    "http://opds-spec.org/acquisition/open-access",
    "http://opds-spec.org/acquisition/borrow",
    "http://opds-spec.org/acquisition/sample",
    "http://opds-spec.org/acquisition/subscribe",
}
# The characters RFC 3986 allows in a path segment besides the unreserved
# ones, which `quote` always keeps.
_SEGMENT = "!$&'()*+,;=:@/"


def identifier_for(key: str) -> str:
    """The profile identifier of a key from Shōsai's own catalog database,
    such as `gutenberg:A lady`: its prefix, then the rest percent-encoded as
    UTF-8 wherever RFC 3986 does not allow the character in a path, `%`
    included, so every key is encoded and `key_for` gives it back. A native
    profile identifier never passes through either function."""
    prefix, rest = key.split(":", 1)
    return f"{prefix}:{urllib.parse.quote(rest, safe=_SEGMENT)}"


def key_for(identifier: str) -> str:
    """The key an identifier written by `identifier_for` encodes."""
    return urllib.parse.unquote(identifier, errors="strict")


def _field(name: str) -> str:
    return f"{PROFILE}#{name}"


def _validator(name: str) -> Draft202012Validator:
    schema = json.loads((SCHEMAS / f"{name}.schema.json").read_text("utf-8"))
    Draft202012Validator.check_schema(schema)
    return Draft202012Validator(
        schema, format_checker=Draft202012Validator.FORMAT_CHECKER
    )


# Without an RFC 3986 checker installed, jsonschema skips `format: uri`.
if "uri" not in Draft202012Validator.FORMAT_CHECKER.checkers:
    raise SystemExit("validate_catalog_profile.py needs rfc3986-validator")

VALIDATORS = {
    name: _validator(name)
    for name in ("descriptor", "manifest", "vocabulary", "publications")
}

_FAILED = object()


def _rels(link: dict) -> list:
    rel = link.get("rel")
    return rel if isinstance(rel, list) else [rel]


class Catalog:
    """One catalog read from its descriptor, with the problems found."""

    def __init__(self, descriptor: Path):
        self.problems: list[str] = []
        self.address: str | None = None
        self.works: dict[str, dict] = {}
        # Each edition's identifier, mapped to its work's.
        self.editions: dict[str, str] = {}
        # (file, work, catalog, edition) for each alsoIn pointer.
        self.pointers: list[tuple[str, str, str, str]] = []
        document = self._schema(descriptor, "descriptor", self._load(descriptor))
        if document is None:
            return
        for link in document["links"]:
            if "self" in _rels(link):
                self.address = link["href"]
        href = next(
            link["href"]
            for link in document["links"]
            if _field("manifest") in _rels(link)
        )
        if "://" in href or href.startswith("/"):
            self.problems.append(f"{descriptor}: manifest {href} is not local")
            return
        self._snapshot(descriptor.parent / href)

    def _read(self, path: Path, size: int | None = None, limit=MAX_FILE_BYTES):
        """The bytes of [path], when it has [size] of them, or at most
        [limit]; checked before anything is read."""
        try:
            actual = path.stat().st_size
            if size is not None and actual != size:
                self.problems.append(f"{path}: {actual} bytes, manifest says {size}")
                return None
            if actual > limit:
                self.problems.append(f"{path}: {actual} bytes, over {limit}")
                return None
            with path.open("rb") as file:
                data = file.read(actual + 1)
        except OSError as error:
            self.problems.append(f"{path}: {error}")
            return None
        if len(data) != actual:
            self.problems.append(f"{path}: changed while it was read")
            return None
        return data

    def _decode(self, path: Path, data: bytes):
        try:
            return json.loads(data.decode("utf-8"))
        except (UnicodeDecodeError, ValueError) as error:
            self.problems.append(f"{path}: {error}")
            return _FAILED

    def _load(self, path: Path):
        data = self._read(path)
        return _FAILED if data is None else self._decode(path, data)

    def _schema(self, path: Path, name: str, document):
        """[document] when [name]'s schema accepts it, else None. A JSON
        null is a document like any other, which every schema refuses."""
        if document is _FAILED:
            return None
        errors = sorted(
            VALIDATORS[name].iter_errors(document), key=lambda e: list(e.path)
        )
        for error in errors:
            where = "/".join(str(part) for part in error.path)
            self.problems.append(f"{path}: {name} schema at /{where}: {error.message}")
        return None if errors else document

    def _verified(self, path: Path, entry: dict):
        data = self._read(path, entry["sizeBytes"])
        if data is not None and hashlib.sha256(data).hexdigest() != entry["sha256"]:
            self.problems.append(f"{path}: SHA-256 differs from the manifest")
            return None
        return data

    def _snapshot(self, manifest_path: Path):
        manifest = self._schema(manifest_path, "manifest", self._load(manifest_path))
        if manifest is None:
            return
        declared = sum(entry["sizeBytes"] for entry in manifest["files"])
        if declared > MAX_SNAPSHOT_BYTES:
            self.problems.append(
                f"{manifest_path}: files total {declared} bytes, over {MAX_SNAPSHOT_BYTES}"
            )
            return
        vocabulary = {}
        publications = []
        for entry in manifest["files"]:
            path = manifest_path.parent / entry["href"]
            data = self._verified(path, entry)
            if data is None:
                continue
            document = self._decode(path, data)
            if entry["rel"] == _field("vocabulary"):
                if self._schema(path, "vocabulary", document) is not None:
                    vocabulary = self._vocabulary(path, document)
            elif self._schema(path, "publications", document) is not None:
                publications.append((path, document))
        images = set()
        for entry in manifest.get("images", []):
            path = manifest_path.parent / entry["href"]
            if self._verified(path, entry) is not None:
                images.add(entry["href"])
        for path, document in publications:
            for publication in document["publications"]:
                self._publication(path, publication, vocabulary, images)

    def _vocabulary(self, path: Path, document: dict) -> dict:
        index = {}
        for key in ("sources", "categories", "genres"):
            index[key] = {}
            for item in document.get(key, []):
                if item["id"] in index[key]:
                    self.problems.append(f"{path}: {key} lists {item['id']!r} twice")
                index[key][item["id"]] = item
        return index

    def _publication(self, path, publication, vocabulary, images):
        metadata = publication["metadata"]
        work = metadata["identifier"]
        if work in self.works:
            self.problems.append(f"{path}: publication {work} appears twice")
        self.works[work] = publication

        def known(key, value, kind=None):
            item = vocabulary.get(key, {}).get(value)
            if item is None or (kind is not None and item["kind"] != kind):
                self.problems.append(
                    f"{path}: {work} names {value!r}, not a {kind or key[:-1]}"
                    " in the vocabulary"
                )

        for name in ("genre", "audience"):
            for value in metadata.get(_field(name), []):
                known("genres", value, name)
        for name, kind in (("primaryGenre", "genre"), ("form", "form")):
            if _field(name) in metadata:
                known("genres", metadata[_field(name)], kind)
        primary = metadata.get(_field("primaryGenre"))
        if primary is not None and primary not in metadata.get(_field("genre"), []):
            self.problems.append(f"{path}: {work} primary genre is not among its genres")
        for value in metadata.get(_field("category"), []):
            known("categories", value)
        if _field("releasedBy") in metadata:
            known("sources", metadata[_field("releasedBy")])
        for pointer in metadata.get(_field("alsoIn"), []):
            self.pointers.append(
                (str(path), work, pointer["catalog"], pointer["edition"])
            )
        for link in publication["links"]:
            if not ACQUISITIONS.intersection(_rels(link)):
                continue
            properties = link["properties"]
            edition = properties[_field("identifier")]
            if edition in self.editions:
                self.problems.append(f"{path}: edition {edition} appears twice")
            self.editions[edition] = work
            if _field("source") in properties:
                known("sources", properties[_field("source")])
            cover = properties.get(_field("cover"))
            if cover is not None and "://" not in cover and cover not in images:
                self.problems.append(
                    f"{path}: cover {cover} is not a verified manifest image"
                )


def validate(descriptor: Path, others: list[Path]) -> list[str]:
    """Every problem with [descriptor]'s catalog, or none."""
    catalog = Catalog(descriptor)
    problems = list(catalog.problems)
    by_address = {}
    for path in others:
        other = Catalog(path)
        problems += other.problems
        if other.address is None:
            problems.append(f"{path}: an other catalog needs a self link")
        elif other.address != catalog.address:
            by_address[other.address] = other
    for path, work, address, edition in catalog.pointers:
        other = by_address.get(address)
        if address == catalog.address:
            problems.append(f"{path}: alsoIn names its own catalog")
        elif other is None:
            problems.append(f"{path}: alsoIn names {address}; pass its descriptor")
        elif other.editions.get(edition) != work:
            problems.append(
                f"{path}: alsoIn names edition {edition}, which {address} lacks for {work}"
            )
    return problems


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("descriptor", type=Path)
    parser.add_argument("--other", type=Path, action="append", default=[])
    arguments = parser.parse_args(argv)
    problems = validate(arguments.descriptor, arguments.other)
    for problem in problems:
        print(problem, file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
