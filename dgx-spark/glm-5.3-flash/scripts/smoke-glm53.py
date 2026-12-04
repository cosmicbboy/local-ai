#!/usr/bin/env python3
"""Smoke-test the GLM-5.3-Flash service: text, image input, and decode speed.

Stdlib only. Exits non-zero if any check fails.

    python3 smoke-glm53.py [--base http://127.0.0.1:8888/v1]
"""
import argparse
import base64
import json
import struct
import sys
import time
import urllib.request
import zlib

MODEL = "LibertAIDAI/GLM-5.3-Flash-NVFP4"


def png(width, height, pixel):
    """Encode an RGB PNG where pixel(x, y) -> (r, g, b)."""
    raw = b"".join(
        b"\x00" + b"".join(bytes(pixel(x, y)) for x in range(width)) for y in range(height)
    )

    def chunk(tag, data):
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )


def chat(base, messages, max_tokens, thinking=False):
    body = {
        "model": MODEL,
        "messages": messages,
        "max_tokens": max_tokens,
        "temperature": 0,
        "chat_template_kwargs": {"enable_thinking": thinking},
    }
    req = urllib.request.Request(
        f"{base}/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=600) as resp:
        out = json.load(resp)
    return out, time.time() - t0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="http://127.0.0.1:8888/v1")
    args = ap.parse_args()
    failures = 0

    # 1. text
    out, dt = chat(args.base, [{"role": "user", "content": "What is 17 * 23? Reply with just the number."}], 32)
    text = out["choices"][0]["message"]["content"] or ""
    ok = "391" in text
    failures += not ok
    print(f"[{'PASS' if ok else 'FAIL'}] text: {text.strip()!r} ({dt:.1f}s)")

    # 2. image: left half red, right half blue
    img = png(256, 256, lambda x, y: (220, 20, 20) if x < 128 else (20, 40, 220))
    url = "data:image/png;base64," + base64.b64encode(img).decode()
    messages = [{
        "role": "user",
        "content": [
            {"type": "image_url", "image_url": {"url": url}},
            {"type": "text", "text": "This image has two solid colored halves. Name the color of the left half and the right half, in that order."},
        ],
    }]
    out, dt = chat(args.base, messages, 64)
    text = (out["choices"][0]["message"]["content"] or "").lower()
    ok = "red" in text and "blue" in text and text.find("red") < text.find("blue")
    failures += not ok
    print(f"[{'PASS' if ok else 'FAIL'}] image: {text.strip()!r} ({dt:.1f}s, prompt_tokens={out['usage']['prompt_tokens']})")

    # 3. decode speed (code prompt, thinking off)
    out, dt = chat(
        args.base,
        [{"role": "user", "content": "Write a Python function that parses an ISO-8601 date string without using datetime. Code only."}],
        400,
    )
    n = out["usage"]["completion_tokens"]
    print(f"[INFO] decode: {n} tokens in {dt:.1f}s = {n / dt:.1f} tok/s (end-to-end, incl. prefill)")

    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
