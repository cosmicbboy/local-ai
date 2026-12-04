#!/usr/bin/env bash
# Serve GLM-5.3-Flash-NVFP4 (320B MoE / 18B active, native image+video) across both
# DGX Sparks with the MiaAI-Lab Ray TP=2 recipe. API: http://<node1>:8888/v1,
# model name "LibertAIDAI/GLM-5.3-Flash-NVFP4".
#
# Wraps ~/glm53-flash/start.sh (MiaAI-Lab/GLM-5.3-Flash-NVFP4-Dual-DGX-Spark, patched
# with NCCL_MAX_NCHANNELS passthrough) with:
#   - this cluster's IPs / NICs / NCCL caps from ~/glm53-flash/glm53-cluster.env
#   - a drop_caches sidecar on both nodes during weight load (same GB10 page-cache
#     wedge the DeepSeek service hit: ~91 GiB/rank of weights read through the page
#     cache leaves the UMA pool too short for cudaMalloc).
#
#   serve-glm53-flash.sh          start (exits 3 if already healthy)
#   stop-glm53-flash.sh           stop both ranks
set -euo pipefail
REPO="${GLM53_REPO:-$HOME/glm53-flash}"
ENV_FILE="${GLM53_ENV:-$REPO/glm53-cluster.env}"
NODES=(192.168.100.10 192.168.100.11)
IMG=mia/glm53-flash-spark:mm-ray-v1
SIDECAR=glm53-dropcaches

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

if curl -fsS -m 5 "http://127.0.0.1:${PORT:-8888}/health" >/dev/null 2>&1 &&
   docker inspect -f '{{.State.Running}}' glm53-flash-head 2>/dev/null | grep -q true; then
  echo "glm53-flash already healthy on :${PORT:-8888}"
  exit 3
fi

sidecar_up() {
  local h
  for h in "${NODES[@]}"; do
    ssh -o BatchMode=yes "$h" "docker rm -f $SIDECAR >/dev/null 2>&1; docker run -d --rm --privileged --name $SIDECAR \
      --entrypoint sh $IMG -c 'while true; do sync; echo 3 > /proc/sys/vm/drop_caches; sleep 5; done' >/dev/null" \
      || echo "warning: drop_caches sidecar failed on $h" >&2
  done
}
sidecar_down() {
  local h
  for h in "${NODES[@]}"; do ssh -o BatchMode=yes "$h" "docker rm -f $SIDECAR >/dev/null 2>&1" || true; done
}
trap sidecar_down EXIT

# Nothing else may hold GPU memory: GLM needs ~91 GiB of each 128 GiB GB10.
ssh -o BatchMode=yes 192.168.100.11 'pkill -x ggml-rpc-server' || true

# The sidecar runs the serving image, so build/ship it before starting the sidecar.
if docker image inspect "$IMG" >/dev/null 2>&1 &&
   ssh -o BatchMode=yes 192.168.100.11 "docker image inspect $IMG >/dev/null 2>&1"; then
  sidecar_up
else
  echo "serving image missing on a node; start.sh will build it (no drop_caches sidecar this run)" >&2
fi

cd "$REPO"
./start.sh start
