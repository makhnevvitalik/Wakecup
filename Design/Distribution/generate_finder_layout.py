#!/usr/bin/env python3
"""Regenerate the Finder layout template with dmgbuild and Pillow on macOS."""
import argparse
from hashlib import sha256
import json
import subprocess
from pathlib import Path
from shutil import copyfile
from tempfile import TemporaryDirectory
from unicodedata import normalize

WIDTH, HEIGHT = 620, 578
ARROW = [(267, 90), (346, 90), (329, 73), (346, 90), (329, 107)]
SECURITY_LINK = "Open Security.inetloc"
BACKGROUND = ".background.tiff"
BOTTOM_ROW_Y = 406
ICON_LOCATIONS = {
    "Wakecup.app": (166, 90),
    "Applications": (450, 90),
    "Open Wakecup": (166, 242),
    SECURITY_LINK: (450, 242),
    "Installation — Установка.html": (166, BOTTOM_ROW_Y),
    # Align the artwork with the guide when Finder shows hidden files.
    BACKGROUND: (450, BOTTOM_ROW_Y),
}
CAPTIONS = (
    (310, 151, "1. Drag Wakecup to Applications\nChoose Replace if asked."),
    (166, 312, "2. Open Wakecup\nIf blocked, click Done, then go to step 3."),
    (450, 312, "3. Allow launch in Security Settings\nFind Wakecup and click Open Anyway."),
)


def draw_background(path, scale):
    from PIL import Image, ImageDraw, ImageFont

    image = Image.new("RGBA", (WIDTH * scale, HEIGHT * scale))
    draw = ImageDraw.Draw(image)
    color = "#2684eb"
    points = [(x * scale, y * scale) for x, y in ARROW]
    for start, end in zip(points, points[1:]):
        draw.line((start, end), fill=color, width=5 * scale)
    radius = 2.5 * scale
    for x, y in points:
        draw.ellipse((x - radius, y - radius, x + radius, y + radius), fill=color)
    # Finder may show the same image in either appearance. Give the
    # captions their own background so the text stays readable.
    font = ImageFont.truetype("/System/Library/Fonts/SFNS.ttf", 13 * scale)
    for x, y, text in CAPTIONS:
        spacing = 3 * scale
        left, top, right, bottom = draw.multiline_textbbox((0, 0), text, font=font, spacing=spacing, align="center")
        center = x * scale
        width = right - left
        height = bottom - top
        text_x = center - width / 2
        text_y = (y + 6) * scale
        draw.rounded_rectangle(
            (text_x - 8 * scale, y * scale, text_x + width + 8 * scale, text_y + height + 6 * scale),
            radius=6 * scale, fill="#f3f4f6", outline="#c8cbd1", width=scale,
        )
        draw.multiline_text((text_x - left, text_y - top), text, font=font,
                            fill="#292e36", spacing=spacing, align="center")

    image.save(path, dpi=(72 * scale, 72 * scale))


def make_security_link(directory):
    from PIL import Image, ImageDraw

    link = directory / SECURITY_LINK
    copyfile(Path(__file__).with_name("Security Settings.inetloc"), link)
    icon = directory / "security.png"
    image = Image.new("RGBA", (512, 512))
    draw = ImageDraw.Draw(image)
    draw.rounded_rectangle((24, 24, 488, 488), radius=106, fill="#345375")
    draw.polygon(
        [(256, 91), (376, 137), (376, 244), (364, 306), (333, 357),
         (292, 393), (256, 414), (220, 393), (179, 357), (148, 306),
         (136, 244), (136, 137)],
        fill="#F6FAFF",
    )
    draw.arc((217, 180, 295, 267), start=180, end=360, fill="#345375", width=18)
    draw.rounded_rectangle((196, 224, 316, 319), radius=20, fill="#345375")
    draw.ellipse((246, 254, 266, 274), fill="#F6FAFF")
    draw.rounded_rectangle((251, 265, 261, 289), radius=5, fill="#F6FAFF")
    image.save(icon)
    subprocess.run(
        ["/usr/bin/swift", "-e", """
import AppKit

let arguments = CommandLine.arguments
guard let icon = NSImage(contentsOfFile: arguments[1]),
      NSWorkspace.shared.setIcon(icon, forFile: arguments[2], options: []) else {
    fatalError("Could not set the Security shortcut icon")
}
""", str(icon), str(link)],
        check=True,
    )
    return link


def fingerprints(volume):
    return {
        "generator": sha256(Path(__file__).read_bytes()).hexdigest(),
        ".DS_Store": sha256((volume / ".DS_Store").read_bytes()).hexdigest(),
        BACKGROUND: sha256((volume / BACKGROUND).read_bytes()).hexdigest(),
    }


def verify_layout(volume):
    expected = set(ICON_LOCATIONS) | {".DS_Store"}
    filenames = {normalize("NFC", entry.name) for entry in volume.iterdir()}
    if filenames != expected:
        missing = ", ".join(sorted(expected - filenames)) or "none"
        extra = ", ".join(sorted(filenames - expected)) or "none"
        raise SystemExit(f"Unexpected Finder items (missing: {missing}, extra: {extra})")
    metadata = Path(__file__).with_name("FinderLayout.json")
    try:
        if json.loads(metadata.read_text()) == fingerprints(volume):
            return
    except (OSError, ValueError):
        pass
    raise SystemExit("Regenerate FinderLayout.dmg and FinderLayout.json to match the Finder layout")


def regenerate_layout():
    from dmgbuild import build_dmg
    from ds_store import DSStore

    output = Path(__file__).with_name("FinderLayout.dmg")
    with TemporaryDirectory() as directory:
        root = Path(directory)
        standard, retina = root / "arrow-1x.tiff", root / "arrow-2x.tiff"
        draw_background(standard, 1)
        draw_background(retina, 2)
        background = root / "background.tiff"
        subprocess.run(["/usr/bin/tiffutil", "-cathidpicheck", standard, retina, "-out", background], check=True)
        template = root / output.name
        build_dmg(str(template), "Wakecup", settings={
            "format": "UDZO",
            "size": "64m",
            "files": [str(make_security_link(root))],
            "background": str(background),
            "hide": [BACKGROUND],
            "hide_extensions": [SECURITY_LINK],
            "window_rect": ((120, 120), (WIDTH, HEIGHT)),
            "show_icon_preview": False,
            "icon_size": 76,
            "text_size": 12,
            # Match the decomposed filenames on the HFS+ release volume.
            "icon_locations": {normalize("NFD", name): position for name, position in ICON_LOCATIONS.items()},
        })
        mounted = root / "mounted"
        mounted.mkdir()
        subprocess.run(["/usr/bin/hdiutil", "attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen",
                        "-mountpoint", mounted, template], check=True)
        try:
            with DSStore.open(str(mounted / ".DS_Store"), "r") as store:
                for name, position in ICON_LOCATIONS.items():
                    if store[normalize("NFD", name)]["Iloc"] != position:
                        raise ValueError(f"Incorrect Finder position for {name}")
            metadata = fingerprints(mounted)
        finally:
            subprocess.run(["/usr/bin/hdiutil", "detach", "-quiet", mounted], check=True)
        copyfile(template, output)
        output.with_suffix(".json").write_text(json.dumps(metadata, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-mounted", type=Path)
    args = parser.parse_args()
    if args.verify_mounted is None:
        regenerate_layout()
    else:
        verify_layout(args.verify_mounted)
