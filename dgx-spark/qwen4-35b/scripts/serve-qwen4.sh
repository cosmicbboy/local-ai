#!/usr/bin/env bash
# One Qwen4-35B-A3B-FP8 replica on THIS DGX Spark (TP=1), vLLM, OpenAI API on $PORT (8890).
# The same script runs on both nodes; nginx on node 1 (qwen4-lb.service) balances :8888.
# Runs the container in the foreground so systemd (qwen4-35b.service) owns its lifetime.
#
# Flags follow the vLLM recipe rendered for hardware=dgx_spark_gb10
# (https://recipes.vllm.ai/Qwen/Qwen4-35B-A3B?hardware=dgx_spark_gb10):
#   - fp8 KV (nvfp4 KV is unsupported on sm_121), indexer KV fp8
#   - --gpu-memory-utilization 0.75: GB10 memory is unified; the 20.5 GB N-gram embedding
#     table is offloaded to host RAM by default and needs that headroom
#   - MTP speculative decoding, 3 tokens
#   - VLLM_ENGINE_READY_TIMEOUT_S=1800: first start on Spark can exceed the 600s default
set -euo pipefail

ENV_FILE="${QWEN4_ENV:-$HOME/qwen4-35b/qwen4.env}"
# shellcheck disable=SC1090
[ -f "$ENV_FILE" ] && { set -a; source "$ENV_FILE"; set +a; }

IMAGE="${IMAGE:-vllm/vllm-openai:qwen4}"
NAME="${CONTAINER:-qwen4-35b}"
MODEL="${MODEL:-Qwen/Qwen4-35B-A3B-FP8}"
PORT="${PORT:-8890}"
GPU_MEM_UTIL="${GPU_MEM_UTIL:-0.75}"
MAX_MODEL_LEN="${MAX_MODEL_LEN:-auto}"
MTP_TOKENS="${MTP_TOKENS:-3}"
HF_CACHE="${HF_CACHE:-$HOME/.cache/huggingface}"

docker rm -f "$NAME" >/dev/null 2>&1 || true

# GB10: weight load can wedge in cuMemcpyHtoDAsync with a full page cache (see
# dgx-spark/deepseek-v4-vllm). No sudo on these nodes, so drop caches from a privileged container.
docker run --rm --privileged --entrypoint sh "$IMAGE" -c 'sync; echo 3 > /proc/sys/vm/drop_caches' \
    || echo "[qwen4] warning: drop_caches failed; continuing"

# shellcheck disable=SC2086
exec docker run --rm --name "$NAME" \
    --gpus all --network host --ipc host \
    --ulimit memlock=-1 --ulimit stack=67108864 \
    -v "$HF_CACHE:/root/.cache/huggingface" \
    -v qwen4-vllm-cache:/root/.cache/vllm \
    -e HF_HUB_OFFLINE="${HF_HUB_OFFLINE:-1}" \
    -e VLLM_USE_RUST_FRONTEND=1 \
    -e VLLM_ENGINE_READY_TIMEOUT_S="${READY_TIMEOUT:-1800}" \
    "$IMAGE" \
    "$MODEL" \
    --host 0.0.0.0 --port "$PORT" \
    --trust-remote-code \
    --enable-prefix-caching \
    --tensor-parallel-size 1 \
    --max-model-len "$MAX_MODEL_LEN" \
    --disable-flashinfer-autotune \
    --attention-config.indexer_kv_dtype fp8 \
    --kv-cache-dtype fp8 \
    --gpu-memory-utilization "$GPU_MEM_UTIL" \
    --enable-auto-tool-choice \
    --tool-call-parser qwen4 \
    --reasoning-parser qwen4 \
    --speculative-config "{\"method\":\"mtp\",\"num_speculative_tokens\":${MTP_TOKENS},\"index_share_for_mtp_iteration\":true}" \
    ${EXTRA_ARGS:-}
