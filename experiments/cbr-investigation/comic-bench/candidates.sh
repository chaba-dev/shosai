#!/usr/bin/env bash
set -eu
export COMIC_BENCH="$PWD/.amp/in/orb-backup/comic-bench" GDK_BACKEND=x11
export __EGL_VENDOR_LIBRARY_FILENAMES="$SHOSAI_TEST_EGL_VENDOR"
for phase in physical checkpoint prefix peek all; do
  for label in unique200 big500 unique1000; do
    case $phase in
      physical|checkpoint) suffixes=solid;;
      prefix) suffixes=nonsolid;;
      peek|all) suffixes='nonsolid solid';;
    esac
    for suffix in $suffixes; do
      export COMIC_FILE="$label-$suffix.cbr"
      log="$COMIC_BENCH/results/$phase-cbr-$COMIC_FILE-1.log"
      echo "$phase $COMIC_FILE"
      xvfb-run -a -s '-screen 0 1280x800x24 -noreset' "$COMIC_BENCH/$phase-bundle/shosai_flutter" --enable-software-rendering >"$log" 2>&1
      grep '^COMIC_RESULT ' "$log"
    done
  done
done
