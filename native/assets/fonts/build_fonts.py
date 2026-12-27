"""Writes the static TTF instances mint draws with, from the Electron app's @fontsource-variable packages.

CoreText registers one face per file (`Runner.font`), so each weight the interface uses is its own
instance of the variable font. Run from `native/`: python3 assets/fonts/build_fonts.py <node_modules>.
"""
import io
import math
import shutil
import sys
from pathlib import Path

from fontTools.pens.recordingPen import DecomposingRecordingPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

# The Electron app loads no italic for its code fonts, so Chromium slants the upright face by this
# share of the height (Skia's synthetic italic). Code comments are italic, so mint ships that slant.
SLANT = 0.25

FAMILIES = {
    # id: (package, file stem, axis, weights, italic weights, slanted weights)
    "geist": ("geist", "geist", "wght", [400, 500, 600], [400], []),
    "inter": ("inter", "inter", "wght", [400, 500, 600], [400], []),
    "atkinson": ("atkinson-hyperlegible-next", "atkinson-hyperlegible-next", "wght", [400, 500, 600], [400], []),
    "newsreader": ("newsreader", "newsreader", "wght", [400, 500, 600], [400], []),
    "literata": ("literata", "literata", "wght", [400, 500, 600], [400], []),
    "geist-mono": ("geist-mono", "geist-mono", "wght", [400, 500], [], [400]),
    "jetbrains-mono": ("jetbrains-mono", "jetbrains-mono", "wght", [400, 500], [], [400]),
    "fira-code": ("fira-code", "fira-code", "wght", [400, 500], [], [400]),
}


def instance(src: Path, weight: int) -> TTFont:
    font = TTFont(io.BytesIO(src.read_bytes()))
    font.flavor = None
    axes = {a.axisTag: a for a in font["fvar"].axes} if "fvar" in font else {}
    pins = {}
    for tag, axis in axes.items():
        if tag == "wght":
            pins[tag] = max(axis.minValue, min(axis.maxValue, weight))
        else:
            pins[tag] = axis.defaultValue
    return instancer.instantiateVariableFont(font, pins, updateFontNames=False) if pins else font


def slanted(font: TTFont) -> TTFont:
    """`font` with every outline sheared right by SLANT and named as its italic."""
    glyphs = font.getGlyphSet()
    glyf = font["glyf"]
    order = font.getGlyphOrder()
    drawn = {}
    for name in order:
        # Composites are flattened first, so each outline is sheared once.
        flat = DecomposingRecordingPen(glyphs)
        glyphs[name].draw(flat)
        pen = TTGlyphPen(None)
        flat.replay(TransformPen(pen, (1, 0, SLANT, 1, 0, 0)))
        drawn[name] = pen.glyph()
    hmtx = font["hmtx"]
    for name in order:
        g = drawn[name]
        glyf[name] = g
        g.recalcBounds(glyf)
        hmtx[name] = (hmtx[name][0], getattr(g, "xMin", 0))
    for tag in ("fpgm", "prep", "cvt ", "hdmx", "LTSH", "VDMX"):
        if tag in font:
            del font[tag]
    font["post"].italicAngle = -math.degrees(math.atan(SLANT))
    font["head"].macStyle |= 0x2
    os2 = font["OS/2"]
    os2.fsSelection = (os2.fsSelection & ~0x40) | 0x1
    font["hhea"].caretSlopeRise = 4
    font["hhea"].caretSlopeRun = 1
    names = font["name"]
    family = names.getDebugName(16) or names.getDebugName(1)
    ps = (names.getDebugName(6) or family.replace(" ", "")).split("-")[0]
    names.setName("Italic", 2, 3, 1, 0x409)
    names.setName(f"{family} Italic", 4, 3, 1, 0x409)
    names.setName(f"{ps}-Italic", 6, 3, 1, 0x409)
    names.removeNames(nameID=17)
    return font


def main() -> None:
    modules = Path(sys.argv[1]) / "@fontsource-variable"
    out = Path(__file__).parent
    for fid, (pkg, stem, axis, weights, italics, slants) in FAMILIES.items():
        files = modules / pkg / "files"
        for style, ws in (("normal", weights), ("italic", italics)):
            src = files / f"{stem}-latin-{axis}-{style}.woff2"
            for w in ws:
                suffix = f"{w}" if style == "normal" else f"{w}-italic"
                dst = out / f"{fid}-{suffix}.ttf"
                instance(src, w).save(dst)
                print(dst.name, dst.stat().st_size)
        for w in slants:
            dst = out / f"{fid}-{w}-italic.ttf"
            slanted(instance(files / f"{stem}-latin-{axis}-normal.woff2", w)).save(dst)
            print(dst.name, dst.stat().st_size)
        lic = modules / pkg / "LICENSE"
        if lic.exists():
            shutil.copyfile(lic, out / f"LICENSE-{fid}.txt")


if __name__ == "__main__":
    main()
