#!/usr/bin/env bash
# Install the GLM-5.3-Flash service on node 1 (spark-a7e9). Idempotent.
#
#   1. clone MiaAI-Lab/GLM-5.3-Flash-NVFP4-Dual-DGX-Spark at the pinned commit to ~/glm53-flash
#   2. apply patches/0001-spark-cluster-fixes.patch
#   3. copy config/glm53-cluster.env, the wrapper scripts and the systemd user units into place
#
# It does not download weights, build images, or start anything. See README.md.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RECIPE_URL=https://github.com/MiaAI-Lab/GLM-5.3-Flash-NVFP4-Dual-DGX-Spark.git
RECIPE_REV=aed98a13ca75140d2691cc5c651ea5817d9a3e44
DEST="$HOME/glm53-flash"
UNITS="$HOME/.config/systemd/user"

if [ ! -d "$DEST/.git" ]; then
  git clone -q "$RECIPE_URL" "$DEST"
fi
cd "$DEST"
if git apply --reverse --check "$HERE/patches/0001-spark-cluster-fixes.patch" 2>/dev/null; then
  echo "patch already applied"
else
  git checkout -q "$RECIPE_REV"
  git apply "$HERE/patches/0001-spark-cluster-fixes.patch"
  echo "checked out $RECIPE_REV and applied the Spark cluster patch"
fi

install -m 0644 "$HERE/config/glm53-cluster.env" "$DEST/glm53-cluster.env"
for s in serve-glm53-flash.sh stop-glm53-flash.sh glm53-wait-cluster.sh; do
  install -m 0755 "$HERE/scripts/$s" "$HOME/$s"
done
install -m 0755 "$HERE/scripts/smoke-glm53.py" "$DEST/smoke-glm53.py"
# The watchdog script is shared with the DeepSeek service.
install -m 0755 "$HERE/../deepseek-v4-vllm/scripts/deepseek-v4-flash-watchdog.sh" "$HOME/deepseek-v4-flash-watchdog.sh"

mkdir -p "$UNITS"
install -m 0644 "$HERE"/systemd/glm-5.3-flash.service "$HERE"/systemd/glm-5.3-flash-watchdog.service \
  "$HERE"/systemd/glm-5.3-flash-watchdog.timer "$UNITS/"
systemctl --user daemon-reload
echo "installed. next: weights + image (README §2), then: systemctl --user start glm-5.3-flash"
