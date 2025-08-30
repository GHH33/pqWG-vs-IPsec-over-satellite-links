#!/usr/bin/env bash
set -euo pipefail

# ===== Setup =====
DOCKER="${DOCKER:-docker}"           
A="${A:-peera}"                      # name of container A 
B="${B:-peerb}"                      # name of container B
WGIF_A="${WGIF_A:-wgA}"              # A's wg interface
WGIF_B="${WGIF_B:-wgB}"              # B's wg interface
A_TUN_IP="${A_TUN_IP:-10.0.0.1}"     # A's tunnel IP
B_TUN_IP="${B_TUN_IP:-10.0.0.2}"     # B's tunnel IP
A_TUN_CIDR="${A_TUN_CIDR:-10.0.0.1/24}"
B_TUN_CIDR="${B_TUN_CIDR:-10.0.0.2/24}"

TRIALS="${TRIALS:-5}"                
TIMEOUT_SEC="${TIMEOUT_SEC:-20}"     
PAUSE_BETWEEN="${PAUSE_BETWEEN:-2}"  
COLD="${COLD:-A}"                    
OUT="${OUT:-results_cold_container.csv}"
QUIET="${QUIET:-1}"                  # 1 = without print

# ====== option for speed ======
DOCKER_STOP_TIMEOUT="${DOCKER_STOP_TIMEOUT:-0}"    
PARALLEL_RESTART="${PARALLEL_RESTART:-1}"         
PING_TIMEOUT="${PING_TIMEOUT:-1}"                 
PING_NODNS="${PING_NODNS:-1}"                     
WAIT_LOOPS="${WAIT_LOOPS:-60}"                    
WAIT_SLEEP="${WAIT_SLEEP:-0.1}"                   

# ====== deliver netem setting ======
APPLY_NETEM="${APPLY_NETEM:-0}"
A_NETEM="${A_NETEM:-}"   
B_NETEM="${B_NETEM:-}"

# ===== logger =====
log(){ [[ "$QUIET" -eq 1 ]] || echo "$*"; }

# ===== helper function =====
need(){ command -v "$1" >/dev/null 2>&1 || { echo "ERR: '$1' not found"; exit 1; }; }
need awk

docker_ok(){ $DOCKER ps >/dev/null 2>&1 || { echo "ERR: docker not available"; exit 1; }; }
running(){ $DOCKER inspect -f '{{.State.Running}}' "$1" 2>/dev/null | grep -q true; }
restart_c(){ $DOCKER restart --time "${DOCKER_STOP_TIMEOUT}" "$1" >/dev/null; }

wait_running(){
  local c="$1" j
  for ((j=1;j<=WAIT_LOOPS;j++)); do running "$c" && return 0; sleep "$WAIT_SLEEP"; done
  echo "ERR: container $c not running after restart"; exit 1
}

uapi_ready(){
  local c="$1" wgif="$2"
  $DOCKER exec "$c" sh -lc "socat -t0.2 - UNIX-CONNECT:/var/run/wireguard/${wgif}.sock </dev/null >/dev/null 2>&1"
}
wait_uapi(){
  local c="$1" wgif="$2" j
  for ((j=1;j<=WAIT_LOOPS;j++)); do uapi_ready "$c" "$wgif" && return 0; sleep "$WAIT_SLEEP"; done
  echo "ERR: UAPI not ready in $c (/var/run/wireguard/${wgif}.sock)"; exit 1
}

iface_ready(){ local c="$1" wgif="$2"; $DOCKER exec "$c" sh -lc "ip link show ${wgif} >/dev/null 2>&1"; }
wait_iface(){
  local c="$1" wgif="$2" j
  for ((j=1;j<=WAIT_LOOPS;j++)); do iface_ready "$c" "$wgif" && return 0; sleep "$WAIT_SLEEP"; done
  echo "ERR: iface ${wgif} not ready in $c"; exit 1
}

ensure_stack_A(){
  $DOCKER exec "$A" sh -lc "
    ip addr replace ${A_TUN_CIDR} dev ${WGIF_A} || true
    ip link set ${WGIF_A} up || true
    ip route replace ${B_TUN_IP}/32 dev ${WGIF_A} || true
  "
}
ensure_stack_B(){
  $DOCKER exec "$B" sh -lc "
    ip addr replace ${B_TUN_CIDR} dev ${WGIF_B} || true
    ip link set ${WGIF_B} up || true
    ip route replace ${A_TUN_IP}/32 dev ${WGIF_B} || true
  "
}

applied_tag(){
  local qa qb da la db lb
  qa="$($DOCKER exec "$A" tc qdisc show dev eth0 2>/dev/null | tr '\n' ' ')"
  qb="$($DOCKER exec "$B" tc qdisc show dev eth0 2>/dev/null | tr '\n' ' ')"
  da="$(awk '{for(i=1;i<=NF;i++) if($i=="delay"){print $(i+1); exit}}' <<<"$qa")"
  la="$(awk '{for(i=1;i<=NF;i++) if($i=="loss"){print $(i+1); exit}}' <<<"$qa")"
  db="$(awk '{for(i=1;i<=NF;i++) if($i=="delay"){print $(i+1); exit}}' <<<"$qb")"
  lb="$(awk '{for(i=1;i<=NF;i++) if($i=="loss"){print $(i+1); exit}}' <<<"$qb")"
  [[ -z "${da:-}" ]] && da="0ms"; [[ -z "${la:-}" ]] && la="0%";
  [[ -z "${db:-}" ]] && db="0ms"; [[ -z "${lb:-}" ]] && lb="0%";
  printf "A:%s/%s;B:%s/%s" "$da" "$la" "$db" "$lb"
}

# --- netem ---
apply_netem_one(){ # $1=container, $2=spec
  if [[ -n "${2:-}" ]]; then
    $DOCKER exec "$1" sh -lc "tc qdisc replace dev eth0 root netem $2 || true"
  else
    $DOCKER exec "$1" sh -lc "tc qdisc del dev eth0 root >/dev/null 2>&1 || true"
  fi
}
apply_netem(){
  [[ "$APPLY_NETEM" -eq 1 ]] || return 0
  apply_netem_one "$A" "$A_NETEM"
  apply_netem_one "$B" "$B_NETEM"
}

measure_one(){
  $DOCKER exec "$A" bash -lc '
    sudo() { "$@"; }; export -f sudo;
    WGIF="'"$WGIF_A"'"; PEER="'"$B_TUN_IP"'";
    H0=$(printf "get=1\n\n" | socat -t0.2 - UNIX-CONNECT:/var/run/wireguard/${WGIF}.sock \
         | awk -F= "/last_handshake_time_sec/{s=\$2}/last_handshake_time_nsec/{n=\$2} END{if(s==\"\\\"\" || s==\"\") print 0; else printf \"%s%09d\\n\", s, n}")
    S=$(date +%s%N)
    
    ping '"$([ "$PING_NODNS" = "1" ] && printf -- "-n" )"' -c1 -W '"$PING_TIMEOUT"' "$PEER" >/dev/null 2>&1 || true
    for i in {1..200}; do
      H=$(printf "get=1\n\n" | socat -t0.2 - UNIX-CONNECT:/var/run/wireguard/${WGIF}.sock \
           | awk -F= "/last_handshake_time_sec/{s=\$2}/last_handshake_time_nsec/{n=\$2} END{if(s==\"\\\"\" || s==\"\") print 0; else printf \"%s%09d\\n\", s, n}")
      if [ "$H" -gt "$H0" ]; then
        ms=$(( (H - S)/1000000 )); [ "$ms" -lt 0 ] && ms=0
        echo "$ms"; exit 0
      fi
      sleep 0.1
    done
    echo "FAIL"; exit 2
  '
}

cold_restart(){
  case "$COLD" in
    A|a)
      log "[cold] restarting $A"
      restart_c "$A"
      wait_running "$A"
      ;;
    B|b)
      log "[cold] restarting $B"
      restart_c "$B"
      wait_running "$B"
      ;;
    BOTH|both)
      log "[cold] restarting $A and $B"
      if [ "$PARALLEL_RESTART" -eq 1 ]; then
        (restart_c "$A") &
        (restart_c "$B") &
        wait

        (wait_running "$A") &
        (wait_running "$B") &
        wait
      else
        restart_c "$A"; wait_running "$A"
        restart_c "$B"; wait_running "$B"
      fi
      ;;
    *) echo "ERR: COLD must be A|B|BOTH (got '$COLD')"; exit 1;;
  esac
}

wait_ready_both(){
  
  wait_uapi "$A" "$WGIF_A" || true
  wait_iface "$A" "$WGIF_A" || true
  wait_uapi "$B" "$WGIF_B" || true
  wait_iface "$B" "$WGIF_B" || true
  ensure_stack_A
  ensure_stack_B
}

append_header_if_needed(){ [[ -s "$OUT" ]] || echo "trial,handshake_ms,applied" > "$OUT"; }

# ===== main =====
docker_ok
running "$A" || { echo "ERR: $A not running"; exit 1; }
running "$B" || { echo "ERR: $B not running"; exit 1; }

append_header_if_needed
APPLIED="$(applied_tag)"

for ((i=1;i<=TRIALS;i++)); do
  log "=== Trial $i/$TRIALS (COLD=$COLD, $APPLIED) ==="
  cold_restart
  wait_ready_both
  apply_netem            
  APPLIED="$(applied_tag)"
  ms="$(measure_one)"
  
  echo "$i,$ms,$APPLIED" >> "$OUT"
  (( i < TRIALS )) && sleep "$PAUSE_BETWEEN"
done


log ""
if [[ "$QUIET" -eq 0 ]]; then
  column -s, -t "$OUT" || true
  echo "Saved: $OUT"
fi
