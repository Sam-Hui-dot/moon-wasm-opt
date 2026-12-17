"""Rebuild the local Playground, replay its Playwright checks and record a GIF."""

import io
import json
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "docs" / "demo.gif"
MAX_BYTES = 500_000
FRAME_MS = 2100
BAR_HEIGHT = 72


def caption(frame, title, summary):
    width, height = frame.size
    canvas = Image.new("RGB", (width, height + BAR_HEIGHT), "#0f172a")
    canvas.paste(frame, (0, 0))
    draw = ImageDraw.Draw(canvas)
    draw.rectangle((0, height, width, height + 2), fill="#38bdf8")
    for text, offset, size, color in (
        (title, 12, 24, "#ffffff"),
        (summary, 41, 18, "#cbd5e1"),
    ):
        font = ImageFont.load_default(size=size)
        if font.getlength(text) > width - 48:
            raise ValueError(f"Caption exceeds frame width: {text}")
        draw.text((24, height + offset), text, font=font, fill=color)
    return canvas


def encode(frames):
    # Palette quantization keeps edges sharp without resampling the screenshots.
    for colors in (160, 128, 96, 64, 48, 32):
        indexed = [frame.quantize(colors=colors, dither=Image.Dither.NONE) for frame in frames]
        stream = io.BytesIO()
        indexed[0].save(
            stream, format="GIF", save_all=True, append_images=indexed[1:],
            duration=FRAME_MS, loop=0, optimize=True,
        )
        if stream.tell() <= MAX_BYTES:
            return stream.getvalue(), colors
    raise RuntimeError("The captured frames cannot fit within 500 KB")


def main():
    subprocess.run([sys.executable, "demo/build_web.py"], cwd=ROOT, check=True)
    scratch = ROOT / "demo" / "out"
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="playground-gif-", dir=scratch) as tmp:
        result = subprocess.run(
            ["node", "demo/playground_browser.js", "--frames", tmp],
            cwd=ROOT, check=True, stdout=subprocess.PIPE, encoding="utf-8",
        )
        report = json.loads(result.stdout)
        captured = report.pop("frames")
        if not 6 <= len(captured) <= 8:
            raise ValueError(f"Expected 6–8 frames, captured {len(captured)}")
        frames = []
        for item in captured:
            with Image.open(Path(tmp) / item["file"]) as frame:
                frames.append(caption(frame, item["title"], item["summary"]))

    binary, colors = encode(frames)
    with Image.open(io.BytesIO(binary)) as gif:
        if gif.n_frames != len(frames) or gif.info.get("loop") != 0:
            raise RuntimeError("GIF encoder dropped frames or failed to enable looping")
        for index in range(gif.n_frames):
            gif.seek(index)
            if gif.info.get("duration") != FRAME_MS:
                raise RuntimeError("GIF frame duration differs from the requested timing")
        width, height = gif.size
    OUTPUT.write_bytes(binary)
    report["gif"] = {
        "path": OUTPUT.relative_to(ROOT).as_posix(), "bytes": len(binary),
        "frames": len(frames), "width": width, "height": height,
        "frame_ms": FRAME_MS, "palette_colors": colors, "loop": True,
    }
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
