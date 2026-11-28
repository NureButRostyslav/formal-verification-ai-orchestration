#!/usr/bin/env bash
# E1: "random testing" of the model (SPIN random simulation, one run per seed) compared with
# exhaustive verification. For every seed:
#   - runs with -DCHECK_S1 / -DCHECK_S2 / -DCHECK_S3 count assertion violations;
#   - a run without assertions is classified by its final state:
#       S4  side_effects >= 2 (report published twice)
#       S5  simulation stopped with a process outside a valid end state (deadlock / stuck)
#       X1  phase == FAILED although side_effects >= 1
#       NT  step limit reached (no termination within the limit)
# Usage: bash e1_random_sim.sh [N_SEEDS]
set -u
N=${1:-1000}
HERE="$(cd "$(dirname "$0")" && pwd)"
SPIN="${SPIN:-spin}"   # SPIN 6.5.x: set SPIN=/absolute/path/to/spin if it is not in PATH
if [ -n "${MINGW_BIN:-}" ]; then export PATH="$MINGW_BIN:$PATH"; fi   # optional: folder with gcc
W="$HERE/build/e1"; rm -rf "$W"; mkdir -p "$W" "$HERE/results"; cp "$HERE"/*.pml "$W/"; cd "$W" || exit 1
OUT="$HERE/results/e1_random_simulation.tsv"
printf "version\tproperty\truns\thits\trate_percent\n" > "$OUT"
LIMIT=20000

for v in v1 v2; do
  for p in S1 S2 S3; do
    hits=0
    for ((seed=1; seed<=N; seed++)); do
      "$SPIN" -n$seed -u$LIMIT -DCHECK_$p "orchestrator_$v.pml" 2>&1 | grep -q 'assertion violated' && hits=$((hits+1))
    done
    printf "%s\t%s\t%d\t%d\t%s\n" "$v" "$p" "$N" "$hits" "$(awk -v h=$hits -v n=$N 'BEGIN{printf "%.1f", 100*h/n}')" >> "$OUT"
    echo "$v $p: $hits / $N"
  done
  s4=0; s5=0; x1=0; nt=0
  for ((seed=1; seed<=N; seed++)); do
    o=$("$SPIN" -n$seed -u$LIMIT "orchestrator_$v.pml" 2>&1)
    if echo "$o" | grep -q 'depth-limit'; then nt=$((nt+1)); continue; fi
    se=$(echo "$o" | grep -oE 'side_effects = [0-9]+' | tail -1 | grep -oE '[0-9]+$')
    ph=$(echo "$o" | grep -oE '[[:space:]]phase = [0-9]+' | tail -1 | grep -oE '[0-9]+$')
    [ "${se:-0}" -ge 2 ] && s4=$((s4+1))
    echo "$o" | grep -qE 'proc +[0-9]+ \(.*\) .*\(state [0-9]+\)$' && s5=$((s5+1))
    [ "${ph:-0}" = 4 ] && [ "${se:-0}" -ge 1 ] && x1=$((x1+1))
  done
  for pair in "S4 $s4" "S5 $s5" "X1 $x1" "NT $nt"; do
    set -- $pair
    printf "%s\t%s\t%d\t%d\t%s\n" "$v" "$1" "$N" "$2" "$(awk -v h=$2 -v n=$N 'BEGIN{printf "%.1f", 100*h/n}')" >> "$OUT"
    echo "$v $1: $2 / $N"
  done
done
echo "written: $OUT"
