"""Frame tools for checking animation from a --clip capture.

  python tools/art/frame_sheet.py sheet <clip_dir> <out.png> --box x0 y0 x1 y1 [--step N] [--cols C]
      contact sheet of every Nth frame, cropped to the box
  python tools/art/frame_sheet.py gif <clip_dir> <out.gif> --box x0 y0 x1 y1 [--scale S] [--fps F]
      animated GIF of the cropped frames (--colors N to shrink the file)
"""
import argparse
import glob
import os

from PIL import Image, ImageDraw


def frames(clip_dir):
    return sorted(glob.glob(os.path.join(clip_dir, "f*.png")))


def sheet(args):
    fs = frames(args.clip)[:: args.step]
    x0, y0, x1, y1 = args.box
    w, h = x1 - x0, y1 - y0
    cols = args.cols
    rows = (len(fs) + cols - 1) // cols
    out = Image.new("RGB", (cols * w, rows * h), (0, 0, 0))
    d = ImageDraw.Draw(out)
    for i, f in enumerate(fs):
        im = Image.open(f).convert("RGB").crop((x0, y0, x1, y1))
        at = ((i % cols) * w, (i // cols) * h)
        out.paste(im, at)
        d.text((at[0] + 4, at[1] + 2), os.path.basename(f)[:-4], fill=(255, 255, 0))
    out.save(args.out)
    print(args.out, out.size, len(fs), "frames")


def gif(args):
    fs = frames(args.clip)[:: args.step]
    x0, y0, x1, y1 = args.box
    size = (int((x1 - x0) * args.scale), int((y1 - y0) * args.scale))
    ims = [Image.open(f).convert("RGB").crop((x0, y0, x1, y1)).resize(size, Image.LANCZOS) for f in fs]
    pal = [im.quantize(colors=args.colors, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE) for im in ims]
    pal[0].save(args.out, save_all=True, append_images=pal[1:], duration=int(1000 / args.fps * args.step), loop=0, optimize=True)
    print(args.out, size, len(ims), "frames", os.path.getsize(args.out) // 1024, "KB")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["sheet", "gif"])
    ap.add_argument("clip")
    ap.add_argument("out")
    ap.add_argument("--box", type=int, nargs=4, default=[0, 0, 1280, 720])
    ap.add_argument("--step", type=int, default=1)
    ap.add_argument("--cols", type=int, default=6)
    ap.add_argument("--scale", type=float, default=1.0)
    ap.add_argument("--fps", type=float, default=30.0)
    ap.add_argument("--colors", type=int, default=255)
    a = ap.parse_args()
    sheet(a) if a.mode == "sheet" else gif(a)
