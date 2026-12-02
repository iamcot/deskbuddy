#!/usr/bin/env python3
"""
tools/prepare_octopus.py: biến ảnh ChatGPT thành sprite bạch tuộc cho DeskBuddy.

Đầu vào (thư mục, mặc định octopus_raw/):
  <state>.png   mỗi state một ảnh, 4 frame xếp lưới 2×2 (trái→phải, trên→dưới)
                nền một màu (khuyến nghị magenta #FF00FF) hoặc nền trong suốt
  papers.png    8 tờ giấy rời, nền giống trên

Đầu ra:
  Sources/DeskBuddy/Resources/mascot/octopus_<state>_<i>.png   (ô vuông --cell px)
  Sources/DeskBuddy/Resources/mascot/octopus_paper_<i>.png
  Sources/DeskBuddy/Resources/mascot/octopus_sheet.json        (plates, paperAnchors, badgeAnchors)
  <input>/preview.png                                         (xem nhanh: khung bảng tên + giấy mẫu)

Không cần đúng lưới: script tự tìm 4 nhân vật trong ảnh (cụm pixel lớn nhất), gom
hiệu ứng nhỏ (Zz, dấu !) vào nhân vật gần nhất, rồi đặt lại vào ô cùng cỡ.
Kích thước giữa các ảnh được chuẩn theo bề rộng bảng tên (bảng tên là vật cố định).

Cần: python3 + pillow + numpy  (pip3 install pillow numpy). Không gọi mạng.

Ví dụ:
  python3 tools/prepare_octopus.py octopus_raw
  python3 tools/prepare_octopus.py octopus_raw --keep-y celebrate,fetch --no-papers sleeping
"""
import argparse
import json
import math
import os
import sys
from collections import deque

import numpy as np
from PIL import Image, ImageDraw

STATES = ["idle", "working", "attention", "done", "error", "sleeping", "talking",
          "walk", "celebrate", "fetch", "sit"]

DEFAULT_SLOTS = {
    "head": {"default": [0.5, 0.32]},
    "hand": {"default": [0.84, 0.8]},
    "body": {"default": [0.5, 0.775]},
}

BODY_HEIGHT = 0.72   # chiều cao thân ở idle frame 0, theo % ô
BASELINE = 0.95      # đáy thân nằm ở đây (% ô)


# ---------------------------------------------------------------- nền

def key_background(img, tol):
    """Trả RGBA với nền trong suốt. Nền = màu viền ảnh (hoặc alpha có sẵn)."""
    a = np.array(img.convert("RGBA")).astype(np.int32)
    h, w = a.shape[:2]
    border = np.concatenate([a[0], a[-1], a[:, 0], a[:, -1]])
    if np.median(border[:, 3]) < 16:
        a[a[:, :, 3] < 40, 3] = 0
        return a.astype(np.uint8)
    bg = np.median(border[:, :3], axis=0)
    dist = np.sqrt(((a[:, :, :3] - bg) ** 2).sum(axis=2))
    near = dist < tol
    # flood từ viền: chỉ xoá vùng nền nối liền viền
    out = np.zeros((h, w), bool)
    q = deque()
    for x in range(w):
        for y in (0, h - 1):
            if near[y, x] and not out[y, x]:
                out[y, x] = True; q.append((y, x))
    for y in range(h):
        for x in (0, w - 1):
            if near[y, x] and not out[y, x]:
                out[y, x] = True; q.append((y, x))
    while q:
        y, x = q.popleft()
        for ny, nx in ((y - 1, x), (y + 1, x), (y, x - 1), (y, x + 1)):
            if 0 <= ny < h and 0 <= nx < w and near[ny, nx] and not out[ny, nx]:
                out[ny, nx] = True; q.append((ny, nx))
    # nền dạng chroma (magenta/xanh lá) thì xoá luôn các lỗ kín giữa xúc tu
    sat = bg.max() - bg.min()
    if sat > 150:
        out |= dist < tol * 0.6
    a[out, 3] = 0
    return a.astype(np.uint8)


# ---------------------------------------------------------------- cụm pixel

def label(mask):
    """Gán nhãn cụm 8-liên thông. Trả (labels, list các cụm {id, area, bbox, cy, cx})."""
    h, w = mask.shape
    lab = np.zeros((h, w), np.int32)
    comps = []
    ys, xs = np.nonzero(mask)
    nid = 0
    for y0, x0 in zip(ys.tolist(), xs.tolist()):
        if lab[y0, x0]:
            continue
        nid += 1
        lab[y0, x0] = nid
        q = deque([(y0, x0)])
        area = 0; sy = sx = 0
        miny, maxy, minx, maxx = y0, y0, x0, x0
        while q:
            y, x = q.popleft()
            area += 1; sy += y; sx += x
            if y < miny: miny = y
            if y > maxy: maxy = y
            if x < minx: minx = x
            if x > maxx: maxx = x
            for dy in (-1, 0, 1):
                ny = y + dy
                if ny < 0 or ny >= h:
                    continue
                for dx in (-1, 0, 1):
                    nx = x + dx
                    if 0 <= nx < w and mask[ny, nx] and not lab[ny, nx]:
                        lab[ny, nx] = nid; q.append((ny, nx))
        comps.append({"id": nid, "area": area, "bbox": (minx, miny, maxx + 1, maxy + 1),
                      "cy": sy / area, "cx": sx / area})
    return lab, comps


def split_frames(rgba, n, min_effect, grid=(2, 2)):
    """Tách n nhân vật. Mỗi frame: {body (cụm lớn nhất), ids (cụm thuộc frame), bbox}."""
    alpha = rgba[:, :, 3] > 40
    lab, comps = label(alpha)
    comps.sort(key=lambda c: -c["area"])
    if len(comps) < n:
        sys.exit(f"  chỉ thấy {len(comps)} cụm, cần {n}: kiểm tra nền / lưới")
    bodies = comps[:n]
    if bodies[-1]["area"] < bodies[0]["area"] * 0.25 and grid:
        # hai nhân vật dính nhau (xúc tu chạm) → cắt theo lưới rồi tìm lại
        print(f"  ⚠ cụm thứ {n} nhỏ bất thường: nhân vật dính nhau, cắt theo lưới {grid[0]}×{grid[1]}")
        H, W = alpha.shape
        cut = rgba.copy()
        for c in range(1, grid[0]):
            cut[:, int(W * c / grid[0]), 3] = 0
        for r in range(1, grid[1]):
            cut[int(H * r / grid[1]), :, 3] = 0
        return split_frames(cut, n, min_effect, grid=None)
    if bodies[-1]["area"] < bodies[0]["area"] * 0.25:
        print(f"  ⚠ cụm thứ {n} nhỏ bất thường ({bodies[-1]['area']} px): có thể nhân vật bị dính nhau")
    frames = [{"body": b, "ids": [b["id"]]} for b in bodies]
    H, W = alpha.shape
    for c in comps[n:]:
        if c["area"] < min_effect:
            continue
        best, bd = None, 1e18
        for f in frames:
            x0, y0, x1, y1 = f["body"]["bbox"]
            dx = max(x0 - c["cx"], 0, c["cx"] - x1)
            dy = max(y0 - c["cy"], 0, c["cy"] - y1)
            d = math.hypot(dx, dy)
            if d < bd:
                best, bd = f, d
        if bd < 0.25 * max(W, H):
            best["ids"].append(c["id"])
    # thứ tự đọc: hàng theo y (chia đôi ảnh), rồi theo x
    for f in frames:
        f["row"] = int(f["body"]["cy"] // (H / 2))
    frames.sort(key=lambda f: (f["row"], f["body"]["cx"]))
    for f in frames:
        m = np.isin(lab, f["ids"])
        ys, xs = np.nonzero(m)
        f["mask"] = m
        f["bodymask"] = lab == f["body"]["id"]
        f["bbox"] = (xs.min(), ys.min(), xs.max() + 1, ys.max() + 1)
    return frames


# ---------------------------------------------------------------- bảng tên, xúc tu

def detect_plate(rgba, bodymask, body):
    """Vùng trắng/kem hình chữ nhật ở ngực, dưới tâm thân. Trả (x0,y0,x1,y1) hoặc None."""
    rgb = rgba[:, :, :3].astype(np.int32)
    white = (rgb.min(axis=2) >= 205) & ((rgb.max(axis=2) - rgb.min(axis=2)) <= 40)
    x0, y0, x1, y1 = body["bbox"]
    bw, bh = x1 - x0, y1 - y0
    region = np.zeros_like(white)
    region[y0:y1, x0:x1] = True
    cand = white & region & dilate(bodymask, 2)
    _, comps = label(cand)
    best, score = None, -1
    for c in comps:
        cx0, cy0, cx1, cy1 = c["bbox"]
        w, h = cx1 - cx0, cy1 - cy0
        if w < 0.06 * bw or h < 3:
            continue
        aspect = w / h
        fill = c["area"] / (w * h)
        if not (0.8 <= aspect <= 3.5) or fill < 0.7:
            continue
        if abs(c["cx"] - body["cx"]) > 0.22 * bw:
            continue
        s = c["area"] * (2.0 if c["cy"] > body["cy"] else 0.5)
        if s > score:
            best, score = (cx0, cy0, cx1, cy1), s
    return best


def dilate(m, r):
    out = m.copy()
    for _ in range(r):
        o = out.copy()
        o[1:] |= out[:-1]; o[:-1] |= out[1:]; o[:, 1:] |= out[:, :-1]; o[:, :-1] |= out[:, 1:]
        out = o
    return out


def detect_tips(bodymask, body, want=8, min_y=None, grip=0.6):
    """Đầu xúc tu = điểm viền xa tâm nhất trong vùng bán kính r (cực đại cục bộ), quét từ
    bên phải (0°) qua đáy sang bên trái (180°), chỉ phần dưới tâm thân. Trả tối đa `want` điểm, xếp trái → phải."""
    m = bodymask
    edge = m & ~(np.roll(m, 1, 0) & np.roll(m, -1, 0) & np.roll(m, 1, 1) & np.roll(m, -1, 1))
    ys, xs = np.nonzero(edge)
    cy, cx = body["cy"], body["cx"]
    ang = np.degrees(np.arctan2(ys - cy, xs - cx))     # y xuống: 90° = đáy
    ang = np.where(ang < -90, ang + 360, ang)
    # chỉ nửa dưới tâm thân (đầu tròn hai bên cũng là cực đại, phải bỏ)
    # chỉ phần dưới bảng tên (xúc tu); không có bảng tên thì dưới tâm thân
    if min_y is None:
        min_y = cy + 0.05 * (body["bbox"][3] - body["bbox"][1])
    keep = (ang >= -10) & (ang <= 190) & (ys >= min_y)
    ys, xs, ang = ys[keep], xs[keep], ang[keep]
    if len(ys) > 4000:                                   # thưa bớt cho nhanh
        step = len(ys) // 4000 + 1
        ys, xs, ang = ys[::step], xs[::step], ang[::step]
    dist = np.hypot(ys - cy, xs - cx)
    bw = body["bbox"][2] - body["bbox"][0]
    tips = []
    for frac in (0.12, 0.09, 0.06):
        r = frac * bw
        dy = ys[:, None] - ys[None, :]
        dx = xs[:, None] - xs[None, :]
        near = (dy * dy + dx * dx) <= r * r
        is_max = ~(near & (dist[None, :] > dist[:, None] + 1e-6)).any(axis=1)
        idx = [i for i in np.argsort(-dist) if is_max[i]]
        picked = []
        for i in idx:
            if all(math.hypot(ys[i] - ys[j], xs[i] - xs[j]) > r for j in picked):
                picked.append(i)
            if len(picked) == want:
                break
        tips = picked
        if len(tips) >= want:
            break
    if len(tips) < want:
        # xúc tu cuộn sát nhau: bù bằng điểm viền xa tâm, cách các điểm đã chọn đủ xa
        r = 0.08 * bw
        for i in np.argsort(-dist):
            if len(tips) >= want:
                break
            if all(math.hypot(ys[i] - ys[j], xs[i] - xs[j]) > r for j in tips):
                tips.append(i)
    if len(tips) < want:
        print(f"    ⚠ chỉ thấy {len(tips)} đầu xúc tu")
    tips.sort(key=lambda i: -ang[i])                   # trái (180°) → phải (0°)
    hb = body["bbox"][3] - body["bbox"][1]
    out = []
    for i in tips:
        d = dist[i]
        # cầm giữa xúc tu chứ không ở đầu (đầu xúc tu sát mép ô, không đủ chỗ cho tờ giấy):
        # lấy điểm ở `grip` quãng đường từ gốc xúc tu (dưới bảng tên) tới đầu, rồi bám vào pixel thân gần nhất
        oy0 = min_y if min_y is not None else cy
        gx = cx + (xs[i] - cx) * grip
        gy = oy0 + (ys[i] - oy0) * grip
        out.append(snap_to_mask(m, gx, gy))
    return out


def snap_to_mask(m, x, y, r=30):
    """Pixel thuộc thân gần (x, y) nhất trong bán kính r; không có thì giữ nguyên."""
    h, w = m.shape
    x0, x1 = max(0, int(x) - r), min(w, int(x) + r + 1)
    y0, y1 = max(0, int(y) - r), min(h, int(y) + r + 1)
    ys, xs = np.nonzero(m[y0:y1, x0:x1])
    if len(ys) == 0:
        return (x, y)
    j = np.argmin((xs + x0 - x) ** 2 + (ys + y0 - y) ** 2)
    return (float(xs[j] + x0), float(ys[j] + y0))


def fill_order(k):
    """Thứ tự hiện giấy: trái ngoài cùng, phải ngoài cùng, giữa đáy, rồi xen kẽ hai bên vào trong
    (k=8 → 0,7,4,1,6,2,5,3) để vài tờ đầu không chồng lên nhau."""
    if k <= 2:
        return list(range(k))
    order = [0, k - 1, k // 2]
    for i in range(1, k):
        for j in (i, k - 1 - i):
            if j not in order:
                order.append(j)
    return order[:k]


# ---------------------------------------------------------------- đặt vào ô

def place(rgba, frame, k, cell):
    """Cắt frame, phóng k lần, đặt thân giữa ngang và đáy thân ở BASELINE. Trả (ảnh ô, hàm đổi toạ độ)."""
    x0, y0, x1, y1 = frame["bbox"]
    crop = rgba[y0:y1, x0:x1].copy()
    crop[~frame["mask"][y0:y1, x0:x1], 3] = 0
    im = Image.fromarray(crop)
    nw, nh = max(1, round((x1 - x0) * k)), max(1, round((y1 - y0) * k))
    im = im.resize((nw, nh), Image.LANCZOS)
    b = frame["body"]
    bx = (b["cx"] - x0) * k
    by_bottom = (b["bbox"][3] - y0) * k
    ox = cell * 0.5 - bx
    if nw <= cell:                      # vừa ô thì không để xúc tu lẹm ra ngoài
        ox = min(max(ox, 0), cell - nw)
    # lift > 0: frame đang nhảy (giữ chuyển động dọc, xem --keep-y)
    oy = cell * BASELINE - by_bottom - frame.get("lift", 0) * k
    ox, oy = round(ox), round(oy)
    out = Image.new("RGBA", (cell, cell), (0, 0, 0, 0))
    out.paste(im, (ox, oy), im)
    if ox < -2 or oy < -2 or ox + nw > cell + 2 or oy + nh > cell + 2:
        print(f"    ⚠ frame tràn khỏi ô ({ox},{oy},{ox + nw},{oy + nh}) → bị cắt; giảm BODY_HEIGHT hoặc vẽ lại")

    def to_norm(px, py):
        return (round((ox + (px - x0) * k) / cell, 4), round((oy + (py - y0) * k) / cell, 4))
    return out, to_norm


# ---------------------------------------------------------------- giấy

def prepare_papers(path, outdir, prefix, tol, width):
    rgba = key_background(Image.open(path), tol)
    frames = split_frames(rgba, 8, min_effect=10 ** 9, grid=(4, 2))
    files = []
    for i, f in enumerate(frames):
        x0, y0, x1, y1 = f["bbox"]
        crop = rgba[y0:y1, x0:x1].copy()
        crop[~f["mask"][y0:y1, x0:x1], 3] = 0
        im = Image.fromarray(crop)
        h = max(1, round(im.height * width / im.width))
        im = im.resize((width, h), Image.LANCZOS)
        fn = os.path.join(outdir, f"{prefix}paper_{i}.png")
        im.save(fn)
        files.append(im)
    print(f"  8 tờ giấy → {prefix}paper_0..7.png")
    return files


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("input", nargs="?", default="octopus_raw")
    ap.add_argument("--out", default="Sources/DeskBuddy/Resources/mascot")
    ap.add_argument("--prefix", default="octopus_")
    ap.add_argument("--cell", type=int, default=256)
    ap.add_argument("--tol", type=float, default=70, help="ngưỡng màu nền (khoảng cách RGB)")
    ap.add_argument("--keep-y", default="celebrate", help="state giữ chuyển động dọc (nhảy), phân cách bằng dấu phẩy")
    ap.add_argument("--no-papers", default="", help="state không cầm giấy, ví dụ sleeping")
    ap.add_argument("--paper-width", type=int, default=48, help="bề rộng file giấy (px)")
    ap.add_argument("--grip", type=float, default=0.92, help="vị trí cầm giấy dọc xúc tu: 0 = gốc, 1 = đầu")
    ap.add_argument("--paper-scale", type=float, default=0.12, help="bề rộng giấy khi vẽ, % chiều rộng ô")
    args = ap.parse_args()

    keep_y = {s for s in args.keep_y.split(",") if s}
    no_papers = {s for s in args.no_papers.split(",") if s}
    os.makedirs(args.out, exist_ok=True)
    cell = args.cell

    plates, tips_all, badge = {}, {}, {}
    cells = {}
    ref_plate_w = None
    k_ref = None
    for state in STATES:
        path = os.path.join(args.input, f"{state}.png")
        if not os.path.exists(path):
            print(f"✗ thiếu {path}")
            continue
        print(f"• {state}")
        rgba = key_background(Image.open(path), args.tol)
        H = rgba.shape[0]
        frames = split_frames(rgba, 4, min_effect=max(20, rgba.shape[0] * rgba.shape[1] // 20000))
        raw_plates = [detect_plate(rgba, f["bodymask"], f["body"]) for f in frames]
        widths = [p[2] - p[0] for p in raw_plates if p]
        body_h = frames[0]["body"]["bbox"][3] - frames[0]["body"]["bbox"][1]
        if ref_plate_w is None:
            k = BODY_HEIGHT * cell / body_h
            if widths:
                ref_plate_w = float(np.median(widths)) * k
            k_ref = k
        elif widths:
            k = ref_plate_w / float(np.median(widths))
        else:
            print("    ⚠ không thấy bảng tên → dùng tỉ lệ theo chiều cao thân")
            k = BODY_HEIGHT * cell / body_h
        # không để tràn ô
        fit = min(0.98 * cell / max(f["bbox"][2] - f["bbox"][0], f["bbox"][3] - f["bbox"][1]) for f in frames)
        if k > fit:
            print(f"    ⚠ thu nhỏ {k:.3f} → {fit:.3f} để vừa ô")
            k = fit
        # chuyển động dọc: so đáy thân với đáy thấp nhất trong 4 frame cùng hàng ô nguồn
        for f in frames:
            f["lift"] = 0
        if state in keep_y:
            for row in (0, 1):
                fr = [f for f in frames if f["row"] == row]
                if not fr:
                    continue
                low = max(f["body"]["bbox"][3] - row * H / 2 for f in fr)
                for f in fr:
                    f["lift"] = low - (f["body"]["bbox"][3] - row * H / 2)

        plates[state], tips_all[state], badge[state] = [], [], []
        cells[state] = []
        for i, f in enumerate(frames):
            img, to_norm = place(rgba, f, k, cell)
            img.save(os.path.join(args.out, f"{args.prefix}{state}_{i}.png"))
            cells[state].append(img)
            p = raw_plates[i]
            if p:
                nx0, ny0 = to_norm(p[0], p[1])
                nx1, ny1 = to_norm(p[2], p[3])
                pr = [nx0, ny0, round(nx1 - nx0, 4), round(ny1 - ny0, 4)]
            elif plates[state]:
                pr = plates[state][-1]; print(f"    ⚠ frame {i}: không thấy bảng tên, dùng frame trước")
            else:
                pr = [0.42, 0.62, 0.16, 0.09]; print(f"    ⚠ frame {i}: không thấy bảng tên, dùng giá trị tạm")
            plates[state].append(pr)
            badge[state].append([round(pr[0] + pr[2] / 2, 4), round(pr[1], 4)])
            if state in no_papers:
                continue
            tips = detect_tips(f["bodymask"], f["body"], min_y=p[3] if p else None, grip=args.grip)
            tips_all[state].append([list(to_norm(*tips[j])) for j in fill_order(len(tips))])
        if state in no_papers:
            tips_all[state] = []

    if not cells:
        sys.exit("không có ảnh state nào")

    papers = []
    pp = os.path.join(args.input, "papers.png")
    if os.path.exists(pp):
        print("• papers")
        papers = prepare_papers(pp, args.out, args.prefix, args.tol, args.paper_width)
    else:
        print(f"✗ thiếu {pp} (giấy sẽ không hiện)")

    meta = {
        "cell": cell, "cols": 4, "rows": len(cells), "states": [s for s in STATES if s in cells],
        "anchor": {"x": 0.5, "y": BASELINE},
        "badgeAnchors": badge,
        "plates": plates,
        "paperAnchors": tips_all,
        "paper": {"scale": args.paper_scale, "pivot": [0.5, 0.75]},
    }
    jp = os.path.join(args.out, f"{args.prefix}sheet.json")
    # slot phụ kiện (ly cà phê ở xúc tu phải, mũ trên đỉnh đầu, cà vạt dưới bảng tên).
    # Đã chỉnh trong Gallery rồi thì giữ nguyên.
    meta["slots"] = DEFAULT_SLOTS
    meta["hiddenItems"] = ["headphones"]   # bạch tuộc đã đeo tai nghe trong ảnh
    if os.path.exists(jp):
        try:
            with open(jp) as fh:
                old = json.load(fh)
            if "slots" in old:
                meta["slots"] = old["slots"]
            if "hiddenItems" in old:
                meta["hiddenItems"] = old["hiddenItems"]
        except (OSError, ValueError):
            pass
    with open(jp, "w") as fh:
        json.dump(meta, fh, indent=2, sort_keys=True)
    print(f"→ {jp}")

    write_preview(os.path.join(args.input, "preview.png"), cells, plates, tips_all, papers, args.paper_scale, cell)


def write_preview(path, cells, plates, tips, papers, paper_scale, cell, count=3):
    """Lưới state × 4 frame: khung bảng tên (tím), số thứ tự đầu xúc tu (đỏ), 3 tờ giấy mẫu."""
    states = list(cells)
    sheet = Image.new("RGBA", (cell * 4, cell * len(states)), (40, 40, 48, 255))
    d = ImageDraw.Draw(sheet)
    for r, s in enumerate(states):
        for c, img in enumerate(cells[s]):
            ox, oy = c * cell, r * cell
            d.rectangle([ox, oy, ox + cell - 1, oy + cell - 1], outline=(70, 70, 80))
            sheet.alpha_composite(img, (ox, oy))
            frame_tips = tips[s][c] if c < len(tips[s]) else []
            for i, t in enumerate(frame_tips):
                if i < count and papers:
                    p = papers[i]
                    w = round(paper_scale * cell)
                    h = round(p.height * w / p.width)
                    pi = p.resize((w, h), Image.NEAREST)
                    sheet.alpha_composite(pi, (round(ox + t[0] * cell - w * 0.5), round(oy + t[1] * cell - h * 0.5)))
                d.text((ox + t[0] * cell - 3, oy + t[1] * cell - 5), str(i), fill=(255, 60, 60))
            x, y, w, h = plates[s][c]
            d.rectangle([ox + x * cell, oy + y * cell, ox + (x + w) * cell, oy + (y + h) * cell], outline=(200, 80, 255))
            d.text((ox + (x + w / 2) * cell - 3, oy + (y + h / 2) * cell - 5), str(count), fill=(217, 119, 87))
        d.text((4, r * cell + 4), s, fill=(255, 255, 255))
    sheet.save(path)
    print(f"→ {path}")


if __name__ == "__main__":
    main()
