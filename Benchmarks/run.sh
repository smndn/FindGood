#!/bin/bash
# Runs every bench scenario against a fixture made by `findgood-bench gen`, each on a fresh APFS clone of it.
#   run.sh <bench binary> <label> <fixture dir> <work dir> [soak seconds]
# Prints the RESULT lines (and saves them to <work dir>/<label>.results). Synthetic data only: never point it at a real library.
set -u
bench=$1; label=$2; fixture=$3; work=$4; soak=${5:-120}
mkdir -p "$work"
out="$work/$label.results"
: > "$out"
fresh() { rm -rf "$work/lib"; cp -cR "$fixture" "$work/lib"; }
run() { "$bench" "$@" --dir "$work/lib" --label "$label" 2>&1 | tee -a "$out.log" | grep '^RESULT' | tee -a "$out"; }

fresh; run open --library overlay --cold; run open --library overlay
fresh; run open --library broll --cold; run open --library broll
fresh; run lookup --reps 5
fresh; run look --reps 5
fresh; run change
fresh; run search --library broll
fresh; run soak --seconds "$soak" --anomalies 1 --describer 0
fresh; run soak --seconds "$soak" --anomalies 1 --describer 1
fresh; run soak --seconds "$soak" --anomalies 0 --describer 1
fresh; run burst --files 30 --edits 60
rm -rf "$work/lib"
echo "saved $out"
