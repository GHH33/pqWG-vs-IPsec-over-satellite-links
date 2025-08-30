#!/bin/bash
set -euo pipefail

run_swanctl() {
  if command -v swanctl >/dev/null 2>&1; then
    swanctl "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo swanctl "$@"
  else
    echo "ERROR: swanctl not found (and sudo not available)" >&2
    exit 1
  fi
}

output_file="${HOME}/reload_settings_output.txt"
{
  echo "=== $(date -Is) reload start ==="
  run_swanctl --reload-settings
  run_swanctl --load-creds       || true
  run_swanctl --load-authorities || true
  run_swanctl --load-pools       || true
  run_swanctl --load-conns       || true
  echo "=== $(date -Is) reload done ==="
} >> "$output_file" 2>&1

echo "Output saved to $output_file"
