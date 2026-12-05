#!/usr/bin/env bash
# Install the Qwen4-35B-A3B two-replica service. Idempotent.
#
#   ./install.sh          on node 1 (spark-a7e9): replica + nginx LB + control unit + watchdog
#   ./install.sh --replica on node 2 (spark-17d7): replica only
#
# It does not pull the image, download weights, or start anything. See README.md.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="$HOME/qwen4-35b"
UNITS="$HOME/.config/systemd/user"
ROLE="${1:-}"

mkdir -p "$DEST/lb" "$UNITS"
install -m 0644 "$HERE/config/qwen4.env" "$DEST/qwen4.env"
install -m 0755 "$HERE/scripts/serve-qwen4.sh" "$DEST/serve-qwen4.sh"
install -m 0755 "$HERE/scripts/smoke-qwen4.py" "$DEST/smoke-qwen4.py"
install -m 0644 "$HERE/systemd/qwen4-35b.service" "$UNITS/"

if [ "$ROLE" != "--replica" ]; then
  install -m 0644 "$HERE/lb/nginx.conf" "$DEST/lb/nginx.conf"
  # The watchdog script is shared with the DeepSeek and GLM services.
  install -m 0755 "$HERE/../deepseek-v4-vllm/scripts/deepseek-v4-flash-watchdog.sh" "$HOME/deepseek-v4-flash-watchdog.sh"
  install -m 0644 "$HERE"/systemd/qwen4.service "$HERE"/systemd/qwen4-lb.service \
    "$HERE"/systemd/qwen4-35b-watchdog.service "$HERE"/systemd/qwen4-35b-watchdog.timer "$UNITS/"
fi
systemctl --user daemon-reload
if [ "$ROLE" = "--replica" ]; then
  echo "installed replica. start it from node 1: systemctl --user start qwen4.service"
else
  echo "installed node 1. run './install.sh --replica' on node 2, then: systemctl --user start qwen4.service"
fi
