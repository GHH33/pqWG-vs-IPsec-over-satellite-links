#!/usr/bin/env bash
set -euo pipefail

WGIF=${WGIF:-wgA}
CONF=${CONF:-/etc/pqwg/peer.conf}
MY_WG_IP_CIDR=${MY_WG_IP_CIDR:-10.0.0.1/24}
SOCK=/var/run/wireguard/${WGIF}.sock
LOG_LEVEL=${LOG_LEVEL:-verbose}

mkdir -p /var/run/wireguard
/usr/local/bin/wireguard -f -c "$CONF" "$WGIF" > /var/log/pqwg.log 2>&1 &

# UAPI socket 
for i in {1..100}; do
  [[ -S "$SOCK" ]] && break
  sleep 0.1
done
if [[ ! -S "$SOCK" ]]; then
  echo "[FATAL] UAPI socket not created: $SOCK" >&2
  tail -n 200 /var/log/pqwg.log || true
  exit 1
fi

# generate interface
for i in {1..50}; do
  ip link show "$WGIF" >/dev/null 2>&1 && break
  sleep 0.1
done
if ! ip link show "$WGIF" >/dev/null 2>&1; then
  echo "[FATAL] interface $WGIF not found after daemon start" >&2
  tail -n 200 /var/log/pqwg.log || true
  exit 1
fi

ip addr add "$MY_WG_IP_CIDR" dev "$WGIF" || true
ip link set "$WGIF" up

tail -F /var/log/pqwg.log
