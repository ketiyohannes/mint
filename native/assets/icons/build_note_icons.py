"""Writes `ui/note_icons.blood`: the note toolbar's Phosphor icons as filled triangles.

The toolbar (`src/renderer/src/views/notes/NotesPanel.tsx`) imports its glyphs from Phosphor
directly rather than through `Icon.tsx`, so they are not in mint's icon set. They are cut into
triangles exactly as `build_icons.py` cuts that set, at regular weight.

Run from `native/`: python3 -I assets/icons/build_note_icons.py <mint repo>
"""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_icons import triangles

# The toolbar's buttons, in its order: (enum name, Phosphor component).
ICONS = [
    ("Undo", "ArrowCounterClockwise"),
    ("Redo", "ArrowClockwise"),
    ("H1", "TextHOne"),
    ("H2", "TextHTwo"),
    ("H3", "TextHThree"),
    ("Bold", "TextB"),
    ("Italic", "TextItalic"),
    ("Underline", "TextUnderline"),
    ("Strike", "TextStrikethrough"),
    ("Highlight", "Highlighter"),
    ("Code", "Code"),
    ("Sub", "TextSubscript"),
    ("Sup", "TextSuperscript"),
    ("Bullets", "ListBullets"),
    ("Numbers", "ListNumbers"),
    ("Checks", "ListChecks"),
    ("Quote", "Quotes"),
    ("CodeBlock", "CodeBlock"),
    ("Math", "MathOperations"),
    ("Rule", "Minus"),
    ("Link", "LinkSimple"),
    ("AlignLeft", "TextAlignLeft"),
    ("AlignCenter", "TextAlignCenter"),
    ("AlignRight", "TextAlignRight"),
    ("Eraser", "Eraser"),
]


def main():
    repo = Path(sys.argv[1])
    defs = repo / "node_modules/@phosphor-icons/react/dist/defs"
    blob = bytearray()
    starts = []
    for name, comp in ICONS:
        js = (defs / f"{comp}.es.js").read_text()
        frag = js[js.index('"regular"') :]
        d = re.search(r'd: "([^"]+)"', frag).group(1)
        tris = triangles(d)
        starts.append(len(blob) // 7)
        for pa, pb, pc, flags in tris:
            blob.extend([pa[0], pa[1], pb[0], pb[1], pc[0], pc[1], flags])
        print(f"{name}: {len(tris)}", file=sys.stderr)
    starts.append(len(blob) // 7)
    names = [n for n, _ in ICONS]
    lines = [
        "namespace mint.ui",
        "",
        "// Written by `assets/icons/build_note_icons.py` from the Phosphor glyphs of the original's note",
        "// toolbar; do not edit by hand. Triangles are packed as in `ui/widgets/icon_shapes.blood`.",
        "",
        "/// The note toolbar's icons, in its order.",
        "@derive(std.Eq, Copy, Show)",
        "pub enum NoteIcon {",
    ]
    lines += [f"    {n}," for n in names]
    lines += ["}", "", "/// The icon's index in `NOTE_ICON_START`.", "pub fn NoteIcon.index(n: NoteIcon) -> u64 {", "    match n {"]
    lines += [f"        .{n} => {i}," for i, n in enumerate(names)]
    lines += ["    }", "}", ""]
    lines.append("/// Where each icon's triangles start in `NOTE_ICON_TRIS`, counted in triangles; the last entry is the total.")
    lines.append(f"pub const NOTE_ICON_START: [u32; {len(starts)}] = [{', '.join(str(s) for s in starts)}]")
    lines.append("")
    lines.append(f"pub const NOTE_ICON_TRIS: [u8; {len(blob)}] = b\"{''.join(f'\\x{b:02x}' for b in blob)}\"")
    out = Path(__file__).resolve().parents[2] / "ui/note_icons.blood"
    out.write_text("\n".join(lines) + "\n")
    print(f"{len(starts) - 1} icons, {starts[-1]} triangles, {len(blob)} bytes", file=sys.stderr)


if __name__ == "__main__":
    main()
