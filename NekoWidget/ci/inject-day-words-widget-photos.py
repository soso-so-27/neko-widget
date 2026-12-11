"""Inject sample cat photos into the day-words or group Widget review.

Edits only the disposable CI checkout of a capture run, never a commit. The
photos are the repository's own fixtures (ci/fixtures/cats): the gray cat on a
light carpet (bright) and the black-and-white cat on a gray sofa (dark),
reduced to 1100 pixels with macOS sips.
"""
import base64
import argparse
import subprocess
import tempfile
from pathlib import Path

CATS = Path(__file__).resolve().parent / "fixtures" / "cats"
parser = argparse.ArgumentParser()
parser.add_argument("view", type=Path)
parser.add_argument("--group-window", action="store_true")
args = parser.parse_args()
photos = {"__DAY_WORDS_BRIGHT_JPEG_BASE64__": "cat-gray-portrait.png",
          "__DAY_WORDS_DARK_JPEG_BASE64__": "cat-tuxedo-landscape.png"}
if args.group_window:
    photos = {"__GROUP_WIDGET_REVIEW_JPEG_BASE64__": "cat-gray-portrait.png"}

view = args.view
source = view.read_text(encoding="utf-8")
with tempfile.TemporaryDirectory() as work:
    for marker, filename in photos.items():
        if source.count(marker) != 1:
            raise SystemExit(f"Missing or duplicate Widget photo marker: {marker}")
        output = Path(work, f"{filename}.jpg")
        subprocess.run(
            ["sips", "-Z", "1100", "-s", "format", "jpeg", "-s", "formatOptions", "85",
             str(CATS / filename), "--out", str(output)],
            check=True, stdout=subprocess.DEVNULL,
        )
        data = output.read_bytes()
        if not data.startswith(b"\xff\xd8") or len(data) > 1024 * 1024:
            raise SystemExit("The Widget photo must be a bounded JPEG")
        source = source.replace(marker, base64.b64encode(data).decode("ascii"))
        print(f"{filename} -> {len(data)} bytes")
view.write_text(source, encoding="utf-8")
