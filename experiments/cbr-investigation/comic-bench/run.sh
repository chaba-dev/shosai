#!/usr/bin/env bash
set -u
root="$PWD/.amp/in/orb-backup/comic-bench"
phase="$1"
kind="$2"
mkdir -p "$root/results"
export COMIC_BENCH="$root"
export GDK_BACKEND=x11
export __EGL_VENDOR_LIBRARY_FILENAMES="$SHOSAI_TEST_EGL_VENDOR"
for label in ${COMIC_LABELS:-unique200 big500 unique1000}; do
  case "$kind" in
    cbz) suffixes='stored.cbz deflated.cbz'; repeats=3 ;;
    cbr) suffixes='nonsolid.cbr solid.cbr'; repeats=1 ;;
    archive) suffixes='stored.cbz deflated.cbz nonsolid.cbr solid.cbr'; repeats=1 ;;
    archive-cbz) suffixes='stored.cbz deflated.cbz'; repeats=1 ;;
    hash) suffixes='stored.cbz'; repeats=1 ;;
  esac
  for suffix in $suffixes; do
    export COMIC_FILE="$label-$suffix"
    for ((n=1;n<=repeats;n++)); do
      log="$root/results/$phase-$kind-$COMIC_FILE-$n.log"
      echo "RUN $log"
      if [[ "$kind" = archive* || "$kind" = hash ]]; then
        "$root/profile-$phase" "$kind" "$root/$COMIC_FILE" > "$log" 2>&1
      else
        xvfb-run -a -s '-screen 0 1280x800x24 -noreset' "$root/$phase-bundle/shosai_flutter" --enable-software-rendering > "$log" 2>&1
      fi
      rm -f "$root/snapshot"
      tail -1 "$log"
    done
  done
done
