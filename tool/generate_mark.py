#!/usr/bin/env python3
"""Generate the launcher icon from the mark specification.

**Run by hand, not as a build step**, the same shape as tool/build_libsodium.sh.
Rasterising needs Pillow; the vector drawable does not:

    python3 -m venv .fontenv && .fontenv/bin/pip install pillow
    .fontenv/bin/python tool/generate_mark.py

**The generator is seeded, so the mark is
fixed and reproducible rather than redrawn** — running this twice produces
byte-identical output, and that is the property that lets the icon be
regenerated at a new size without becoming a different mark.

The `C` is carried by ORIENTATION, not by density, and the measurement that
forced that is in the design document: density survives downsampling and
orientation does not, so a letterform encoded in *how many* strokes fall
somewhere is a silhouette that reads across a room. The first attempt failed
its own acceptance criterion by 11x and failed silently — at full size it
looked correct. `verify()` below is why it cannot fail silently again.
"""
import math
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(ROOT, "android", "app", "src", "main", "res")

SEED, COUNT = 7714, 88
CANVAS = 108.0          # the adaptive-icon canvas
CX = CY = 54.0
SAFE = 33.0             # the circle every adaptive-icon mask preserves
STROKE = 2.4
ANGLES = (-60, -30, 0, 30, 60, 90)

FOREGROUND = "#D9A441"  # ChaffColors.amber
BACKGROUND = "#0B0C0B"  # ChaffColors.voidGround

M32 = 0xFFFFFFFF

def _i32(x):
    x &= M32
    return x - 0x100000000 if x & 0x80000000 else x

def _imul(a, b):
    return _i32((_i32(a) * _i32(b)) & M32)

def mulberry32(seed):
    """The same PRNG the design page draws with, so the two cannot diverge."""
    state = [_i32(seed)]

    def rnd():
        state[0] = _i32(state[0] + 0x6D2B79F5)
        a = state[0]
        t = _imul(a ^ ((a & M32) >> 15), 1 | a)
        t = _i32(_i32(t + _imul(t ^ ((t & M32) >> 7), 61 | t)) ^ t)
        return ((t ^ ((t & M32) >> 14)) & M32) / 4294967296

    return rnd

def in_safe(x, y, pad=0.0):
    return math.hypot(x - CX, y - CY) <= SAFE - pad

def in_arc(x, y):
    """The annulus the `C` occupies: radius 15-30, with a gap of +/-42 deg."""
    dx, dy = x - CX, y - CY
    d = math.hypot(dx, dy)
    if not 15 <= d <= 30:
        return False
    return not -42 < math.degrees(math.atan2(dy, dx)) < 42

def strokes():
    r = mulberry32(SEED)
    out, guard = [], 0
    while len(out) < COUNT and guard < 8000:
        guard += 1
        a = math.atan2(r() * 2 - 1, r() * 2 - 1)
        rad = math.sqrt(r()) * (SAFE - 4)
        x, y = CX + math.cos(a) * rad, CY + math.sin(a) * rad
        ln = 4 + r() * 9
        if in_arc(x, y):
            # tangent, quantised to 15 deg so the angle set stays finite
            t = math.degrees(math.atan2(y - CY, x - CX)) + 90.0
            ang = math.radians(round(t / 15.0) * 15.0)
        else:
            ang = math.radians(ANGLES[int(r() * len(ANGLES))])
        x1, y1 = x - math.cos(ang) * ln / 2, y - math.sin(ang) * ln / 2
        x2, y2 = x + math.cos(ang) * ln / 2, y + math.sin(ang) * ln / 2
        if not in_safe(x1, y1, 1) or not in_safe(x2, y2, 1):
            continue
        out.append((x1, y1, x2, y2))
    if len(out) != COUNT:
        sys.exit(f"generator produced {len(out)} strokes, expected {COUNT}")
    return out

# ── the two acceptance figures, recomputed on every run

def _coverage(ss, px):
    """Box-downsampled ink coverage at px*px, supersampled ss per axis."""
    n = px * ss
    scale = n / CANVAS
    grid = [[0.0] * n for _ in range(n)]
    hw = STROKE / 2.0 * scale
    for x1, y1, x2, y2 in ss_strokes:
        ax, ay, bx, by = x1 * scale, y1 * scale, x2 * scale, y2 * scale
        dx, dy = bx - ax, by - ay
        L2 = dx * dx + dy * dy or 1e-9
        for iy in range(max(0, int(min(ay, by) - hw - 2)),
                        min(n - 1, int(max(ay, by) + hw + 2)) + 1):
            for ix in range(max(0, int(min(ax, bx) - hw - 2)),
                            min(n - 1, int(max(ax, bx) + hw + 2)) + 1):
                px_c, py_c = ix + 0.5, iy + 0.5
                t = ((px_c - ax) * dx + (py_c - ay) * dy) / L2
                t = 0.0 if t < 0 else (1.0 if t > 1 else t)
                if math.hypot(px_c - (ax + t * dx),
                              py_c - (ay + t * dy)) <= hw:
                    grid[iy][ix] = 1.0
    out = [[0.0] * px for _ in range(px)]
    inv = 1.0 / (ss * ss)
    for cy in range(px):
        for cx in range(px):
            s = 0.0
            for j in range(cy * ss, (cy + 1) * ss):
                row = grid[j]
                for i in range(cx * ss, (cx + 1) * ss):
                    s += row[i]
            out[cy][cx] = s * inv
    return out

def verify():
    """Both acceptance figures for the mark.

    density ratio at 24 dp -- what reads at distance; must stay near 1.0
    tangent deviation      -- what makes the `C` readable in the hand
    """
    cov = _coverage(8, 24)
    ins, outs = [], []
    for cy in range(24):
        for cx in range(24):
            x = (cx + 0.5) / 24 * CANVAS
            y = (cy + 0.5) / 24 * CANVAS
            if in_safe(x, y):
                (ins if in_arc(x, y) else outs).append(cov[cy][cx])
    ratio = (sum(ins) / len(ins)) / (sum(outs) / len(outs))

    dev = []
    for x1, y1, x2, y2 in ss_strokes:
        mx, my = (x1 + x2) / 2, (y1 + y2) / 2
        if not in_arc(mx, my):
            continue
        th = math.degrees(math.atan2(y2 - y1, x2 - x1))
        tg = math.degrees(math.atan2(my - CY, mx - CX)) + 90.0
        dev.append(abs((th - tg + 90) % 180 - 90))
    tangent = sum(dev) / len(dev)

    print(f"  density ratio at 24 dp : {ratio:.2f}   (control 1.02, fail >= 1.35)")
    print(f"  tangent deviation      : {tangent:.1f} deg (random 45.0, fail >= 15)")
    if ratio >= 1.35:
        sys.exit("the mark has grown a silhouette")
    if tangent >= 15:
        sys.exit("the C is no longer readable")

# ── emitters

def path_data():
    return " ".join(
        f"M{x1:.2f},{y1:.2f}L{x2:.2f},{y2:.2f}" for x1, y1, x2, y2 in ss_strokes
    )

def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        fh.write(text)
    print(f"  wrote {os.path.relpath(path, ROOT)}")

def emit_vector():
    header = ("<!-- Generated by tool/generate_mark.py. Do not edit: the mark "
              "is\n     reproducible from a seed, and a hand edit breaks that."
              " -->\n")
    write(os.path.join(RES, "drawable", "ic_launcher_foreground.xml"),
          header +
          '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
          '    android:width="108dp"\n'
          '    android:height="108dp"\n'
          '    android:viewportWidth="108"\n'
          '    android:viewportHeight="108">\n'
          '    <path\n'
          f'        android:strokeColor="{FOREGROUND}"\n'
          f'        android:strokeWidth="{STROKE}"\n'
          '        android:strokeLineCap="butt"\n'
          '        android:strokeLineJoin="miter"\n'
          f'        android:pathData="{path_data()}" />\n'
          '</vector>\n')

    # The monochrome layer is the same geometry with no colour of its own: the
    # system tints it from the wallpaper palette, which is what gives the icon a
    # different appearance on every device.
    write(os.path.join(RES, "drawable", "ic_launcher_monochrome.xml"),
          header +
          '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
          '    android:width="108dp"\n'
          '    android:height="108dp"\n'
          '    android:viewportWidth="108"\n'
          '    android:viewportHeight="108">\n'
          '    <path\n'
          '        android:strokeColor="#FFFFFFFF"\n'
          f'        android:strokeWidth="{STROKE}"\n'
          '        android:strokeLineCap="butt"\n'
          '        android:strokeLineJoin="miter"\n'
          f'        android:pathData="{path_data()}" />\n'
          '</vector>\n')

    adaptive = (
        header +
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background" />\n'
        '    <foreground android:drawable="@drawable/ic_launcher_foreground" />\n'
        '    <monochrome android:drawable="@drawable/ic_launcher_monochrome" />\n'
        '</adaptive-icon>\n')
    for name in ("ic_launcher.xml", "ic_launcher_round.xml"):
        write(os.path.join(RES, "mipmap-anydpi-v26", name), adaptive)

    write(os.path.join(RES, "values", "ic_launcher_background.xml"),
          header +
          '<resources>\n'
          f'    <color name="ic_launcher_background">{BACKGROUND}</color>\n'
          '</resources>\n')

def emit_png():
    try:
        from PIL import Image, ImageDraw
    except ImportError:
        print("  Pillow not installed — skipping the legacy raster mipmaps")
        return
    # Legacy square icons for any surface that does not use the adaptive one.
    for bucket, px in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96),
                       ("xxhdpi", 144), ("xxxhdpi", 192)):
        ss = 4
        img = Image.new("RGB", (px * ss, px * ss), BACKGROUND)
        d = ImageDraw.Draw(img)
        k = px * ss / CANVAS
        w = max(1, round(STROKE * k))
        for x1, y1, x2, y2 in ss_strokes:
            d.line((x1 * k, y1 * k, x2 * k, y2 * k), fill=FOREGROUND, width=w)
        img = img.resize((px, px), Image.LANCZOS)
        path = os.path.join(RES, f"mipmap-{bucket}", "ic_launcher.png")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        img.save(path, optimize=True)
        print(f"  wrote {os.path.relpath(path, ROOT)} ({px}px)")

ss_strokes = strokes()

if __name__ == "__main__":
    print(f"  {len(ss_strokes)} strokes, seed {SEED}")
    verify()
    emit_vector()
    emit_png()
