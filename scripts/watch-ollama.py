#!/usr/bin/env python3
"""Inspect local Ollama partial layers without triggering or restarting a pull."""
import argparse
import json
import os
from pathlib import Path
import time


def measure(layer):
    allocated = layer.stat().st_blocks * 512
    parts = sorted(layer.parent.glob(layer.name + "-*"))
    if not parts:
        return allocated, None
    size = completed = 0
    try:
        for part in parts:
            data = {k.lower(): v for k, v in json.loads(part.read_text()).items()}
            length = int(data["size"])
            done = int(data["completed"])
            if length <= 0 or not 0 <= done <= length:
                return allocated, None
            size += length
            completed += done
    except (ValueError, KeyError, TypeError, AttributeError, OSError):
        return allocated, None
    if layer.stat().st_size != size:
        return allocated, None
    return completed, size


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--once", action="store_true")
    args = parser.parse_args()
    blobs = Path(os.environ.get("OLLAMA_MODELS") or "~/.ollama/models").expanduser() / "blobs"
    print("Theo dõi mọi lớp đang tải tại", blobs, "· Ctrl+C để thoát")
    while True:
        stamp = time.strftime("%H:%M:%S")
        layers = sorted(blobs.glob("*-partial"))
        if not layers:
            print(stamp, "Không thấy lớp tải dở. Kiểm tra bằng ollama list.", flush=True)
        for layer in layers:
            try:
                done, total = measure(layer)
            except OSError:
                continue
            status = (f"{done/1e9:.3f}/{total/1e9:.3f} GB · {100*done/total:.1f}%"
                      if total else f"{done/1e9:.3f} GB được cấp trên đĩa")
            print(stamp, layer.name[:19], status, flush=True)
        if args.once:
            break
        time.sleep(5)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
