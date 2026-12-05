#!/usr/bin/env python3
"""Smoke-test the Qwen4-35B-A3B service: text, image, tool call, decode speed, and
(through the load balancer) concurrency across both replicas.

Stdlib only. Exits non-zero if any check fails.

    python3 smoke-qwen4.py                              # via the LB on :8888
    python3 smoke-qwen4.py --base http://192.168.100.11:8890/v1 --no-concurrency
"""
import argparse
import base64
import collections
import concurrent.futures as cf
import json
import struct
import sys
import time
import urllib.request
import zlib

MODEL = "Qwen/Qwen4-35B-A3B-FP8"


def png(width, height, pixel):
    raw = b"".join(
        b"\x00" + b"".join(bytes(pixel(x, y)) for x in range(width)) for y in range(height)
    )

    def chunk(tag, data):
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def chat(base, messages, max_tokens, effort="none", tools=None):
    """reasoning_effort: none (thinking off), low, high (default), xhigh."""
    body = {"model": MODEL, "messages": messages, "max_tokens": max_tokens,
            "reasoning_effort": effort}
    if effort == "none":
        body.update(temperature=0.7, top_p=0.8, top_k=20, presence_penalty=1.5)
    else:
        body.update(temperature=1.0, top_p=0.95, top_k=20)
    if tools:
        body["tools"] = tools
    req = urllib.request.Request(f"{base}/chat/completions", data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=900) as resp:
        upstream = resp.headers.get("X-Upstream", "")
        out = json.load(resp)
    return out, time.time() - t0, upstream


def report(ok, name, detail):
    print(f"[{'PASS' if ok else 'FAIL'}] {name}: {detail}")
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="http://127.0.0.1:8888/v1")
    ap.add_argument("--no-concurrency", action="store_true")
    ap.add_argument("--concurrency", type=int, default=16)
    args = ap.parse_args()
    fails = 0

    # 1. text (thinking off)
    out, dt, _ = chat(args.base, [{"role": "user", "content": "What is 17 * 23? Reply with just the number."}], 32)
    text = out["choices"][0]["message"]["content"] or ""
    fails += report("391" in text, "text", f"{text.strip()!r} ({dt:.1f}s)")

    # 2. thinking on (low): reasoning must be split out by the qwen4 parser
    out, dt, _ = chat(args.base, [{"role": "user", "content": "Is 391 prime? Answer yes or no."}], 2048, effort="low")
    msg = out["choices"][0]["message"]
    reasoning = msg.get("reasoning") or msg.get("reasoning_content") or ""
    content = (msg.get("content") or "").lower()
    fails += report(bool(reasoning) and "no" in content, "reasoning",
                    f"content={content.strip()[:60]!r} reasoning_chars={len(reasoning)} ({dt:.1f}s)")

    # 3. image
    img = png(256, 256, lambda x, y: (220, 20, 20) if x < 128 else (20, 40, 220))
    url = "data:image/png;base64," + base64.b64encode(img).decode()
    out, dt, _ = chat(args.base, [{"role": "user", "content": [
        {"type": "image_url", "image_url": {"url": url}},
        {"type": "text", "text": "Name the color of the left half and the right half of this image, in that order."},
    ]}], 64)
    text = (out["choices"][0]["message"]["content"] or "").lower()
    fails += report("red" in text and "blue" in text and text.find("red") < text.find("blue"),
                    "image", f"{text.strip()[:80]!r} ({dt:.1f}s)")

    # 4. tool call
    tools = [{"type": "function", "function": {
        "name": "get_weather", "description": "Current weather for a city",
        "parameters": {"type": "object", "properties": {"city": {"type": "string"}}, "required": ["city"]}}}]
    out, dt, _ = chat(args.base, [{"role": "user", "content": "What's the weather in Lisbon right now?"}], 512, tools=tools)
    calls = out["choices"][0]["message"].get("tool_calls") or []
    ok = bool(calls) and calls[0]["function"]["name"] == "get_weather" and \
        "lisbon" in json.loads(calls[0]["function"]["arguments"]).get("city", "").lower()
    fails += report(ok, "tool call", f"{[c['function'] for c in calls]} ({dt:.1f}s)")

    # 5. single-stream decode speed
    prompt = [{"role": "user", "content": "Write a Python function that parses an ISO-8601 date string without using datetime. Code only."}]
    out, dt, up = chat(args.base, prompt, 400)
    n = out["usage"]["completion_tokens"]
    print(f"[INFO] decode: {n} tokens in {dt:.1f}s = {n / dt:.1f} tok/s (end-to-end, incl. prefill){' via ' + up if up else ''}")

    # 6. concurrency through the LB: aggregate throughput and replica spread
    if not args.no_concurrency:
        t0 = time.time()
        with cf.ThreadPoolExecutor(args.concurrency) as ex:
            results = list(ex.map(lambda _: chat(args.base, prompt, 400), range(args.concurrency)))
        wall = time.time() - t0
        total = sum(r[0]["usage"]["completion_tokens"] for r in results)
        spread = collections.Counter(r[2] or "?" for r in results)
        print(f"[INFO] concurrency={args.concurrency}: {total} tokens in {wall:.1f}s = {total / wall:.1f} tok/s aggregate")
        fails += report(len(spread) >= 2, "load balancing", dict(spread))

    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
