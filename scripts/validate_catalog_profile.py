#!/usr/bin/env python3
"""Validate a Shōsai catalog profile snapshot (RFD 30) on disk.

    validate_catalog_profile.py DESCRIPTOR [--other DESCRIPTOR]...

Checks the descriptor, its manifest and every file the manifest lists
against the schemas in docs/catalog-profile, each file's size and SHA-256,
both limits, and the rules that span files: identifiers unique within the
catalog, vocabulary references that resolve, and each alsoIn pointer naming
an edition the other catalog has. The other catalogs are given by their
descriptors, matched to a pointer by their `self` link. Exits 1 with one
line for each problem.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path

from jsonschema import Draft202012Validator

PROFILE = "https://shosai.dev/ns/catalog/1"
MAX_FILE_BYTES = 24 * 1024 * 1024
MAX_SNAPSHOT_BYTES = 512 * 1024 * 1024
SCHEMAS = Path(__file__).resolve().parent.parent / "docs" / "catalog-profile"


def _field(name: str) -> str:
    return f"{PROFILE}#{name}"


def _validator(name: str) -> Draft202012Validator:
    schema = json.loads((SCHEMAS / f"{name}.schema.json").read_text("utf-8"))
    Draft202012Validator.check_schema(schema)
    return Draft202012Validator(schema)


VALIDATORS = {
    name: _validator(name)
    for name in ("descriptor", "manifest", "vocabulary", "publications")
}


def _rels(link: dict) -> list:
    rel = link.get("rel")
    return rel if isinstance(rel, list) else [rel]


class Catalog:
    """One catalog read from its descriptor, with the problems found."""

    def __init__(self, descriptor: Path):
        self.problems: list[str] = []
        self.address: str | None = None
        self.works: dict[str, dict] = {}
        self.editions: dict[str, str] = {}
        self.pointers: list[tuple[str, str, str]] = []
        document = self._schema(descriptor, "descriptor")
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

    def _load(self, path: Path):
        try:
            return json.loads(path.read_bytes().decode("utf-8"))
        except (OSError, UnicodeDecodeError, ValueError) as error:
            self.problems.append(f"{path}: {error}")
            return None

    def _schema(self, path: Path, name: str, document=None):
        if document is None:
            document = self._load(path)
            if document is None:
                return None
        errors = sorted(
            VALIDATORS[name].iter_errors(document), key=lambda e: list(e.path)
        )
        for error in errors:
            where = "/".join(str(part) for part in error.path)
            self.problems.append(f"{path}: {name} schema at /{where}: {error.message}")
        return None if errors else document

    def _snapshot(self, manifest_path: Path):
        manifest = self._schema(manifest_path, "manifest")
        if manifest is None:
            return
        total = 0
        vocabulary = None
        publications = []
        for entry in manifest["files"]:
            path = manifest_path.parent / entry["href"]
            try:
                data = path.read_bytes()
            except OSError as error:
                self.problems.append(f"{path}: {error}")
                continue
            total += len(data)
            if len(data) != entry["sizeBytes"] or len(data) > MAX_FILE_BYTES:
                self.problems.append(
                    f"{path}: {len(data)} bytes, manifest says {entry['sizeBytes']}"
                )
                continue
            if hashlib.sha256(data).hexdigest() != entry["sha256"]:
                self.problems.append(f"{path}: SHA-256 differs from the manifest")
                continue
            try:
                document = json.loads(data.decode("utf-8"))
            except (UnicodeDecodeError, ValueError) as error:
                self.problems.append(f"{path}: {error}")
                continue
            if entry["rel"] == _field("vocabulary"):
                vocabulary = self._schema(path, "vocabulary", document)
            elif self._schema(path, "publications", document) is not None:
                publications.append((path, document))
        if total > MAX_SNAPSHOT_BYTES:
            self.problems.append(f"{manifest_path}: snapshot is {total} bytes")
        images = {image["href"] for image in manifest.get("images", [])}
        for path, document in publications:
            for publication in document["publications"]:
                self._publication(path, publication, vocabulary, images)

    def _publication(self, path, publication, vocabulary, images):
        metadata = publication["metadata"]
        work = metadata["identifier"]
        if work in self.works:
            self.problems.append(f"{path}: publication {work} appears twice")
        self.works[work] = publication
        ids = {}
        if vocabulary is not None:
            ids = {
                key: {item["id"]: item for item in vocabulary.get(key, [])}
                for key in ("sources", "categories", "genres")
            }

        def known(key, value, kind=None):
            item = ids.get(key, {}).get(value)
            if item is None or (kind is not None and item["kind"] != kind):
                self.problems.append(
                    f"{path}: {work} names {value!r}, not a {kind or key[:-1]}"
                    " in the vocabulary"
                )

        for name, kind in (("genre", "genre"), ("audience", "audience")):
            for value in metadata.get(_field(name), []):
                known("genres", value, kind)
        for name in ("primaryGenre", "form"):
            if _field(name) in metadata:
                known("genres", metadata[_field(name)], "genre" if name == "primaryGenre" else "form")
        primary = metadata.get(_field("primaryGenre"))
        if primary is not None and primary not in metadata.get(_field("genre"), []):
            self.problems.append(f"{path}: {work} primary genre is not among its genres")
        for value in metadata.get(_field("category"), []):
            known("categories", value)
        if _field("releasedBy") in metadata:
            known("sources", metadata[_field("releasedBy")])
        for pointer in metadata.get(_field("alsoIn"), []):
            self.pointers.append((str(path), pointer["catalog"], pointer["edition"]))
        for link in publication["links"]:
            properties = link.get("properties")
            if not isinstance(properties, dict) or _field("identifier") not in properties:
                continue
            edition = properties[_field("identifier")]
            if edition in self.editions:
                self.problems.append(f"{path}: edition {edition} appears twice")
            self.editions[edition] = work
            if _field("source") in properties:
                known("sources", properties[_field("source")])
            cover = properties.get(_field("cover"))
            if cover is not None and "://" not in cover and cover not in images:
                self.problems.append(f"{path}: cover {cover} is not in the manifest")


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
        else:
            by_address[other.address] = other
    for path, address, edition in catalog.pointers:
        other = by_address.get(address)
        if other is None:
            problems.append(f"{path}: alsoIn names {address}; pass its descriptor")
        elif edition not in other.editions:
            problems.append(f"{path}: alsoIn names edition {edition}, which {address} lacks")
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
