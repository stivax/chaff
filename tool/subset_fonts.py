#!/usr/bin/env python3
"""Regenerate the bundled typefaces in assets/fonts/.

**Not a build step — run by hand when a font needs to change**, the same shape
as tool/build_libsodium.sh. Requires `fonttools` and `brotli`:

    python3 -m venv .fontenv && .fontenv/bin/pip install fonttools brotli
    .fontenv/bin/python tool/subset_fonts.py

The result is not called Plex. The licence reserves that name and
does not let a modified version use it, and a subset is a modified version. So
every file is renamed to Chaff Sans or Chaff Mono, inside and out. IBM's
copyright, trademark and licence entries stay.

Sources are google/fonts (OFL). Sans is a variable font; three static weights
are instanced out of it so no code path depends on variable-font support.
The subset is Latin + Cyrillic — Ukrainian is not a fallback, so Cyrillic coverage is a correctness property
and every regeneration asserts the Ukrainian-specific glyphs survived.
"""
import os, sys, urllib.request
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer
from fontTools import subset

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "assets", "fonts")
BASE = "https://raw.githubusercontent.com/google/fonts/main/ofl"

SOURCES = {
    "IBMPlexSans-var.ttf": f"{BASE}/ibmplexsans/IBMPlexSans%5Bwdth,wght%5D.ttf",
    "IBMPlexMono-Regular.ttf": f"{BASE}/ibmplexmono/IBMPlexMono-Regular.ttf",
    "IBMPlexMono-Medium.ttf": f"{BASE}/ibmplexmono/IBMPlexMono-Medium.ttf",
    "OFL.txt": f"{BASE}/ibmplexsans/OFL.txt",
}

# Latin + Cyrillic, plus the punctuation the application actually renders: the
# bullet for the obscured field, the middle dot and ellipsis Flutter uses for
# overflow, the hryvnia, the numero sign.
UNICODES = (
    "U+0000-00FF,U+0131,U+0152-0153,U+02BB-02BC,U+02C6,U+02DA,U+02DC,"
    "U+0300-0301,U+0304,U+0308,U+0329,U+2000-206F,U+2074,U+20A0-20BF,"
    "U+2113,U+2116,U+2122,U+2190-2193,U+2212,U+2215,U+FEFF,U+FFFD,"
    "U+0400-045F,U+0472-0473,U+0490-0491,U+04B0-04B1"
)

# Є І Ї Ґ and their lower case, plus the glyphs the unlock screen and the record
# list need.
REQUIRED = {0x0404: "Є", 0x0406: "І", 0x0407: "Ї", 0x0490: "Ґ",
            0x0454: "є", 0x0456: "і", 0x0457: "ї", 0x0491: "ґ",
            0x2022: "•", 0x2026: "…", 0x00B7: "·", 0x20B4: "₴"}

def fetch(tmp):
    os.makedirs(tmp, exist_ok=True)
    for name, url in SOURCES.items():
        dst = os.path.join(tmp, name)
        if os.path.exists(dst):
            continue
        print(f"  fetch {name}")
        urllib.request.urlretrieve(url, dst)

def cut(src, dst):
    subset.main([src, f"--output-file={dst}", f"--unicodes={UNICODES}",
                 "--layout-features=*", "--glyph-names", "--no-hinting",
                 "--desubroutinize", "--name-IDs=*", "--name-legacy",
                 "--notdef-outline", "--recalc-bounds"])
    rename(dst)

# Copyright, trademark, licence and licence address: IBM's words, left alone.
KEPT_NAME_IDS = {0, 7, 13, 14}

def rename(path):
    """Take the reserved name out of every name the font presents."""
    font = TTFont(path, recalcBBoxes=False, recalcTimestamp=False)
    for record in font["name"].names:
        if record.nameID in KEPT_NAME_IDS:
            continue
        text = record.toUnicode()
        renamed = text.replace("IBM Plex", "Chaff").replace("IBMPlex", "Chaff")
        if renamed != text:
            record.string = renamed
        if "Plex" in renamed:
            sys.exit(f"{path}: name {record.nameID} is still {renamed!r}")
    font.save(path)

def main():
    tmp = os.path.join(ROOT, ".font-src")
    fetch(tmp)
    os.makedirs(OUT, exist_ok=True)

    for wght, label in ((400, "Regular"), (500, "Medium"), (600, "SemiBold")):
        f = TTFont(os.path.join(tmp, "IBMPlexSans-var.ttf"))
        instancer.instantiateVariableFont(f, {"wght": wght, "wdth": 100},
                                          inplace=True, updateFontNames=True)
        staged = os.path.join(tmp, f"_sans{wght}.ttf")
        f.save(staged)
        cut(staged, os.path.join(OUT, f"ChaffSans-{label}.ttf"))

    for label in ("Regular", "Medium"):
        cut(os.path.join(tmp, f"IBMPlexMono-{label}.ttf"),
            os.path.join(OUT, f"ChaffMono-{label}.ttf"))

    with open(os.path.join(tmp, "OFL.txt")) as fh, \
            open(os.path.join(OUT, "OFL.txt"), "w") as out:
        out.write(fh.read())

    total, bad = 0, False
    for name in sorted(n for n in os.listdir(OUT) if n.endswith(".ttf")):
        path = os.path.join(OUT, name)
        total += os.path.getsize(path)
        cmap = TTFont(path).getBestCmap()
        missing = [g for cp, g in REQUIRED.items() if cp not in cmap]
        if missing:
            bad = True
            print(f"  {name}: MISSING {' '.join(missing)}")
        else:
            print(f"  {name}: ok, {os.path.getsize(path) / 1024:.1f} KiB")
    print(f"  total {total / 1024:.1f} KiB")
    if bad:
        sys.exit("a required glyph did not survive subsetting")

if __name__ == "__main__":
    main()
