"""Cut a character parts sheet into a cut-out skeletal rig.

Usage (repo root):
    python tools/art/rig_build.py <id> [<style>]        # style defaults to watercolor

Reads  art_src/rigs/<id>.json                       the rig spec (see below)
       art_src/raw/<style>/rigs/<spec.sheet>        the AI parts sheet: every body part drawn
                                                    separately on a transparent background
Writes assets/art/<style>/rigs/<id>/<bone>.png      one image per part, stored at 2x, ink line baked
       assets/art/<style>/rigs/<id>/rig.json         bones, draw order, clips (read by scripts/anim/rig.gd)

The spec is written in parts-sheet pixels so joints can be read straight off the sheet:
  scale   stored pixels per sheet pixel
  parts   {name: [x0, y0, x1, y1]} box of each part on the sheet
  erase   {part: [[cx, cy, rx, ry], ...]} ellipses cleared to transparent before cutting, e.g. the
          painted-in hollow of a sleeve opening, so the forearm drawn behind shows through it
  bones   [{name, parent?, part, pivot: [x, y], at: [x, y], r?}]
          pivot  where this bone's joint sits inside its own part
          at     where the joint sits inside the parent's part (root bones: relative to the feet)
          r      rest rotation in degrees (clockwise), for parts drawn at a different angle
  order   bone names, drawn back to front
  anchor  {bone, at}: where shots leave from (a point inside that bone's part)
  swing   {bone, radius, from, to}: blade arc drawn on a melee hit, centred on that bone's joint;
          angles in degrees clockwise from straight up, as if facing right
  clips   copied as-is; see scripts/anim/rig.gd for the format
"""

import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image
from scipy import ndimage

sys.path.insert(0, str(Path(__file__).resolve().parent))
from process_style import RAW, OUT, ROOT, STORE_SCALE, clean_alpha  # noqa: E402

INK = ((30, 26, 44), 1.0)  # same ink line as the unit sprites; the warm rim is drawn at runtime
PAD = 4  # stored pixels of empty border around each part


def ink_line(img: Image.Image) -> Image.Image:
    """Bake the ink outline around a part without changing the image size."""
    color, width = INK
    radius = width * STORE_SCALE
    src = np.asarray(img).astype(np.float32) / 255.0
    dist = ndimage.distance_transform_edt(src[:, :, 3] < 0.4)
    a = np.clip(radius + 0.5 - dist, 0.0, 1.0)
    ring = np.zeros((*a.shape, 4), np.uint8)
    ring[:, :, :3] = color
    ring[:, :, 3] = (a * 255).astype(np.uint8)
    out = Image.fromarray(ring)
    out.alpha_composite(img)
    return out


def cut_part(sheet: np.ndarray, box, scale: float, erase=()):
    """Returns the stored part image and the stored-pixel position of sheet point (0, 0) in it."""
    x0, y0, x1, y1 = box
    piece = sheet[y0:y1, x0:x1].copy()
    yy, xx = np.mgrid[y0:y1, x0:x1].astype(np.float32)
    for cx, cy, rx, ry in erase:
        d = np.sqrt(((xx - cx) / rx) ** 2 + ((yy - cy) / ry) ** 2)
        keep = np.clip((d - 1.0) * max(rx, ry) / 2.0, 0.0, 1.0)  # ~2 px soft edge
        piece[:, :, 3] = (piece[:, :, 3] * keep).astype(np.uint8)
    piece = clean_alpha(piece)
    img = Image.fromarray(piece)
    w, h = max(1, round(img.width * scale)), max(1, round(img.height * scale))
    img = img.resize((w, h), Image.LANCZOS)
    pad = PAD + int(np.ceil(INK[1] * STORE_SCALE))
    canvas = Image.new("RGBA", (w + pad * 2, h + pad * 2), (0, 0, 0, 0))
    canvas.alpha_composite(img, (pad, pad))
    canvas = ink_line(canvas)
    # sheet point p lands at (p - box origin) * scale + pad
    return canvas, (pad - x0 * scale, pad - y0 * scale)


def build(rig_id: str, style: str) -> None:
    spec = json.loads((ROOT / "art_src" / "rigs" / f"{rig_id}.json").read_text(encoding="utf-8"))
    sheet = np.asarray(Image.open(RAW / style / "rigs" / spec["sheet"]).convert("RGBA")).astype(np.uint8)
    scale = float(spec["scale"])
    k = scale / STORE_SCALE  # on-screen pixels per sheet pixel
    out_dir = OUT / style / "rigs" / rig_id
    out_dir.mkdir(parents=True, exist_ok=True)

    names = [b["name"] for b in spec["bones"]]
    for i, b in enumerate(spec["bones"]):
        assert not b.get("parent") or names.index(b["parent"]) < i, f"{b['name']}: list parents before children"
    by_name = {b["name"]: b for b in spec["bones"]}
    origin = {}  # bone -> stored-pixel position of sheet (0, 0) in its part image
    for b in spec["bones"]:
        img, o = cut_part(sheet, spec["parts"][b["part"]], scale, spec.get("erase", {}).get(b["part"], ()))
        img.save(out_dir / f"{b['name']}.png")
        origin[b["name"]] = o

    bones = []
    for b in spec["bones"]:
        parent = b.get("parent", "")
        if parent:
            p = by_name[parent]
            rest = [(b["at"][0] - p["pivot"][0]) * k, (b["at"][1] - p["pivot"][1]) * k]
        else:
            rest = [b["at"][0] * k, b["at"][1] * k]
        bones.append({"name": b["name"], "parent": names.index(parent) if parent else -1,
                      "x": round(rest[0], 2), "y": round(rest[1], 2), "r": b.get("r", 0)})

    slots = []
    for name in spec["order"]:
        b = by_name[name]
        o = origin[name]
        slots.append({"bone": names.index(name), "image": f"{name}.png",
                      "pivot": [round(b["pivot"][0] * scale + o[0], 2), round(b["pivot"][1] * scale + o[1], 2)]})

    anchor = spec.get("anchor")
    if anchor:
        b = by_name[anchor["bone"]]
        anchor = {"bone": names.index(anchor["bone"]),
                  "x": round((anchor["at"][0] - b["pivot"][0]) * k, 2), "y": round((anchor["at"][1] - b["pivot"][1]) * k, 2)}

    swing = spec.get("swing")
    if swing:
        swing = dict(swing, bone=names.index(swing["bone"]))

    rig = {"source": f"art_src/rigs/{rig_id}.json (built by tools/art/rig_build.py; do not edit)",
           "bones": bones, "slots": slots, "anchor": anchor, "swing": swing, "clips": spec.get("clips", {})}
    (out_dir / "rig.json").write_text(json.dumps(rig, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"{rig_id}: {len(bones)} bones, {len(slots)} slots -> {out_dir.relative_to(ROOT)}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    build(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "watercolor")
