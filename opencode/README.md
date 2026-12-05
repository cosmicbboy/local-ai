# OpenCode

[OpenCode](https://opencode.ai) configuration for the local DGX Spark models, the QwenCloud token-plan API, and Ollama.

## Providers

| Provider | Endpoint | Key | Models |
|----------|----------|-----|--------|
| `dgx-spark` | `http://100.70.69.103:8888/v1` (local) | `EMPTY` | `deepseek-v4-flash-0731`, `LibertAIDAI/GLM-5.3-Flash-NVFP4`, `Qwen/Qwen4-35B-A3B-FP8` (one live at a time) |
| `qwen-token-plan` | `https://token-plan.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1` (cloud) | `QWEN_TOKEN_PLAN_API_KEY` | `deepseek-v4-pro`, `deepseek-v4-flash-0731`, `glm-5.2` |
| `ollama` | `http://localhost:11435/v1` | — | `glm-4.7-flash`, `qwen3-coder-next` (auto-launched) |

## DGX Spark models (`dgx-spark` provider)

All three local services answer on the same address, `http://100.70.69.103:8888/v1` (Tailscale;
use `http://127.0.0.1:8888/v1` on node 1). **Only one runs at a time**: start one with
`systemctl --user start <unit>` on node 1 and the others stop. Pick the matching model in the client.

| Model id | Service (node 1) | Context | Input | Thinking levels |
|---|---|---|---|---|
| `deepseek-v4-flash-0731` | `deepseek-v4-flash.service` | 1M | text | off, low, high, max |
| `LibertAIDAI/GLM-5.3-Flash-NVFP4` | `glm-5.3-flash.service` | 196k | text, image | low, high, max |
| `Qwen/Qwen4-35B-A3B-FP8` | `qwen4.service` | 655k | text, image | off, low, high, xhigh |

Thinking levels are opencode **variants** (`--variant`, or the variant switcher in the TUI). Each
variant sets what the model's template reads:

- **DeepSeek**: `chat_template_kwargs` `{thinking, reasoning_effort}`.
- **GLM**: `chat_template_kwargs.reasoning_effort`. No off switch; with no variant it thinks at max.
- **Qwen4**: `reasoningEffort`, sent as `reasoning_effort` (`none` = off). With no variant it
  thinks at high.

```bash
opencode run -m dgx-spark/Qwen/Qwen4-35B-A3B-FP8 --variant off "..."
```

> opencode 1.15.3's one-shot `opencode run` sometimes prints nothing even though the model
> answered (checked by proxying the stream). The TUI is unaffected.

Check which one is live: `curl -s http://100.70.69.103:8888/v1/models`. Recipes:
[`deepseek-v4-vllm`](../dgx-spark/deepseek-v4-vllm/), [`glm-5.3-flash`](../dgx-spark/glm-5.3-flash/),
[`qwen4-35b`](../dgx-spark/qwen4-35b/).

Default model is the locally‑hosted `dgx-spark/deepseek-v4-flash-0731`.

## Install

1. Install OpenCode (see https://opencode.ai/docs/).
2. Copy the config into place:

```bash
mkdir -p ~/.config/opencode
cp opencode.json ~/.config/opencode/opencode.json
```

3. Make sure the QwenCloud key is exported when you launch OpenCode:

```bash
export QWEN_TOKEN_PLAN_API_KEY="sk-..."
```

The `apiKey` field uses OpenCode's `${env:QWEN_TOKEN_PLAN_API_KEY}` reference, so OpenCode reads
the key from your environment — nothing secret is stored on disk.

## Use

- Default: `opencode` → uses the local DGX Spark model.
- Pick a cloud model: use the model switcher inside OpenCode, or set
  `"model": "qwen-token-plan/deepseek-v4-pro"` at the top of `opencode.json`.
- Ollama models appear automatically if you have Ollama running on port `11435`.

## Notes for rehydration

- The DGX Spark box's IP (`100.70.69.103`) is a Tailscale LAN address — update it if the box
  moves or the machine joins a different tailnet.
- `opencode.json` is secret‑free (the cloud key is env‑referenced and the local key is `EMPTY`),
  so it's safe to commit.
