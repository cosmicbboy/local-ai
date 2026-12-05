# Pi

[pi](https://github.com/earendil-works/pi-coding-agent) configuration for the local AI stack.

## Providers

| Provider | Endpoint | Key | Models |
|----------|----------|-----|--------|
| `dgx-spark` | `http://100.70.69.103:8888/v1` (local) | `EMPTY` | `deepseek-v4-flash-0731`, `LibertAIDAI/GLM-5.3-Flash-NVFP4`, `Qwen/Qwen4-35B-A3B-FP8` (one live at a time) |
| `qwen-token-plan` | `https://token-plan.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1` (cloud) | `QWEN_TOKEN_PLAN_API_KEY` | `deepseek-v4-flash-0731`, `deepseek-v4-pro`, `deepseek-v4-pro-0813`, `glm-5.2`, `qwen3.8-max` |

## DGX Spark models (`dgx-spark` provider)

All three local services answer on the same address, `http://100.70.69.103:8888/v1` (Tailscale;
use `http://127.0.0.1:8888/v1` on node 1). **Only one runs at a time**: start one with
`systemctl --user start <unit>` on node 1 and the others stop. Pick the matching model in the client.

| Model id | Service (node 1) | Context | Input | Thinking levels |
|---|---|---|---|---|
| `deepseek-v4-flash-0731` | `deepseek-v4-flash.service` | 1M | text | off, low, high, max |
| `LibertAIDAI/GLM-5.3-Flash-NVFP4` | `glm-5.3-flash.service` | 196k | text, image | low, high, max (off = template default, max) |
| `Qwen/Qwen4-35B-A3B-FP8` | `qwen4.service` | 655k | text, image | off, low, high, xhigh |

How pi sends the thinking level, per model (set in `models.json`):

- **DeepSeek**: `chat_template_kwargs.thinking` (on/off) and `chat_template_kwargs.reasoning_effort`.
- **GLM**: `chat_template_kwargs.reasoning_effort`. The template has no off switch; pi's "off"
  omits the field, which means max.
- **Qwen4**: top-level `reasoning_effort` via `thinkingLevelMap`. pi's "off" sends `none`.
  Without that mapping "off" would still think at high, the model's default.

```bash
pi --provider dgx-spark --model Qwen/Qwen4-35B-A3B-FP8 --thinking off
```

Check which one is live: `curl -s http://100.70.69.103:8888/v1/models`. Recipes:
[`deepseek-v4-vllm`](../dgx-spark/deepseek-v4-vllm/), [`glm-5.3-flash`](../dgx-spark/glm-5.3-flash/),
[`qwen4-35b`](../dgx-spark/qwen4-35b/).

Defaults (in `settings.json`): `dgx-spark` / `deepseek-v4-flash-0731` — the locally hosted model.

## Files

- `settings.json` → `~/.pi/agent/settings.json` — default provider/model, theme, packages.
- `models.json` → `~/.pi/agent/models.json` — the custom provider + model registry.
- `auth.json.example` → `~/.pi/agent/auth.json` — API key references (env‑only, no secrets).

> `models-store.json` (pi's cached remote catalog under `~/.pi/agent/`) is generated at runtime and
> is **not** committed — the essential, hand‑authored pieces are the three files above.

## Install / rehydrate

```bash
mkdir -p ~/.pi/agent
cp settings.json ~/.pi/agent/settings.json
cp models.json  ~/.pi/agent/models.json
cp auth.json.example ~/.pi/agent/auth.json
chmod 600 ~/.pi/agent/auth.json

# ensure the key is exported in your shell rc
export QWEN_TOKEN_PLAN_API_KEY="sk-..."
```

Then just run `pi` in any repo. The `pi-vision` and `pi-sessions` packages in `settings.json` are
pulled automatically by pi on first launch.

## Notes

- `auth.json` uses `apiKeyEnv` — a *reference* to the env var, so it's safe to version. Keep the
  real key in your shell profile or keychain.
- Update the DGX Spark `baseUrl` if the LAN box's Tailscale IP changes.
- The vision extension (`~/.pi/agent/extensions/pi-vision.json`) routes image understanding through
  `qwen-token-plan/qwen3.8-max` — a handy cloud fallback for vision on the local stack.
