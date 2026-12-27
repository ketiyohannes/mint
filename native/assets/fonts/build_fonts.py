"""Writes the static TTF instances mint draws with, from the Electron app's @fontsource-variable packages.

CoreText registers one face per file (`Runner.font`), so each weight the interface uses is its own
instance of the variable font. Run from `native/`: python3 assets/fonts/build_fonts.py <node_modules>.
"""
import io
import shutil
import sys
from pathlib import Path

from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

FAMILIES = {
    # id: (package, file stem, axis, weights, italic weights)
    "geist": ("geist", "geist", "wght", [400, 500, 600], [400]),
    "inter": ("inter", "inter", "wght", [400, 500, 600], [400]),
    "atkinson": ("atkinson-hyperlegible-next", "atkinson-hyperlegible-next", "wght", [400, 500, 600], [400]),
    "newsreader": ("newsreader", "newsreader", "wght", [400, 500, 600], [400]),
    "literata": ("literata", "literata", "wght", [400, 500, 600], [400]),
    "geist-mono": ("geist-mono", "geist-mono", "wght", [400, 500], []),
    "jetbrains-mono": ("jetbrains-mono", "jetbrains-mono", "wght", [400, 500], []),
    "fira-code": ("fira-code", "fira-code", "wght", [400, 500], []),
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


def main() -> None:
    modules = Path(sys.argv[1]) / "@fontsource-variable"
    out = Path(__file__).parent
    for fid, (pkg, stem, axis, weights, italics) in FAMILIES.items():
        files = modules / pkg / "files"
        for style, ws in (("normal", weights), ("italic", italics)):
            src = files / f"{stem}-latin-{axis}-{style}.woff2"
            for w in ws:
                suffix = f"{w}" if style == "normal" else f"{w}-italic"
                dst = out / f"{fid}-{suffix}.ttf"
                instance(src, w).save(dst)
                print(dst.name, dst.stat().st_size)
        lic = modules / pkg / "LICENSE"
        if lic.exists():
            shutil.copyfile(lic, out / f"LICENSE-{fid}.txt")


if __name__ == "__main__":
    main()
