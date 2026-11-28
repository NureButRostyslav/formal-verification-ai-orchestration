#!/usr/bin/env bash
# Runs every property check for orchestrator_v1 and orchestrator_v2 with SPIN and writes
# results/summary.tsv plus a trail / message-sequence replay for every counterexample.
# Usage: bash run_checks.sh            (from Git Bash)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SPIN="${SPIN:-spin}"   # SPIN 6.5.x: set SPIN=/absolute/path/to/spin if it is not in PATH
if [ -n "${MINGW_BIN:-}" ]; then export PATH="$MINGW_BIN:$PATH"; fi   # optional: folder with gcc
RES="$HERE/results"
mkdir -p "$RES"
SUMMARY="$RES/summary.tsv"
printf "version\tproperty\terrors\tverdict_line\tstates\ttransitions\tdepth\ttime_s\tspin_defs\tpan_args\n" > "$SUMMARY"

# run_check VERSION PROPERTY "SPIN -D defs" "gcc -D defs" "pan args"
run_check() {
  local v=$1 p=$2 sdefs=$3 gdefs=$4 pargs=$5
  local w="$HERE/build/$v-$p"
  rm -rf "$w"; mkdir -p "$w"; cp "$HERE"/*.pml "$w/"; cd "$w" || return
  "$SPIN" -a $sdefs "orchestrator_$v.pml" > spin.log 2>&1
  gcc -O2 -w -DMEMLIM=2048 $gdefs -o pan.exe pan.c > gcc.log 2>&1 || { echo "gcc failed for $v $p"; cat gcc.log; return; }
  timeout 300 ./pan.exe -m1000000 $pargs > pan.log 2>&1
  local errors states trans depth tsec verdict
  errors=$(grep -oE 'errors: [0-9]+' pan.log | head -1 | grep -oE '[0-9]+')
  states=$(grep -E 'states, stored' pan.log | head -1 | awk '{print $1}')
  trans=$(grep -E 'transitions \(' pan.log | head -1 | awk '{print $1}')
  depth=$(grep -oE 'depth reached [0-9]+' pan.log | head -1 | grep -oE '[0-9]+')
  tsec=$(grep -oE 'elapsed time [0-9.e+-]+' pan.log | head -1 | awk '{print $3}')
  verdict=$(grep -E '^pan:1:|^pan: (invalid end state|acceptance cycle|non-progress cycle|claim violated)|^pan: reached -DMEMLIM|^pan: out of memory' pan.log | head -1 | tr '\t' ' ')
  printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n" "$v" "$p" "${errors:-?}" "${verdict:--}" "${states:-?}" "${trans:-?}" "${depth:-?}" "${tsec:-?}" "$sdefs" "$pargs" >> "$SUMMARY"
  cp pan.log "$RES/${v}_${p}_pan.txt"
  if ls ./*.trail > /dev/null 2>&1; then
    cp ./*.trail "$RES/${v}_${p}.trail"
    "$SPIN" -t $sdefs -c "orchestrator_$v.pml" > "$RES/${v}_${p}_msc.txt" 2>&1
    "$SPIN" -t $sdefs -p -l -g "orchestrator_$v.pml" > "$RES/${v}_${p}_replay.txt" 2>&1
  fi
  echo "$v $p: errors=${errors:-?} states=${states:-?} depth=${depth:-?} :: ${verdict:--}"
}

for v in v1 v2; do
  # v1: the attempt counter is an observer (ghost) variable that grows without bound in the
  # revise loop, so it is abstracted away for the liveness runs (abstraction of observed
  # variables); fairness with rendezvous channels requires disabling partial order reduction.
  # The ghost counter is needed only by S2 and S3, so every other v1 run uses -DNOGHOST.
  if [ "$v" = v1 ]; then G="-DNOGHOST"; FAIR="-DNFAIR=3 -DNOREDUCE"; else G=""; FAIR="-DNFAIR=3"; fi
  # safety: assertions at control points (-DREACH + -i: iteratively shortest counterexample)
  run_check $v S1 "-DCHECK_S1 $G" "-DSAFETY -DNOCLAIM -DREACH" "-E -i"
  run_check $v S2 "-DCHECK_S2" "-DSAFETY -DNOCLAIM -DREACH" "-E -i"
  run_check $v S3 "-DCHECK_S3" "-DSAFETY -DNOCLAIM -DREACH" "-E -i"
  # safety: deadlock / stuck non-terminal end states
  run_check $v S5 "$G" "-DSAFETY -DNOCLAIM -DREACH" "-i"
  # LTL safety and completion properties
  run_check $v S4 "$G" "-DREACH" "-E -i -N S4"
  run_check $v C1 "$G" "-DREACH" "-E -i -N C1"
  # liveness: termination under weak fairness; livelock = non-progress cycle
  run_check $v L1 "$G" "$FAIR" "-a -f -E -N L1"
  run_check $v LV "$G" "-DNP -DNOCLAIM $FAIR" "-l -f -E -A"
  # non-vacuity witnesses and a known limitation
  run_check $v R1 "$G" "-DREACH" "-E -i -N R1"
  run_check $v R2 "$G" "-DREACH" "-E -i -N R2"
  run_check $v X1 "$G" "-DREACH" "-E -i -N X1"
done
echo "summary: $SUMMARY"
