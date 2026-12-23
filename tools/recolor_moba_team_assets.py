#!/usr/bin/env python3
"""Recolor team-crystal hues in the MOBA turret/nexus/inhibitor GLBs.

The extracted LoL unit GLBs ship blue-team turret textures with red crystals
and red-team turret/nexus/inhibitor textures with green crystals, so in-game
team colors read backwards. This tool rewrites the embedded PNG of each
listed GLB (hue shift only, stone/alpha untouched) and rebuilds the GLB.

Run from repo root:
    python tools/recolor_moba_team_assets.py
"""
from __future__ import annotations

import json
import struct
from pathlib import Path

import numpy as np
from PIL import Image
import io

ROOT = Path(__file__).resolve().parents[1]
UNITS = ROOT / "projects/moba/assets/models/lol_units"

# file -> (hue predicate mask selector, target hue in PIL 0..255)
# PIL HSV hue: red ~0/255, orange ~20, green ~85, cyan ~128, blue ~150.
JOBS = {
    "TurretBlue.glb": ("red_to_blue", 150),
    "TurretRed.glb": ("green_to_red", 2),
    "NexusRed.glb": ("green_to_red", 2),
    "InhibitorRed.glb": ("green_to_red", 2),
}


def read_glb(path: Path):
    data = path.read_bytes()
    assert data[:4] == b"glTF" and struct.unpack_from("<I", data, 4)[0] == 2
    off = 12
    chunks = []
    while off + 8 <= len(data):
        clen, ctype = struct.unpack_from("<II", data, off)
        off += 8
        chunks.append((ctype, data[off:off + clen]))
        off += clen
    js = json.loads(chunks[0][1].decode("utf-8"))
    bin_data = bytearray(chunks[1][1])
    return js, bin_data


def write_glb(path: Path, js, bin_data: bytearray):
    while len(bin_data) % 4:
        bin_data.append(0)
    js["buffers"][0]["byteLength"] = len(bin_data)
    jtxt = json.dumps(js, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    while len(jtxt) % 4:
        jtxt += b" "
    out = bytearray()
    out += b"glTF"
    out += struct.pack("<II", 2, 12 + 8 + len(jtxt) + 8 + len(bin_data))
    out += struct.pack("<II", len(jtxt), 0x4E4F534A)
    out += jtxt
    out += struct.pack("<II", len(bin_data), 0x004E4942)
    out += bytes(bin_data)
    path.write_bytes(out)


def recolor_png(png_bytes: bytes, mode: str, target_hue: int) -> bytes | None:
    img = Image.open(io.BytesIO(png_bytes)).convert("RGBA")
    arr = np.array(img)
    rgb = arr[..., :3].astype(np.float32) / 255.0
    alpha = arr[..., 3]
    im_hsv = Image.fromarray((rgb * 255).astype(np.uint8), "RGB").convert("HSV")
    hsv = np.array(im_hsv).astype(np.int32)
    h, s, v = hsv[..., 0], hsv[..., 1], hsv[..., 2]
    if mode == "red_to_blue":
        # reds/oranges/magentas: hue near 0 (<= 38) or wrap (>= 225)
        mask = ((h <= 38) | (h >= 225)) & (s > 55) & (v > 35)
        h = np.where(mask, target_hue, h)
        # keep crystal glow readable on the blue side
        v = np.where(mask, np.clip(v.astype(np.float32) * 1.12 + 6, 0, 255).astype(np.int32), v)
    elif mode == "green_to_red":
        # yellow-green..green..teal: hue 45..140
        mask = (h >= 42) & (h <= 142) & (s > 45) & (v > 30)
        h = np.where(mask, target_hue, h)
        v = np.where(mask, np.clip(v.astype(np.float32) * 1.08 + 4, 0, 255).astype(np.int32), v)
    else:
        return None
    hsv[..., 0] = h
    hsv[..., 1] = s
    hsv[..., 2] = v
    rgb2 = Image.fromarray(hsv.astype(np.uint8), "HSV").convert("RGB")
    out = np.array(rgb2)
    rgba = np.dstack([out, alpha])
    buf = io.BytesIO()
    Image.fromarray(rgba, "RGBA").save(buf, format="PNG", optimize=True)
    return buf.getvalue()


def process(path: Path, mode: str, target_hue: int):
    js, bin_data = read_glb(path)
    images = js.get("images", [])
    if not images:
        print(f"{path.name}: no embedded images, skipped")
        return
    changed = 0
    for im in images:
        bv_idx = im.get("bufferView")
        if bv_idx is None:
            continue
        bv = js["bufferViews"][bv_idx]
        off = bv.get("byteOffset", 0)
        ln = bv.get("byteLength", 0)
        src = bytes(bin_data[off:off + ln])
        new_png = recolor_png(src, mode, target_hue)
        if new_png is None:
            continue
        while len(bin_data) % 4:
            bin_data.append(0)
        new_off = len(bin_data)
        bin_data += new_png
        bv["byteOffset"] = new_off
        bv["byteLength"] = len(new_png)
        changed += 1
    if changed:
        write_glb(path, js, bin_data)
        print(f"{path.name}: recolored {changed} texture(s) ({mode} -> hue {target_hue})")


def main():
    for name, (mode, hue) in JOBS.items():
        p = UNITS / name
        if p.exists():
            process(p, mode, hue)
        else:
            print(f"missing {p}")


if __name__ == "__main__":
    main()
