#!/bin/bash
set -euo pipefail

CAROL=carol
MOON=moon

valid=(rsa ecdsa ed25519 dilithium2 dilithium3 dilithium5 falcon512 falcon1024)
base_dir="certificates"; mkdir -p "$base_dir"

for sig in "${valid[@]}"; do
  echo "[*] generating $sig certs"
  dir="$base_dir/$sig"; mkdir -p "$dir"; pushd "$dir" >/dev/null

  pki --gen --type "$sig" --outform pem > caKey.pem
  pki --self --type priv --in caKey.pem --ca --lifetime 3652 \
      --dn "C=CH, O=Cyber, CN=Cyber Root CA" --outform pem > caCert.pem

  pki --gen --type "$sig" --outform pem > moonKey.pem
  pki --issue --cacert caCert.pem --cakey caKey.pem --type priv --in moonKey.pem \
      --lifetime 1461 --dn "C=CH, O=Cyber, CN=moon.strongswan.org" \
      --san moon.strongswan.org --outform pem > moonCert.pem

  pki --gen --type "$sig" --outform pem > carolKey.pem
  pki --issue --cacert caCert.pem --cakey caKey.pem --type priv --in carolKey.pem \
      --lifetime 1461 --dn "C=CH, O=Cyber, CN=carol@strongswan.org" \
      --san carol@strongswan.org --outform pem > carolCert.pem

  popd >/dev/null
done

sig="${1:-}"
if [[ -n "$sig" ]]; then
  if [[ " ${valid[*]} " != *" $sig "* ]]; then
    echo "Invalid signature. Choose one of: ${valid[*]}"; exit 2
  fi
  echo "[*] installing $sig into containers"

  docker cp "$base_dir/$sig/caCert.pem"  "$CAROL:/etc/swanctl/x509ca/caCert.pem"
  docker cp "$base_dir/$sig/caCert.pem"  "$MOON:/etc/swanctl/x509ca/caCert.pem"

  docker cp "$base_dir/$sig/carolCert.pem" "$CAROL:/etc/swanctl/x509/carolCert.pem"
  docker cp "$base_dir/$sig/carolKey.pem"  "$CAROL:/etc/swanctl/pkcs8/carolKey.pem"

  docker cp "$base_dir/$sig/moonCert.pem"  "$MOON:/etc/swanctl/x509/moonCert.pem"
  docker cp "$base_dir/$sig/moonKey.pem"   "$MOON:/etc/swanctl/pkcs8/moonKey.pem"

  docker exec "$CAROL" bash -lc 'swanctl --reload-settings && swanctl --load-all'
  docker exec "$MOON"  bash -lc 'swanctl --reload-settings && swanctl --load-all'

  echo "[*] done. Try: docker exec $CAROL swanctl --initiate --ike home"
else
  echo "Certificates generated under ./$base_dir"
  echo "Pick one to install: $0 <${valid[*]}>"
fi
