"""Fit a rig's rest pose to the original sprite, one part at a time.

Usage (repo root):
    python tools/art/rig_fit.py <id> [--bones a,b,...] [--passes N] [--dry] [--style S]
    python tools/art/rig_fit.py <id> --place bone=x,y,deg [--place ...]

For each bone (parents first) it searches the shift, rotation and scale of that part that best
match the original sprite where the part is visible, then writes the result back into
art_src/rigs/<id>.json: the bone's `at` (shift), `r` (rotation about its joint) and the part's
entry in `scales`. Children follow their parent, so each bone is fitted after the rig is rebuilt
with its parent's fit. Check the result with rig_preview.py; the fit only knows pixels, so a
part drawn in a different pose from the original (a raised arm, a turned weapon) needs a human.

For those, --place puts a bone's joint at pixel (x, y) of the reference art
art_src/raw/<style>/rigs/<id>_ref.png and turns the part to `deg` degrees from how it is drawn on
the parts sheet (clockwise). Read the joints off the reference with a grid, then fit the rest.
"""

import argparse
import json
import math
import sys
from pathlib import Path

import numpy as np
from PIL import Image
from scipy import ndimage, signal

sys.path.insert(0, str(Path(__file__).resolve().parent))
from process_style import OUT, ROOT, STORE_SCALE  # noqa: E402
import rig_build  # noqa: E402
from rig_preview import mat  # noqa: E402

ZOOM = 2.0  # fit at stored resolution
SHIFT = 10.0  # search range, screen px
ROTS = [-12, -8, -4, 0, 4, 8, 12]
SCALES = [0.88, 0.92, 0.96, 1.0, 1.04, 1.08, 1.12]
ALPHA_WEIGHT = 1.5  # how much the outline counts against the colours inside it
MIN_VISIBLE = 150  # px at fit zoom; parts hidden more than this are left alone


def load(rig_id, style):
    spec_path = ROOT / "art_src" / "rigs" / f"{rig_id}.json"
    return spec_path, json.loads(spec_path.read_text(encoding="utf-8"))


def scene(rig_id, style):
    """Original sprite and the rig's world matrices and part layers, on one canvas."""
    folder = "units" if (OUT / style / "units" / f"{rig_id}.png").exists() else "enemies"
    sprite = Image.open(OUT / style / folder / f"{rig_id}.png").convert("RGBA")
    sw, sh = round(sprite.width / STORE_SCALE * ZOOM), round(sprite.height / STORE_SCALE * ZOOM)
    sprite = sprite.resize((sw, sh), Image.LANCZOS)
    pad = int(SHIFT * ZOOM * 3)
    w, h = sw + pad * 4, sh + pad * 2
    feet = (w / 2, h - pad)
    orig = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    orig.alpha_composite(sprite, (round(feet[0] - sw / 2), round(feet[1] - sh)))
    rig_dir = OUT / style / "rigs" / rig_id
    rig = json.loads((rig_dir / "rig.json").read_text(encoding="utf-8"))
    root = mat(0.0, (ZOOM, ZOOM), feet)
    world = []
    for b in rig["bones"]:
        parent = root if b["parent"] < 0 else world[b["parent"]]
        world.append(parent @ mat(math.radians(b["r"]), (1.0, 1.0), (b["x"], b["y"])))
    slots = []
    for s in rig["slots"]:
        tex = Image.open(rig_dir / s["image"]).convert("RGBA")
        m = world[s["bone"]] @ mat(0.0, (0.5, 0.5), (-s["pivot"][0] * 0.5, -s["pivot"][1] * 0.5))
        slots.append({"bone": s["bone"], "tex": tex, "m": m})
    return orig, rig, world, slots, (w, h), root


def draw(tex, m, size):
    inv = np.linalg.inv(m)
    return np.asarray(tex.transform(size, Image.AFFINE, tuple(inv[:2].flatten()), resample=Image.BICUBIC)).astype(np.float32) / 255.0


def features(rgba):
    """Blurred colour plus alpha: robust to the two paintings differing in fine detail."""
    rgb = rgba[:, :, :3] * rgba[:, :, 3:4] + 0.35 * (1 - rgba[:, :, 3:4])  # over mid grey
    f = np.dstack([rgb, rgba[:, :, 3:4] * ALPHA_WEIGHT])
    return np.dstack([ndimage.gaussian_filter(f[:, :, i], 1.5) for i in range(f.shape[2])])


def fit_bone(bi, orig, world, slots, size):
    idx = [i for i, s in enumerate(slots) if s["bone"] == bi]
    if not idx:
        return None
    si = idx[0]
    front = np.zeros(size[::-1], bool)
    for s in slots[si + 1:]:
        front |= draw(s["tex"], s["m"], size)[:, :, 3] > 0.5
    O = features(np.asarray(orig).astype(np.float32) / 255.0)
    joint = world[bi][:2, 2]
    r = int(SHIFT * ZOOM)
    best = None
    for rot in ROTS:
        for sc in SCALES:
            about = mat(0.0, (1, 1), joint) @ mat(math.radians(rot), (sc, sc)) @ mat(0.0, (1, 1), -joint)
            P = draw(slots[si]["tex"], about @ slots[si]["m"], size)
            mask = (P[:, :, 3] > 0.5) & ~front
            n = mask.sum()
            if n < MIN_VISIBLE:
                return None if rot == ROTS[0] and sc == SCALES[0] else best
            F = features(P)
            ys, xs = np.where(mask)
            y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
            mk = mask[y0:y1, x0:x1].astype(np.float32)
            # Sum over the mask of (F(p) - O(p + d))^2, for every shift d, by correlation.
            Y0, X0 = max(y0 - r, 0), max(x0 - r, 0)
            Oc = O[Y0:y1 + r, X0:x1 + r]
            err = 0.0
            for c in range(F.shape[2]):
                f = F[y0:y1, x0:x1, c] * mk
                o = Oc[:, :, c]
                cross = signal.fftconvolve(o, f[::-1, ::-1], mode="valid")
                o2 = signal.fftconvolve(o * o, mk[::-1, ::-1], mode="valid")
                err = err + o2 - 2 * cross + (f * f).sum()
            err = err / n
            k = np.unravel_index(np.argmin(err), err.shape)
            e = float(err[k])
            dy, dx = Y0 + k[0] - y0, X0 + k[1] - x0
            # a mild preference for staying put, so flat regions do not wander
            e *= 1.0 + 0.002 * (abs(rot) / 4 + abs(sc - 1) * 25 + math.hypot(dx, dy) / ZOOM)
            if best is None or e < best["e"]:
                best = {"e": e, "dx": float(dx), "dy": float(dy), "rot": rot, "scale": sc}
    return best


def apply(spec, rig, world, root, bi, fit):
    b = spec["bones"][bi]
    part = b["part"]
    scales = spec.setdefault("scales", {})
    scales[part] = round(float(scales.get(part, 1.0)) * fit["scale"], 3)
    b["r"] = round(float(b.get("r", 0)) + fit["rot"], 1)
    parent = rig["bones"][bi]["parent"]
    lin = (root if parent < 0 else world[parent])[:2, :2]
    d_local = np.linalg.solve(lin, np.array([fit["dx"], fit["dy"]]))
    if parent < 0:
        k = float(spec["scale"]) / STORE_SCALE
    else:
        ppart = spec["bones"][parent]["part"]
        k = float(spec["scale"]) * float(scales.get(ppart, 1.0)) / STORE_SCALE
    b["at"] = [round(b["at"][0] + d_local[0] / k), round(b["at"][1] + d_local[1] / k)]


def ref_to_screen(rig_id, style, x, y):
    """A point on the reference art, in screen px from the feet (the reference was cut to make
    the sprite: scaled by s, padded by the baked outline, bottom-centred on the feet)."""
    from process_style import RAW
    folder = "units" if (OUT / style / "units" / f"{rig_id}.png").exists() else "enemies"
    W, H = Image.open(OUT / style / folder / f"{rig_id}.png").size
    rw, rh = Image.open(RAW / style / "rigs" / f"{rig_id}_ref.png").size
    pad = (W * rh - H * rw) / (2.0 * (rh - rw))
    s = (W - 2 * pad) / rw
    return np.array([(pad + s * x - W / 2) / STORE_SCALE, (pad + s * y - H) / STORE_SCALE])


def place(spec, rig, world, root, bi, target, deg):
    """Sets bone bi's `at` and `r` so its joint lands on `target` (screen px from the feet) at a
    world angle of `deg`."""
    b = spec["bones"][bi]
    parent = rig["bones"][bi]["parent"]
    pm = root if parent < 0 else world[parent]
    feet = root[:2, 2]
    local = np.linalg.solve(pm[:2, :2], feet + target * ZOOM - pm[:2, 2])
    scales = spec.get("scales", {})
    if parent < 0:
        b["at"] = [round(local[0] / (float(spec["scale"]) / STORE_SCALE)), round(local[1] / (float(spec["scale"]) / STORE_SCALE))]
        base = 0.0
    else:
        pb = spec["bones"][parent]
        k = float(spec["scale"]) * float(scales.get(pb["part"], 1.0)) / STORE_SCALE
        b["at"] = [round(pb["pivot"][0] + local[0] / k), round(pb["pivot"][1] + local[1] / k)]
        base = math.degrees(math.atan2(pm[1, 0], pm[0, 0]))
    b["r"] = round(deg - base, 1)


def dump(spec) -> str:
    """JSON that keeps anything short (a box, a bone, a key track) on one line, so specs stay readable."""
    def one(v):
        return json.dumps(v, ensure_ascii=False, separators=(", ", ": "))

    def fmt(v, ind):
        if not isinstance(v, (dict, list)) or len(one(v)) <= 120:
            return one(v)
        pad = " " * (ind + 1)
        if isinstance(v, list):
            return "[\n" + ",\n".join(pad + fmt(x, ind + 1) for x in v) + "\n" + " " * ind + "]"
        return "{\n" + ",\n".join(pad + one(k) + ": " + fmt(x, ind + 1) for k, x in v.items()) + "\n" + " " * ind + "}"
    return fmt(spec, 0) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("id")
    ap.add_argument("--bones", default="")
    ap.add_argument("--passes", type=int, default=1)
    ap.add_argument("--dry", action="store_true")
    ap.add_argument("--style", default="watercolor")
    ap.add_argument("--place", action="append", default=[], metavar="BONE=X,Y,DEG")
    a = ap.parse_args()
    spec_path, spec = load(a.id, a.style)
    names = [b["name"] for b in spec["bones"]]
    if a.place:
        wanted = {}
        for item in a.place:
            bone, vals = item.split("=")
            wanted[bone] = [float(v) for v in vals.split(",")]
        for name in names:
            if name in wanted:
                rig_build.build(a.id, a.style)
                orig, rig, world, slots, size, root = scene(a.id, a.style)
                x, y, deg = wanted[name]
                place(spec, rig, world, root, names.index(name), ref_to_screen(a.id, a.style, x, y), deg)
                spec_path.write_text(dump(spec), encoding="utf-8")
                print(f"  {name}: joint at reference ({x:.0f}, {y:.0f}), {deg:+.0f} deg")
        rig_build.build(a.id, a.style)
        return
    todo = [n for n in a.bones.split(",") if n] or names
    for p in range(a.passes):
        for name in names:
            if name not in todo:
                continue
            rig_build.build(a.id, a.style)
            orig, rig, world, slots, size, root = scene(a.id, a.style)
            bi = names.index(name)
            fit = fit_bone(bi, orig, world, slots, size)
            if fit is None:
                print(f"  {name}: hidden, skipped")
                continue
            print(f"  {name}: shift ({fit['dx'] / ZOOM:+.1f}, {fit['dy'] / ZOOM:+.1f}) px, rot {fit['rot']:+d}, scale {fit['scale']:.2f}")
            if not a.dry:
                apply(spec, rig, world, root, bi, fit)
                spec_path.write_text(dump(spec), encoding="utf-8")
    rig_build.build(a.id, a.style)


if __name__ == "__main__":
    main()
