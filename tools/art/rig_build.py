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
  scales  optional {part: factor} per-part scale multiplier (defaults to 1.0)
  parts   {name: [x0, y0, x1, y1]} box of each part on the sheet
  erase   {part: [[cx, cy, rx, ry, deg?], ...]} ellipses cleared to transparent before cutting, e.g. the
          painted-in hollow of a sleeve opening or cape hem, so limbs drawn behind show through it
  bones   [{name, parent?, part, pivot: [x, y], at: [x, y], r?}]
          pivot  where this bone's joint sits inside its own part
          at     where the joint sits inside the parent's part (root bones: relative to the feet)
          r      rest rotation in degrees (clockwise), for parts drawn at a different angle
  order   bone names, drawn back to front
  anchor  {bone, at}: where shots leave from (a point inside that bone's part)
  swing   {bone, radius, from, to}: blade arc drawn on a melee hit, centred on that bone's joint;
          angles in degrees clockwise from straight up, as if facing right
  strings [{bone, top, bottom, nock: {bone, at}, color, width}]: a bowstring drawn at runtime from
          two points on one part (the bow tips) through a point on another (the arrow's nock), so it
          bends as the hand draws; while the nock's bone is scaled to nothing (arrow loosed) it is straight
  ink     optional [r, g, b] ink line baked around every part, or null for none
          (default: the unit sprites' ink; fog creatures use null, their pieces blend into each other)
  rim     optional {color: [r, g, b], width}: the outline drawn around the whole figure at runtime
          (default: the units' warm lamplight rim; enemies use their cold dark ink)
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


def ink_line(img: Image.Image, color) -> Image.Image:
    """Bake the ink outline around a part without changing the image size."""
    width = INK[1]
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


def cut_part(sheet: np.ndarray, box, scale: float, erase=(), ink=INK[0]):
    """Returns the stored part image and the stored-pixel position of sheet point (0, 0) in it."""
    x0, y0, x1, y1 = box
    piece = sheet[y0:y1, x0:x1].copy()
    yy, xx = np.mgrid[y0:y1, x0:x1].astype(np.float32)
    for item in erase:
        cx, cy, rx, ry = item[:4]
        ang = np.deg2rad(item[4]) if len(item) > 4 else 0.0
        dx, dy = xx - cx, yy - cy
        if ang:
            ca, sa = np.cos(ang), np.sin(ang)
            dx, dy = dx * ca + dy * sa, -dx * sa + dy * ca
        d = np.sqrt((dx / rx) ** 2 + (dy / ry) ** 2)
        keep = np.clip((d - 1.0) * max(rx, ry) / 2.0, 0.0, 1.0)  # ~2 px soft edge
        piece[:, :, 3] = (piece[:, :, 3] * keep).astype(np.uint8)
    piece = clean_alpha(piece)
    img = Image.fromarray(piece)
    w, h = max(1, round(img.width * scale)), max(1, round(img.height * scale))
    img = img.resize((w, h), Image.LANCZOS)
    pad = PAD + int(np.ceil(INK[1] * STORE_SCALE))
    canvas = Image.new("RGBA", (w + pad * 2, h + pad * 2), (0, 0, 0, 0))
    canvas.alpha_composite(img, (pad, pad))
    if ink:
        canvas = ink_line(canvas, tuple(ink))
    # sheet point p lands at (p - box origin) * scale + pad
    return canvas, (pad - x0 * scale, pad - y0 * scale)


def build(rig_id: str, style: str) -> None:
    spec = json.loads((ROOT / "art_src" / "rigs" / f"{rig_id}.json").read_text(encoding="utf-8"))
    sheet = np.asarray(Image.open(RAW / style / "rigs" / spec["sheet"]).convert("RGBA")).astype(np.uint8)
    scale = float(spec["scale"])
    scales = spec.get("scales", {})
    k_base = scale / STORE_SCALE  # on-screen pixels per sheet pixel
    out_dir = OUT / style / "rigs" / rig_id
    out_dir.mkdir(parents=True, exist_ok=True)

    names = [b["name"] for b in spec["bones"]]
    for i, b in enumerate(spec["bones"]):
        assert not b.get("parent") or names.index(b["parent"]) < i, f"{b['name']}: list parents before children"
    by_name = {b["name"]: b for b in spec["bones"]}
    part_scale = {b["name"]: scale * float(scales.get(b["part"], 1.0)) for b in spec["bones"]}
    origin = {}  # bone -> stored-pixel position of sheet (0, 0) in its part image
    for b in spec["bones"]:
        img, o = cut_part(sheet, spec["parts"][b["part"]], part_scale[b["name"]], spec.get("erase", {}).get(b["part"], ()),
                          spec.get("ink", INK[0]))
        img.save(out_dir / f"{b['name']}.png")
        origin[b["name"]] = o

    bones = []
    for b in spec["bones"]:
        parent = b.get("parent", "")
        if parent:
            p = by_name[parent]
            kp = part_scale[parent] / STORE_SCALE
            rest = [(b["at"][0] - p["pivot"][0]) * kp, (b["at"][1] - p["pivot"][1]) * kp]
        else:
            rest = [b["at"][0] * k_base, b["at"][1] * k_base]
        bones.append({"name": b["name"], "parent": names.index(parent) if parent else -1,
                      "x": round(rest[0], 2), "y": round(rest[1], 2), "r": b.get("r", 0)})

    slots = []
    for name in spec["order"]:
        b = by_name[name]
        o = origin[name]
        ps = part_scale[name]
        slots.append({"bone": names.index(name), "image": f"{name}.png",
                      "pivot": [round(b["pivot"][0] * ps + o[0], 2), round(b["pivot"][1] * ps + o[1], 2)]})

    anchor = spec.get("anchor")
    if anchor:
        b = by_name[anchor["bone"]]
        kb = part_scale[anchor["bone"]] / STORE_SCALE
        anchor = {"bone": names.index(anchor["bone"]),
                  "x": round((anchor["at"][0] - b["pivot"][0]) * kb, 2), "y": round((anchor["at"][1] - b["pivot"][1]) * kb, 2)}

    swing = spec.get("swing")
    if swing:
        swing = dict(swing, bone=names.index(swing["bone"]))

    def local(bone, pt):
        """A sheet point inside `bone`'s part, in screen px from that bone's joint."""
        b = by_name[bone]
        kb = part_scale[bone] / STORE_SCALE
        return [round((pt[0] - b["pivot"][0]) * kb, 2), round((pt[1] - b["pivot"][1]) * kb, 2)]

    strings = []
    for st in spec.get("strings", []):
        strings.append({"bone": names.index(st["bone"]), "top": local(st["bone"], st["top"]),
                        "bottom": local(st["bone"], st["bottom"]), "nock_bone": names.index(st["nock"]["bone"]),
                        "nock": local(st["nock"]["bone"], st["nock"]["at"]),
                        "color": st.get("color", [232, 222, 196]), "width": st.get("width", 1.0)})

    rig = {"source": f"art_src/rigs/{rig_id}.json (built by tools/art/rig_build.py; do not edit)",
           "bones": bones, "slots": slots, "anchor": anchor, "swing": swing, "rim": spec.get("rim"), "strings": strings,
           "clips": spec.get("clips", {})}
    (out_dir / "rig.json").write_text(json.dumps(rig, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"{rig_id}: {len(bones)} bones, {len(slots)} slots -> {out_dir.relative_to(ROOT)}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    build(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "watercolor")
