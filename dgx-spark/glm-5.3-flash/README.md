# GLM-5.3-Flash-NVFP4 on 2x DGX Spark

`LibertAIDAI/GLM-5.3-Flash-NVFP4` (multimodal: text + image + video) served with vLLM + Ray,
TP=2 across both Sparks, OpenAI-compatible API on `:8888`. It is built on the upstream recipe
[MiaAI-Lab/GLM-5.3-Flash-NVFP4-Dual-DGX-Spark](https://github.com/MiaAI-Lab/GLM-5.3-Flash-NVFP4-Dual-DGX-Spark)
at a pinned commit, plus one local patch and our cluster config.

> **Shares port 8888 with [`deepseek-v4-vllm/`](../deepseek-v4-vllm/).** Only one of the two
> services can run at a time. As of 2026-12-04, `deepseek-v4-flash.service` is still the one
> enabled at boot. GLM is started by hand, and its watchdog timer is off.

## Status (2026-12-04)

| | |
|---|---|
| Served model name | `LibertAIDAI/GLM-5.3-Flash-NVFP4` |
| Image | `mia/glm53-flash-spark:mm-ray-v1` (built locally by upstream `files/build.sh`) |
| Weights | 181 GiB, 121 shards, in the HF cache on **both** nodes |
| MoE backend | marlin (eager); native NVFP4 kernels fall back on `sm_121` |
| KV cache | bf16 (`KV_CACHE_DTYPE=auto`), about 285k tokens |
| Max context | 196,608 (model is 1M-native; upstream default 262,144) |
| Decode | about 31 tok/s end-to-end on a 400-token reply (`smoke-glm53.py`) |
| Cold start | about 13 min (rank 0 loads weights in about 10 min) |

## Layout

| Path | Installed to | What |
|---|---|---|
| `patches/0001-spark-cluster-fixes.patch` | applied to `~/glm53-flash/start.sh` | Local changes to the upstream launcher (see below) |
| `config/glm53-cluster.env` | `~/glm53-flash/glm53-cluster.env` | Cluster IPs, CX-7 NICs, NCCL caps, KV/context overrides |
| `scripts/serve-glm53-flash.sh` | `~/` | systemd `ExecStart` wrapper around `start.sh` |
| `scripts/stop-glm53-flash.sh` | `~/` | Stops both ranks. **Use this, not bare `stop.sh`** (see Gotchas) |
| `scripts/glm53-wait-cluster.sh` | `~/` | `ExecStartPre`: waits for node 2 and the fabric |
| `scripts/smoke-glm53.py` | `~/glm53-flash/` | Text, image, and decode-speed check against the live API |
| `systemd/*` | `~/.config/systemd/user/` | Service, watchdog service, and 60 s watchdog timer |
| `install.sh` | | Clones the pinned recipe, applies the patch, installs all of the above |

The watchdog reuses [`deepseek-v4-vllm/scripts/deepseek-v4-flash-watchdog.sh`](../deepseek-v4-vllm/scripts/deepseek-v4-flash-watchdog.sh).
`install.sh` copies it to `~/` as well.

## Rebuild

```bash
./install.sh                                    # idempotent; starts nothing
cd ~/glm53-flash && WORKER_SSH=192.168.100.11 ./files/build.sh   # image on both nodes (once)
# weights: upstream download.sh, or let start.sh download and rsync to node 2 on first run
systemctl --user stop deepseek-v4-flash         # frees :8888
sleep 20                                        # see the NCCL gotcha below
systemctl --user start glm-5.3-flash            # about 13 min
python3 ~/glm53-flash/smoke-glm53.py
```

To make GLM the boot default instead of DeepSeek:
`systemctl --user disable deepseek-v4-flash.service deepseek-v4-flash-watchdog.timer && systemctl --user enable glm-5.3-flash.service glm-5.3-flash-watchdog.timer`.

## What the patch changes

1. **Passes `NCCL_MAX_NCHANNELS` / `NCCL_MIN_NCHANNELS` through to both containers.** Node 2's
   kernel caps `ibv_reg_mr` at about 200 memory regions, and the default 64 channels exhaust
   it during `ncclCommInitRank`. See [`deepseek-v4-vllm/README.md` §7.5](../deepseek-v4-vllm/README.md).
2. **Sets `RAY_memory_monitor_refresh_ms=0` in both containers.** GB10 memory is unified,
   so Ray's memory monitor counts the model's GPU allocations as host RAM. During warmup,
   node 1 reached 95.2% and Ray SIGKILLed rank 0 (threshold 0.95). vLLM logs only
   `RayWorkerProc rank=[0] died unexpectedly`, and the kernel log is clean. The real reason is
   only in `raylet.out` inside the head container:

   ```bash
   docker cp glm53-flash-head:/tmp/ray/session_latest/logs /tmp/raylogs
   grep -A2 'OOM kill reason' /tmp/raylogs/raylet.out
   ```

## Config overrides and why

- **`KV_CACHE_DTYPE=auto` (bf16 instead of fp8).** With an fp8 KV cache, warmup dies in
  FlashInfer's sparse-MLA plan with `ValueError: MLA kv_data_type torch.uint8 is not supported`:
  vLLM in this image passes the uint8 storage dtype. bf16 doubles KV bytes per token.
- **`MAX_MODEL_LEN=196608`.** With bf16 KV, node 1 has about 3.6–4.0 GiB of KV at
  `GPU_MEM_UTIL=0.84`. A 262,144-token request needs 3.62 GiB and failed by 0.05 GiB.
  Revert both overrides together once fp8 KV works, which would need a one-line patch to vLLM in the image.
- FlashInfer autotune is **on** (upstream default). It was briefly disabled while chasing
  the rank-0 deaths. It runs fine with the Ray monitor off and made no measurable speed difference.

## Gotchas

- **Transient NCCL `unhandled system error` at init.** This happened twice, both times when
  the service started immediately after the previous containers were removed.
  `nccl-repro.sh` passed right afterwards, and starting about 20 s later worked. The root cause
  is not known. If it recurs, set `NCCL_DEBUG=INFO` in `glm53-cluster.env` to capture the
  reason; the default `WARN` level logged nothing useful.
- **Bare `~/glm53-flash/stop.sh` does not read `glm53-cluster.env`.** It defaults
  `WORKER_SSH` to a host that is not node 2, so node 2's worker keeps running and holds that
  GPU. `stop-glm53-flash.sh` sources the env first.
- The head writes per-rank engine stdout only inside the container
  (`/tmp/ray/session_latest/logs/worker-*.{out,err}`), and `start.sh` deletes the container
  on its next run. Copy the logs out before restarting after a failure.

## Clients

pi (`~/.pi/agent/models.json`, under the existing `vllm` provider at `http://127.0.0.1:8888/v1`):

```json
{
  "id": "LibertAIDAI/GLM-5.3-Flash-NVFP4",
  "name": "GLM 5.3 Flash NVFP4 (2x DGX Spark)",
  "reasoning": true,
  "thinkingLevelMap": { "minimal": null, "low": "low", "medium": null, "high": "high", "xhigh": null, "max": "max" },
  "input": ["text", "image"],
  "contextWindow": 196608,
  "maxTokens": 32768,
  "cost": { "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0 },
  "compat": {
    "supportsThinkingTokenBudget": false,
    "thinkingFormat": "chat-template",
    "chatTemplateKwargs": { "reasoning_effort": { "$var": "thinking.effort", "omitWhenOff": true } }
  }
}
```

GLM's chat template always thinks. It accepts only `reasoning_effort` values `low` and `high`,
and anything else (including omitting it) means `max`. Thinking "off" in a client therefore
means max effort. Use `low` for quick tasks.
