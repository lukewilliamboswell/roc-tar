#!/bin/bash
# All checks of this package: roc check, roc fmt --check, the L0 test apps
# (tests/*.roc), then each L1 fuzz target (fuzz/*.roc) with a fixed run count
# and seed (TW6), and roc check of the bench workloads (bench/workloads.roc).
# Exit 0 only when all pass.
# Usage: scripts/test.sh [ROC [FUZZ_ROC]]. ROC (default: roc on PATH) runs
# check, fmt and the L0 tests: use the nightly in .roc-version. FUZZ_ROC
# (default: ROC) checks and builds the roc-star apps (fuzz/*.roc and
# bench/workloads.roc): a nightly that roc-star supports, with the roc-star
# checkout at ../roc-fuzz. RUNS=<n> sets the fuzz run count (default 100000).
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
ROC=${1:-roc}
FUZZ_ROC=${2:-$ROC}
RUNS=${RUNS:-100000}
W=$HERE/.work
# No `..` in these paths: roc stops with PathOutsideWorkspace.
export XDG_CACHE_HOME=$W/xdg ROC_CACHE_DIR=$W/xdg/roc
FAIL=0
run() {
	echo "== $*"
	"$@" || { echo "FAILED: $*"; FAIL=1; }
}
cd "$HERE"
"$ROC" version
"$FUZZ_ROC" version
run "$ROC" check package/main.roc
run "$ROC" fmt --check package tests fuzz bench
for f in tests/*.roc; do run "$ROC" check "$f"; done
for f in fuzz/*.roc bench/workloads.roc; do run "$FUZZ_ROC" check "$f"; done
for f in tests/*.roc; do run "$ROC" test "$f" --no-cache; done
mkdir -p "$W/fuzz"
for f in fuzz/*.roc; do
	n=$(basename "$f" .roc)
	# A new output path for each build (macOS can stop a rebuilt binary at an old path).
	rm -rf "$W/fuzz/$n" "$W/fuzz/$n".* "$W/fuzz/report-$n"
	exe="$W/fuzz/$n.$$"
	run "$FUZZ_ROC" build --fuzz "$f" --output="$exe"
	# --report-dir must be absent or empty.
	run "$exe" run --runs="$RUNS" --seed=1 --time=0 --report-dir="$W/fuzz/report-$n"
done
echo
[ $FAIL = 0 ] && echo "ALL PASSED" || { echo "SOME CHECKS FAILED"; exit 1; }
