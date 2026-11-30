#!/usr/bin/env python3
"""Author RAR4/5 CBR fixtures from the in-tree comic artwork.

Run from the repository root with RAR 6.24:
  python3 fixtures/cbr/generate.py --rar /path/to/rar
Use --check to compare regenerated archives with the committed hashes.
The tool is needed only to regenerate fixtures, never to read comics.
"""

import argparse
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parents[2]
NAMES = ("sample-rar4.cbr", "sample-rar5.cbr", "locked.cbr")


def generate(directory, rar):
    source = directory / "source"
    source.mkdir()
    with zipfile.ZipFile(ROOT / "fixtures/cbz/sample-manga.cbz") as archive:
        archive.extractall(source)
    # Exercise the same hidden-file and shallowest-metadata rules as ZIP.
    (source / ".hidden.png").write_bytes((source / "page1.png").read_bytes())
    (source / "extras").mkdir()
    (source / "extras/ComicInfo.xml").write_text("<ComicInfo><Title>Wrong</Title></ComicInfo>")
    for file in source.rglob("*"):
        os.utime(file, (946684800, 946684800))
    files = sorted(str(file.relative_to(source)) for file in source.rglob("*") if file.is_file())
    for name, version, password in (
        (NAMES[0], 4, []), (NAMES[1], 5, []),
        (NAMES[2], 5, ["-hpfixture"]),
    ):
        subprocess.run([
            str(rar), "a", "-cfg-", f"-ma{version}", "-m5", "-s", "-mmt1",
            "-md1m", "-idq", "-ts-", *password, str(directory / name), *files,
        ], cwd=source, check=True)


def sums(directory):
    return "".join(f"{hashlib.sha256((directory / name).read_bytes()).hexdigest()}  {name}\n" for name in NAMES)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rar", type=Path, required=True)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temporary:
        directory = Path(temporary)
        generate(directory, args.rar.resolve())
        target = Path(__file__).resolve().parent
        if args.check:
            # Encryption salts are random; the protected fixture is checked
            # for readability separately, not claimed byte-reproducible.
            for name in NAMES[:2]:
                if (directory / name).read_bytes() != (target / name).read_bytes():
                    raise SystemExit(f"{name} differs from its recipe")
            if sums(target) != (target / "SHA256SUMS").read_text():
                raise SystemExit("Recorded CBR hashes do not match")
        else:
            for name in NAMES:
                (target / name).write_bytes((directory / name).read_bytes())
            (target / "SHA256SUMS").write_text(sums(target))


if __name__ == "__main__":
    main()
