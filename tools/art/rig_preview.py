"""Build a rig and check its rest pose against the original sprite, without starting Godot.

Usage (repo root):
    python tools/art/rig_preview.py <id> <out.png> [--clip name t] [--zoom Z] [--style S]

Writes one image: the original sprite | the rig at rest (or at a clip time) | both overlaid at
50%. Feet line up the way the game draws them, so any drift in height, limb position or
proportion shows as a double image. Mirrors scripts/anim/rig.gd: bones, slots, clip keys.
"""

import argparse
import json
import math
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage

sys.path.insert(0, str(Path(__file__).resolve().parent))
from process_style import OUT, STORE_SCALE  # noqa: E402
import rig_build  # noqa: E402

UNIT_RIM = ((226, 168, 86), 1.5)


def mat(rot=0.0, scl=(1.0, 1.0), pos=(0.0, 0.0)):
    """Godot's Transform2D(rot, scale, 0, pos) as a 3x3 matrix (y down, rot clockwise)."""
    c, s = math.cos(rot), math.sin(rot)
    return np.array([[c * scl[0], -s * scl[1], pos[0]], [s * scl[0], c * scl[1], pos[1]], [0, 0, 1]])


def ease(e, k):
    if e == "lin":
        return k
    if e == "step":
        return 0.0
    if e == "in":
        return k * k
    if e == "out":
        return 1 - (1 - k) * (1 - k)
    return k * k * (3 - 2 * k)


def eval_keys(keys, t, n):
    vals = [k[1:1 + n] for k in keys]
    if t <= keys[0][0]:
        return vals[0]
    for i in range(1, len(keys)):
        if t <= keys[i][0]:
            a, b = keys[i - 1], keys[i]
            e = a[-1] if isinstance(a[-1], str) else "smooth"
            k = ease(e, (t - a[0]) / max(b[0] - a[0], 1e-4))
            return [va + (vb - va) * k for va, vb in zip(vals[i - 1], vals[i])]
    return vals[-1]


def offsets(rig, clip, t):
    out = {}
    if not clip:
        return out
    c = rig["clips"][clip]
    t = t % c["len"] if c.get("loop") else min(max(t, 0.0), c["len"])
    names = [b["name"] for b in rig["bones"]]
    for bone, tr in c["keys"].items():
        o = [0.0, [0.0, 0.0], [0.0, 0.0]]
        if "rot" in tr:
            o[0] = math.radians(eval_keys(tr["rot"], t, 1)[0])
        if "pos" in tr:
            o[1] = eval_keys(tr["pos"], t, 2)
        if "scl" in tr:
            o[2] = [v - 1 for v in eval_keys(tr["scl"], t, 2)]
        out[names.index(bone)] = o
    return out


def render(rig_dir: Path, feet, zoom, clip=None, t=0.0, size=(600, 600)):
    rig = json.loads((rig_dir / "rig.json").read_text(encoding="utf-8"))
    offs = offsets(rig, clip, t)
    root = mat(0.0, (zoom, zoom), feet)
    world = []
    for i, b in enumerate(rig["bones"]):
        rot, pos, scl = math.radians(b["r"]), [b["x"], b["y"]], [1.0, 1.0]
        if i in offs:
            o = offs[i]
            rot += o[0]
            pos = [pos[0] + o[1][0], pos[1] + o[1][1]]
            scl = [1 + o[2][0], 1 + o[2][1]]
        parent = root if b["parent"] < 0 else world[b["parent"]]
        world.append(parent @ mat(rot, scl, pos))
    canvas = Image.new("RGBA", size, (0, 0, 0, 0))
    for s in rig["slots"]:
        tex = Image.open(rig_dir / s["image"]).convert("RGBA")
        m = world[s["bone"]] @ mat(0.0, (0.5, 0.5), (-s["pivot"][0] * 0.5, -s["pivot"][1] * 0.5))
        inv = np.linalg.inv(m)
        layer = tex.transform(size, Image.AFFINE, tuple(inv[:2].flatten()), resample=Image.BICUBIC)
        canvas.alpha_composite(layer)
        for st in rig.get("strings", []):
            if st["bone"] == s["bone"]:
                d = ImageDraw.Draw(canvas)
                pt = lambda bone, p: tuple((world[bone] @ np.array([p[0], p[1], 1.0]))[:2])
                nock_hidden = st["nock_bone"] in offs and offs[st["nock_bone"]][2][0] < -0.5
                mid = [] if nock_hidden else [pt(st["nock_bone"], st["nock"])]
                d.line([pt(st["bone"], st["top"])] + mid + [pt(st["bone"], st["bottom"])],
                       fill=tuple(st["color"]) + (255,), width=max(1, round(st["width"] * zoom)))
    color, width = (tuple(rig["rim"]["color"]), rig["rim"]["width"]) if rig.get("rim") else UNIT_RIM
    a = np.asarray(canvas)[:, :, 3] > 100
    ring = ndimage.distance_transform_edt(~a) <= width * zoom
    rim = np.zeros((*a.shape, 4), np.uint8)
    rim[ring] = (*color, 255)
    out = Image.fromarray(rim)
    out.alpha_composite(canvas)
    return out


def stats(orig, rig):
    """How well the silhouettes agree: overlap (IoU) and the bounding boxes, in output pixels."""
    a = np.asarray(orig)[:, :, 3] > 100
    b = np.asarray(rig)[:, :, 3] > 100
    iou = (a & b).sum() / max((a | b).sum(), 1)

    def box(m):
        ys, xs = np.where(m)
        return [int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max())]
    print(f"IoU {iou:.3f}  original box {box(a)}  rig box {box(b)}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("id")
    ap.add_argument("out")
    ap.add_argument("--clip", nargs=2, metavar=("NAME", "T"))
    ap.add_argument("--zoom", type=float, default=4.0)
    ap.add_argument("--style", default="watercolor")
    ap.add_argument("--no-build", action="store_true")
    ap.add_argument("--only", choices=["over", "pair", "red"],
                    help="just the overlay, just original and rig, or a red/cyan overlay (original red, rig cyan)")
    a = ap.parse_args()
    if not a.no_build:
        rig_build.build(a.id, a.style)
    folder = "units" if (OUT / a.style / "units" / f"{a.id}.png").exists() else "enemies"
    sprite = Image.open(OUT / a.style / folder / f"{a.id}.png").convert("RGBA")
    z = a.zoom
    sw, sh = round(sprite.width / STORE_SCALE * z), round(sprite.height / STORE_SCALE * z)
    sprite = sprite.resize((sw, sh), Image.LANCZOS)
    w, h = max(sw + 160, 420), sh + 120
    feet = (w / 2, h - 40)
    orig = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    orig.alpha_composite(sprite, (round(feet[0] - sw / 2), round(feet[1] - sh)))
    clip, t = (a.clip[0], float(a.clip[1])) if a.clip else (None, 0.0)
    rig = render(OUT / a.style / "rigs" / a.id, feet, z, clip, t, (w, h))
    bg = (58, 68, 88, 255)
    sheet = Image.new("RGBA", (w * 3, h), bg)
    for i, im in enumerate([orig, rig]):
        sheet.alpha_composite(im, (w * i, 0))
    over = Image.blend(Image.alpha_composite(Image.new("RGBA", (w, h), bg), orig),
                       Image.alpha_composite(Image.new("RGBA", (w, h), bg), rig), 0.5)
    sheet.alpha_composite(over, (w * 2, 0))
    d = ImageDraw.Draw(sheet)
    for i in range(3):
        d.line([(w * i, feet[1]), (w * (i + 1), feet[1])], fill=(255, 255, 255, 60))
    stats(orig, rig)
    if a.only == "red":
        # Original in the red channel, rig in green and blue: where they agree it reads grey,
        # where a part is off it splits into a red ghost (original) and a cyan one (rig).
        def grey(im):
            flat = Image.alpha_composite(Image.new("RGBA", (w, h), (0, 0, 0, 255)), im).convert("L")
            return np.asarray(flat).astype(np.float32)
        r, c = grey(orig), grey(rig)
        sheet = Image.fromarray(np.dstack([r, c, c]).clip(0, 255).astype(np.uint8))
    elif a.only == "over":
        sheet = sheet.crop((w * 2, 0, w * 3, h))
    elif a.only == "pair":
        sheet = sheet.crop((0, 0, w * 2, h))
    sheet.convert("RGB").save(a.out)
    print(a.out, sheet.size)


if __name__ == "__main__":
    main()
