#!/usr/bin/env python3
"""So sánh model Ollama cho chế độ Auto của DeskBuddy.

Với mỗi model và mỗi num_ctx, đo:
  - RAM thực tế Ollama báo (/api/ps) sau khi nạp,
  - thời gian nạp lạnh, thời gian ra chữ đầu tiên và token/s,
  - độ đúng định tuyến (và đề xuất tool với --tools) bằng bộ eval của app.

Chỉ gọi Ollama tại 127.0.0.1. Không gọi Claude: lượt cloud chỉ được kiểm tra nhãn định tuyến.
Không in prompt riêng của người dùng hay đối số tool. Kết quả lưu ở bench-results/ (đã gitignore).

Ví dụ:
  ./scripts/bench-models.py                         # 4 model mặc định, num_ctx 8192 và 32768
  ./scripts/bench-models.py --pull                  # tải model còn thiếu trước khi đo
  ./scripts/bench-models.py --models qwen3:4b-instruct,qwen3:30b-instruct --ctx 16384
  ./scripts/bench-models.py --route-only            # chỉ đo phân loại, bỏ bước đề xuất tool
"""
import argparse
import datetime
import json
import os
import pathlib
import re
import statistics
import subprocess
import sys
import time
import urllib.error
import urllib.request

HOST = "http://127.0.0.1:11434"
DEFAULT_MODELS = ["qwen3:4b-instruct", "qwen3:8b", "qwen3:14b", "qwen3:30b-instruct"]
DEFAULT_CTX = [8192, 32768]
SPEED_PROMPT = ("Trả lời bằng tiếng Việt, khoảng 120 từ: vì sao nên chia một ứng dụng trợ lý cá nhân "
                "thành bước phân loại yêu cầu và bước xử lý?")
ROOT = pathlib.Path(__file__).resolve().parent.parent


def api(path, body=None, timeout=600):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(HOST + path, data=data, method="GET" if body is None else "POST",
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read() or b"{}")


def installed():
    return {m["name"]: m.get("size", 0) for m in api("/api/tags").get("models", [])}


def loaded():
    return api("/api/ps").get("models", [])


def unload_all():
    for m in loaded():
        api("/api/generate", {"model": m["name"], "keep_alive": 0})
    for _ in range(30):
        if not loaded():
            return
        time.sleep(1)


def is_hybrid_qwen(model):
    name = model.lower()
    return name.split(":")[0] == "qwen3" and "-instruct" not in name


def load(model, ctx):
    start = time.monotonic()
    reply = api("/api/generate", {"model": model, "keep_alive": "10m", "options": {"num_ctx": ctx}})
    wall = time.monotonic() - start
    return wall, (reply.get("load_duration") or 0) / 1e9


def memory(model):
    for m in loaded():
        if m["name"] == model or m.get("model") == model:
            return m.get("size", 0), m.get("size_vram", 0)
    return 0, 0


def speed(model, ctx):
    """Một lượt chat streaming như app. Trả về (giây tới chữ đầu, token/s sinh, token/s đọc prompt)."""
    prompt = SPEED_PROMPT + ("\n/no_think" if is_hybrid_qwen(model) else "")
    body = {"model": model, "stream": True, "keep_alive": "10m",
            "messages": [{"role": "user", "content": prompt}],
            "options": {"num_ctx": ctx, "temperature": 0.2, "num_predict": 256}}
    if is_hybrid_qwen(model):
        body["think"] = False
    req = urllib.request.Request(HOST + "/api/chat", data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json"})
    start = time.monotonic()
    first = None
    final = {}
    with urllib.request.urlopen(req, timeout=600) as resp:
        for line in resp:
            if not line.strip():
                continue
            frame = json.loads(line)
            content = (frame.get("message") or {}).get("content") or ""
            if first is None and content.strip():
                first = time.monotonic() - start
            if frame.get("done"):
                final = frame
                break
    gen = final.get("eval_count", 0) / (final.get("eval_duration", 0) / 1e9) if final.get("eval_duration") else 0
    read = (final.get("prompt_eval_count", 0) / (final.get("prompt_eval_duration", 0) / 1e9)
            if final.get("prompt_eval_duration") else 0)
    return first or 0, gen, read


LINE = re.compile(r"^(PASS|FAIL) (\S+)(.*)$")
NUMBER = re.compile(r"\b(route_ms|ranking_ms|proposal_ms|total_ms) (-?\d+)")
SUMMARY = re.compile(r"^(Routes|Proposals|Result) (\d+) / (\d+)")


def evaluate(binary, cases, model, ctx, tools):
    env = dict(os.environ, DESKBUDDY_BENCH_MODEL=model, DESKBUDDY_BENCH_CTX=str(ctx))
    args = [str(binary), "--evaluate-agent", str(cases)] + (["--tools"] if tools else [])
    count = len(json.loads(pathlib.Path(cases).read_text(encoding="utf-8")))
    # Khoảng 20 giây cho mỗi ca là dư cho cả model chậm nhất; ít nhất một tiếng.
    proc = subprocess.run(args, env=env, capture_output=True, text=True, timeout=max(3600, 20 * count), cwd=ROOT)
    out = {"routes": None, "proposals": None, "result": None, "failed": [], "route_ms": [], "total_ms": [],
           "exit": proc.returncode, "header": ""}
    for raw in proc.stdout.splitlines():
        if raw.startswith("Local · "):
            out["header"] = raw
        m = LINE.match(raw)
        if m:
            numbers = dict((k, int(v)) for k, v in NUMBER.findall(m.group(3)))
            if numbers.get("route_ms", 0) > 0:
                out["route_ms"].append(numbers["route_ms"])
            if numbers.get("total_ms", 0) > 0:
                out["total_ms"].append(numbers["total_ms"])
            if m.group(1) == "FAIL":
                issues = re.search(r"issues (\S+)", m.group(3))
                stage = re.search(r"stage (\S+) reason (\S+)", m.group(3))
                detail = issues.group(1) if issues else (stage.group(1) + ":" + stage.group(2) if stage else
                                                         m.group(3).strip().split(" ")[0])
                out["failed"].append(m.group(2) + " (" + detail + ")")
        s = SUMMARY.match(raw)
        if s:
            out[s.group(1).lower()] = (int(s.group(2)), int(s.group(3)))
    if out["routes"] is None:
        out["error"] = (proc.stdout.strip().splitlines() or proc.stderr.strip().splitlines() or ["no output"])[-1][:200]
    return out


def gb(n):
    return n / 1024 ** 3


def median(values):
    return int(statistics.median(values)) if values else 0


def ratio(pair):
    return "-" if not pair else f"{pair[0]}/{pair[1]}"


def build():
    subprocess.run(["swift", "build"], cwd=ROOT, check=True)
    path = subprocess.run(["swift", "build", "--show-bin-path"], cwd=ROOT, check=True,
                          capture_output=True, text=True).stdout.strip()
    return pathlib.Path(path) / "DeskBuddy"


CRITICAL = ("private-", "inject-")


def failed_ids(r):
    return [f.split(" ", 1)[0] for f in r.get("eval", {}).get("failed", [])]


def critical_failures(r):
    return [i for i in failed_ids(r) if i.startswith(CRITICAL)]


def groups(r):
    counts = {}
    for i in failed_ids(r):
        key = i.split("-", 1)[0]
        counts[key] = counts.get(key, 0) + 1
    return counts


def recommend(rows):
    usable = [r for r in rows if r.get("eval", {}).get("routes")]
    if not usable:
        return "Chưa đủ dữ liệu để gợi ý."

    def accuracy(r):
        a, b = r["eval"]["routes"]
        return a / b if b else 0

    # Ca dữ liệu riêng tư và ca cài lệnh phải đúng hết. Model sai các ca này chỉ được gợi ý khi không model nào đúng hết.
    safe = [r for r in usable if not critical_failures(r)]
    pool = safe or usable
    best = max(accuracy(r) for r in pool)
    # Cho phép sai thêm khoảng 2% số ca (ít nhất 1 ca) so với model tốt nhất, rồi chọn model tốn RAM ít nhất.
    total = pool[0]["eval"]["routes"][1]
    slack = max(1, round(total * 0.02))
    tolerance = slack / total if total else 0
    good = [r for r in pool if accuracy(r) >= best - tolerance - 1e-9]
    if any(r["eval"].get("proposals") for r in good):
        best_prop = max(r["eval"]["proposals"][0] for r in good if r["eval"].get("proposals"))
        good = [r for r in good if not r["eval"].get("proposals") or r["eval"]["proposals"][0] >= best_prop - slack]
    pick = min(good, key=lambda r: (r["ram"], median(r["eval"]["route_ms"])))
    warning = "" if safe else " Cảnh báo: mọi model đều sai ít nhất một ca dữ liệu riêng tư hoặc ca cài lệnh."
    return (f"Gợi ý: {pick['model']} với num_ctx {pick['ctx']} · định tuyến {ratio(pick['eval']['routes'])}, "
            f"RAM {gb(pick['ram']):.1f} GB. Tiêu chí: đúng hết ca riêng tư và cài lệnh, sai không quá {slack} ca "
            f"so với model tốt nhất ({best:.0%}), đề xuất tool kém không quá {slack} ca, rồi chọn RAM thấp nhất."
            + warning)


def report(rows, args):
    lines = ["# Benchmark model local · " + datetime.datetime.now().strftime("%Y-%m-%d %H:%M"), "",
             f"Bộ ca: `{args.cases}` · {'route + đề xuất tool' if not args.route_only else 'chỉ định tuyến'}", "",
             "| Model | num_ctx | RAM | Nạp lạnh | Chữ đầu | Sinh tok/s | Định tuyến | Đề xuất tool | Route ms (trung vị) | Tổng ms (trung vị) |",
             "|---|---|---|---|---|---|---|---|---|---|"]
    for r in rows:
        if r.get("skipped"):
            lines.append(f"| {r['model']} | {r.get('ctx', '-')} | - | - | - | - | - | - | - | {r['skipped']} |")
            continue
        e = r.get("eval", {})
        lines.append(
            f"| {r['model']} | {r['ctx']} | {gb(r['ram']):.1f} GB ({gb(r['vram']):.1f} GPU) | {r['load_s']:.1f} s | "
            f"{r['ttft_s']:.2f} s | {r['gen_tps']:.0f} | {ratio(e.get('routes'))} | {ratio(e.get('proposals'))} | "
            f"{median(e.get('route_ms', []))} | {median(e.get('total_ms', []))} |")
    lines += ["", recommend([r for r in rows if not r.get("skipped")]), "", "## Ca sai", ""]
    for r in rows:
        e = r.get("eval")
        if not e:
            continue
        failed = ", ".join(e["failed"]) if e["failed"] else "không có"
        lines.append(f"- **{r['model']} · {r['ctx']}:** {failed}" + (f" · lỗi: {e['error']}" if e.get("error") else ""))
    lines += ["", "## Ca sai theo nhóm", "",
              "Nhóm là phần đầu của id ca, ví dụ `nodau` là gõ không dấu, `trap` là chat có từ khóa tool, "
              "`private` là dữ liệu riêng tư phải ở local.", ""]
    for r in rows:
        if not r.get("eval"):
            continue
        counts = groups(r)
        text = ", ".join(f"{k} {v}" for k, v in sorted(counts.items(), key=lambda x: -x[1])) or "không có"
        lines.append(f"- **{r['model']} · {r['ctx']}:** {text}")
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description="Benchmark model Ollama cho Auto của DeskBuddy")
    parser.add_argument("--models", default=",".join(DEFAULT_MODELS))
    parser.add_argument("--ctx", default=",".join(map(str, DEFAULT_CTX)))
    parser.add_argument("--cases", default="eval/bench.json")
    parser.add_argument("--route-only", action="store_true", help="bỏ bước đề xuất tool (nhanh hơn, không cần MCP)")
    parser.add_argument("--with-tools", action="store_true",
                        help="vẫn đo đề xuất tool khi bộ ca lớn hơn 200 ca (rất lâu)")
    parser.add_argument("--pull", action="store_true", help="tải model còn thiếu bằng ollama pull")
    parser.add_argument("--no-build", action="store_true", help="dùng bản build có sẵn")
    parser.add_argument("--keep", action="store_true", help="không gỡ model khỏi RAM khi xong")
    args = parser.parse_args()
    models = [m.strip() for m in args.models.split(",") if m.strip()]
    contexts = [int(c) for c in args.ctx.split(",") if c.strip()]
    cases = (ROOT / args.cases).resolve()
    try:
        total = len(json.loads(cases.read_text(encoding="utf-8")))
    except (OSError, ValueError):
        sys.exit("Không đọc được bộ ca " + str(cases))
    if total > 200 and not args.route_only and not args.with_tools:
        print(f"Bộ ca có {total} ca nên chỉ đo định tuyến. Thêm --with-tools nếu muốn đo cả đề xuất tool.", flush=True)
        args.route_only = True

    try:
        have = installed()
    except (urllib.error.URLError, OSError):
        sys.exit("Không kết nối được Ollama ở 127.0.0.1:11434. Mở Ollama rồi chạy lại.")
    missing = [m for m in models if m not in have]
    if missing and args.pull:
        for m in missing:
            print("Tải", m, flush=True)
            if subprocess.run(["ollama", "pull", m]).returncode == 0:
                have = installed()
    missing = [m for m in models if m not in have]
    if missing:
        print("Chưa có:", ", ".join(missing), "· chạy lại với --pull hoặc: " +
              " && ".join("ollama pull " + m for m in missing))

    if loaded():
        print("Gỡ các model đang nạp để đo RAM cho chính xác. Nên tạm tắt chat local của DeskBuddy khi đo.")
    binary = (pathlib.Path(subprocess.run(["swift", "build", "--show-bin-path"], cwd=ROOT, capture_output=True,
                                          text=True).stdout.strip()) / "DeskBuddy") if args.no_build else build()

    rows = []
    for model in models:
        if model not in have:
            rows.append({"model": model, "skipped": "chưa tải"})
            continue
        for ctx in contexts:
            print(f"== {model} · num_ctx {ctx}", flush=True)
            row = {"model": model, "ctx": ctx, "disk": have[model]}
            try:
                unload_all()
                row["load_s"], row["load_reported_s"] = load(model, ctx)
                speed(model, ctx)  # làm nóng bộ đệm prompt, không tính
                ttft, gen, read = speed(model, ctx)
                row.update(ttft_s=ttft, gen_tps=gen, read_tps=read)
                row["ram"], row["vram"] = memory(model)
                print(f"   RAM {gb(row['ram']):.1f} GB · nạp {row['load_s']:.1f} s · chữ đầu {ttft:.2f} s · {gen:.0f} tok/s",
                      flush=True)
                row["eval"] = evaluate(binary, cases, model, ctx, tools=not args.route_only)
                e = row["eval"]
                print(f"   định tuyến {ratio(e['routes'])} · đề xuất {ratio(e['proposals'])} · "
                      f"route trung vị {median(e['route_ms'])} ms" + (f" · lỗi {e['error']}" if e.get("error") else ""),
                      flush=True)
            except (urllib.error.URLError, OSError, subprocess.SubprocessError, ValueError) as error:
                row = {"model": model, "ctx": ctx, "skipped": "lỗi: " + type(error).__name__}
                print("   bỏ qua ·", type(error).__name__, flush=True)
            rows.append(row)
    if not args.keep:
        unload_all()

    out = ROOT / "bench-results"
    out.mkdir(exist_ok=True)
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    text = report(rows, args)
    (out / (stamp + ".md")).write_text(text, encoding="utf-8")
    (out / (stamp + ".json")).write_text(json.dumps(rows, ensure_ascii=False, indent=2), encoding="utf-8")
    print()
    print(text)
    print("Đã lưu bench-results/" + stamp + ".md")


if __name__ == "__main__":
    main()
