# Qwen4-35B-A3B-FP8: two replicas behind a load balancer

`Qwen/Qwen4-35B-A3B-FP8` served on the 2× DGX Spark pair as **two independent vLLM replicas**
(one per Spark, TP=1) behind an nginx load balancer on node 1. Same OpenAI API address as the
other services: `http://192.168.100.10:8888/v1` (or `127.0.0.1:8888` on node 1).

The model fits on one Spark (about 40 GB on the GPU plus a 20.5 GB N-gram embedding table in host
RAM), so two copies beat one TP=2 copy: no NCCL or Ray, and twice the concurrency.

| | |
|---|---|
| Status | Working, 2026-12-04. **Boot default since 2026-12-05** (replaces DeepSeek V4). |
| Image | `vllm/vllm-openai:qwen4`, flags from the [vLLM recipe](https://recipes.vllm.ai/Qwen/Qwen4-35B-A3B?hardware=dgx_spark_gb10) for `dgx_spark_gb10` |
| Context | 655,360 tokens (pinned; see gotchas) |
| Single stream | 43–46 tok/s end-to-end on a 400-token reply |
| Throughput | 16 per node: 487 tok/s total, 15 tok/s each. 32 per node: 515 tok/s total, 8 tok/s each. Both GPUs at 96%. |
| Cold start | About 2.5 min |
| Features | Text, image input, tool calls (`qwen4` parser), reasoning (`qwen4` parser, `reasoning_effort` none/low/high/xhigh), MTP speculative decoding (3 tokens) |

## Layout

```
               node 1 (spark-a7e9)                          node 2 (spark-17d7)
 client ──► :8888 nginx (qwen4-lb.service) ──least_conn──┬──► :8890 vLLM (qwen4-35b.service)
                                                          └──► :8890 vLLM (qwen4-35b.service)
            qwen4.service (control unit) ── ssh ──────────────► starts/stops node 2's replica
```

| File | Installed to | What |
|---|---|---|
| `scripts/serve-qwen4.sh` | `~/qwen4-35b/` (both nodes) | Runs one replica in the foreground. Drops the page cache first. |
| `config/qwen4.env` | `~/qwen4-35b/` (both nodes) | Port, memory share, context length, MTP tokens |
| `systemd/qwen4-35b.service` | both nodes | One replica. Restarts on failure (3 tries in 3 h) without touching the other node. |
| `systemd/qwen4.service` | node 1 | Control unit: start/stop this one. Pulls in node 1's replica and the LB, and starts node 2's replica over ssh. Conflicts with DeepSeek and GLM. |
| `systemd/qwen4-lb.service`, `lb/nginx.conf` | node 1 | nginx:alpine on `:8888`, least-connections, SSE passthrough, 1 h timeouts, `X-Upstream` header |
| `systemd/qwen4-35b-watchdog.{service,timer}` | node 1 | Shared API watchdog for node 1's replica (timer enabled) |
| `scripts/smoke-qwen4.py` | `~/qwen4-35b/` | Text, reasoning, image, tool call, decode speed, and concurrency across both replicas |

## Install

1. **Image**, on both nodes: `docker pull vllm/vllm-openai:qwen4` and `docker pull nginx:alpine` (node 1).
2. **Weights**, on node 1: `hf download Qwen/Qwen4-35B-A3B-FP8`. Copy to node 2 with links resolved
   (the hf client keeps blobs in a shared `hub/blobs/` store, so `rsync -a` copies dangling links):

   ```bash
   M=.cache/huggingface/hub/models--Qwen--Qwen4-35B-A3B-FP8
   ssh 192.168.100.11 mkdir -p ~/$M/snapshots
   rsync -aL --info=progress2 ~/$M/snapshots/ 192.168.100.11:$M/snapshots/
   rsync -a ~/$M/refs 192.168.100.11:$M/
   ```

3. **Units**: `./install.sh` on node 1, `./install.sh --replica` on node 2.
4. **Start**, on node 1: `systemctl --user start qwen4.service`. Starting it stops DeepSeek or GLM.
5. **Check**: `python3 ~/qwen4-35b/smoke-qwen4.py` (add `--concurrency 32` to load both GPUs).

Stop with `systemctl --user stop qwen4.service`.

## Boot default

Qwen4 is the service that starts on boot (since 2026-12-05). Both nodes need `Linger=yes`.

```bash
# node 1
systemctl --user disable deepseek-v4-flash.service deepseek-v4-flash-watchdog.timer
systemctl --user enable qwen4.service qwen4-35b-watchdog.timer
# node 2: start its replica on its own boot too, so it comes up even if node 1's
# boot-time ssh runs before node 2 is reachable
systemctl --user enable qwen4-35b.service
```

Starting DeepSeek or GLM by hand still works: it stops Qwen4 on both nodes until the next reboot.
To go back to DeepSeek at boot, reverse the node 1 lines and run
`systemctl --user disable qwen4-35b.service` on node 2.

## Gotchas

- **Pin `MAX_MODEL_LEN`.** `auto` sized the two nodes differently (718,080 vs 724,608), so a long
  request could fail depending on which replica it hit. Both use 655,360.
- **Reasoning is on by default** (high effort). Send `reasoning_effort: "none"` to turn it off.
  The pi config maps pi's "off" to that; without it, "off" still thinks.
- **Prefix caches are per replica.** A follow-up turn may land on the other node and re-prefill.
  `least_conn` spreads load evenly; switch to `hash $remote_addr consistent;` in `lb/nginx.conf`
  if one client's cache hits matter more than balance.
- **The LB retries only requests that never reached a replica** (`proxy_next_upstream error`).
  A replica that fails is skipped for 30 s.
- **Which node answered:** `curl -sI localhost:8888/v1/models | grep X-Upstream`.
- **Node 2 drift** (kernel 7.0, NCCL memory-region ceiling) does not affect this service: it does
  not use NCCL across nodes.

## Clients

pi and opencode configs for this and the other two services are in [`../../pi/`](../../pi/) and
[`../../opencode/`](../../opencode/).
