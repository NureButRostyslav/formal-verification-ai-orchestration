#!/usr/bin/env bash
# E2: growth of the state space of the corrected model (v2) with the number of parallel
# research steps K and the per-step budgets (MAX_RETRY = MAX_REV = B).
# Each configuration is verified exhaustively for S1-S3 (assertions) and S5 (end states).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SPIN="${SPIN:-spin}"   # SPIN 6.5.x: set SPIN=/absolute/path/to/spin if it is not in PATH
if [ -n "${MINGW_BIN:-}" ]; then export PATH="$MINGW_BIN:$PATH"; fi   # optional: folder with gcc
OUT="$HERE/results/e2_scaling.tsv"
mkdir -p "$HERE/results"
printf "K\tB\terrors\tstates\ttransitions\tstate_vector_bytes\tmemory_mb\ttime_s\tcomplete\n" > "$OUT"
for B in 1 2; do
  for K in 1 2 3; do
    W="$HERE/build/e2-K$K-B$B"; rm -rf "$W"; mkdir -p "$W"; cp "$HERE"/*.pml "$W/"; cd "$W" || exit 1
    RQ=$((1 + 2*B))
    "$SPIN" -a -DK=$K -DMAX_RETRY=$B -DMAX_REV=$B -DRQ_CAP=$RQ -DCHECK_S1 -DCHECK_S2 -DCHECK_S3 orchestrator_v2.pml > spin.log 2>&1
    gcc -O2 -w -DSAFETY -DNOCLAIM -DCOLLAPSE -DMEMLIM=6144 -o pan.exe pan.c > gcc.log 2>&1
    timeout 900 ./pan.exe -m1000000 -w26 > pan.log 2>&1
    errors=$(grep -oE 'errors: [0-9]+' pan.log | head -1 | grep -oE '[0-9]+')
    states=$(grep -E 'states, stored' pan.log | head -1 | awk '{print $1}')
    trans=$(grep -E 'transitions \(' pan.log | head -1 | awk '{print $1}')
    vec=$(grep -oE 'State-vector [0-9]+ byte' pan.log | head -1 | grep -oE '[0-9]+')
    mem=$(grep -E 'total actual memory usage' pan.log | head -1 | awk '{print $1}')
    tsec=$(grep -oE 'elapsed time [0-9.e+-]+' pan.log | head -1 | awk '{print $3}')
    if grep -qE 'reached -DMEMLIM|out of memory|Search not completed' pan.log || [ -z "$states" ]; then complete=no; else complete=yes; fi
    printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$K" "$B" "${errors:-?}" "${states:-?}" "${trans:-?}" "${vec:-?}" "${mem:-?}" "${tsec:-?}" "$complete" >> "$OUT"
    echo "K=$K B=$B: errors=${errors:-?} states=${states:-?} mem=${mem:-?}MB t=${tsec:-?}s complete=$complete"
  done
done
echo "written: $OUT"
