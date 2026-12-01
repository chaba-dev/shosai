"""Shard files before Flutter loads suites, rather than filtering individual tests."""

import os
from pathlib import Path
import sys

index, count = map(int, sys.argv[1:])
if not 0 <= index < count:
    sys.exit("expected a zero-based shard index smaller than the shard count")
files = sorted(Path("test").rglob("*_test.dart"))[index::count]
if not files:
    sys.exit("empty Flutter test shard")
# package:test defaults to floor(CPUs / 2): only one suite on the standard
# three-core macOS runner. Use its three cores without requesting more runners.
os.execvp("flutter", ["flutter", "test", "--concurrency=3", *files])
