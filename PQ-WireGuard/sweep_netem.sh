#!/usr/bin/env bash
set -euo pipefail

# === setup ===
MEASURE="${MEASURE:-./measure_new.sh}"
DOCKER_BIN="${DOCKER_BIN:-sudo docker}"  
OUT_DIR="${OUT_DIR:-results}"
TRIALS_PER_COMBO="${TRIALS_PER_COMBO:-500}"
PAUSE_BETWEEN="${PAUSE_BETWEEN:-1}"
COLD="${COLD:-BOTH}"

# option for speed
PARALLEL_RESTART="${PARALLEL_RESTART:-1}"
PING_TIMEOUT="${PING_TIMEOUT:-1}"
PING_NODNS="${PING_NODNS:-1}"
DOCKER_STOP_TIMEOUT="${DOCKER_STOP_TIMEOUT:-0}"

# interface name
WGIF_A="${WGIF_A:-wgA}"
WGIF_B="${WGIF_B:-wgB}"

# sweep combination
DELAYS_STR="${DELAYS_STR:-"0 20 50 100"}"
LOSSES_STR="${LOSSES_STR:-"0 0.1 0.5 1 3 5"}"
read -r -a DELAYS <<< "$DELAYS_STR"
read -r -a LOSSES <<< "$LOSSES_STR"

# store the results
CLEAR_OUT="${CLEAR_OUT:-1}"

mkdir -p "$OUT_DIR"
ts(){ date +'%F %T'; }

for d in "${DELAYS[@]}"; do
  for l in "${LOSSES[@]}"; do
    ltag="${l/\./p}"
    out="${OUT_DIR}/wg_delay${d}ms_loss${ltag}pct.csv"

    A_NETEM="delay ${d}ms loss ${l}%"
    B_NETEM="delay ${d}ms loss ${l}%"

    [[ "$CLEAR_OUT" -eq 1 ]] && rm -f "$out"

    echo "[$(ts)] >>> RUN delay=${d}ms, loss=${l}% → $out"

    DOCKER="$DOCKER_BIN" \
    DOCKER_STOP_TIMEOUT="$DOCKER_STOP_TIMEOUT" \
    TRIALS="$TRIALS_PER_COMBO" \
    PAUSE_BETWEEN="$PAUSE_BETWEEN" \
    COLD="$COLD" \
    PARALLEL_RESTART="$PARALLEL_RESTART" \
    PING_TIMEOUT="$PING_TIMEOUT" \
    PING_NODNS="$PING_NODNS" \
    APPLY_NETEM=1 \
    A_NETEM="$A_NETEM" \
    B_NETEM="$B_NETEM" \
    WGIF_A="$WGIF_A" \
    WGIF_B="$WGIF_B" \
    OUT="$out" \
    "$MEASURE"

    echo "[$(ts)] <<< DONE delay=${d}ms, loss=${l}%"
  done
done

echo "[$(ts)] ALL COMBOS DONE → $OUT_DIR"
