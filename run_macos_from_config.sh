#!/usr/bin/env bash
set -euo pipefail

CONFIG_PATH="${1:-./autodbi.config.json}"

if [[ ! -f "$CONFIG_PATH" ]]; then
  echo "Config file not found: $CONFIG_PATH"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

python3 "$SCRIPT_DIR/switch_transfer_manager.py" --config "$CONFIG_PATH"
