#!/usr/bin/env python3
"""Check Haiku's first decision using the actual prompt, without tools or user history."""
import argparse
import pathlib
import subprocess
import tempfile
import textwrap

source = (pathlib.Path(__file__).resolve().parents[1] / "Sources/DeskBuddy/CloudAutoRouter.swift").read_text()
marker = source.split('static let marker = "')[1].split('"')[0]
policy = textwrap.dedent(source.split('static let policy = """')[1].split('"""')[0]).strip().replace(r'\(marker)', marker)
cases = [
    (False, "Ủa sao lâu dợ?"),
    (False, "Viết lại ngắn hơn câu này giúp mình. Cuộc họp sẽ được tổ chức vào thứ Ba."),
    (False, "So sánh hai chuỗi ABC với ABC, chỉ trả lời giống hay khác."),
    (True, "Tuần tới nên theo dõi mã nào nhỉ? Chọn vài mã và giải thích rủi ro."),
    (True, "Chọn giúp vài cổ phiếu đáng theo dõi và tổng kết phiên hôm qua."),
    (True, "Đánh giá tradeoff của kiến trúc đa vùng cho dịch vụ thanh toán có yêu cầu nhất quán cao."),
]
parser = argparse.ArgumentParser()
parser.add_argument("--live", action="store_true", help="Send synthetic prompts to Claude CLI")
args = parser.parse_args()
assert marker in policy and "[buddy-auto]" in policy
if not args.live:
    print("Loaded policy and", len(cases), "cases. Use --live to call Haiku.")
    raise SystemExit
failures = 0
with tempfile.TemporaryDirectory() as cwd:
    for expected, question in cases:
        result = subprocess.run([
            "claude", "-p", "--model", "haiku", "--tools", "", "--strict-mcp-config",
            "--mcp-config", '{"mcpServers":{}}', "--no-session-persistence",
            "--system-prompt", policy, "--output-format", "text",
        ], input="[now 2026-12-14 09:00 +07:00]\n[buddy-auto]\n" + question,
            cwd=cwd, capture_output=True, text=True, timeout=60, check=True)
        reply = result.stdout.strip()
        ok = bool(reply) and (reply == marker if expected else marker not in reply)
        print("PASS" if ok else "FAIL", question)
        failures += int(not ok)
raise SystemExit(bool(failures))
