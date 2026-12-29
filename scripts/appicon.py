#!/usr/bin/env python3
"""校验或从源图生成 macOS AppIcon 图标集（仅使用标准库与系统 sips）。

默认：读取 App/Assets.xcassets/AppIcon.appiconset/Contents.json，逐个校验 10 个 PNG
的签名与像素尺寸是否与声明的 size × scale 一致。

生成：
  python3 scripts/appicon.py --generate 源图.png
  python3 scripts/appicon.py --generate 源图.png --optical-16 光学优化16.png

--optical-16 用于 16pt 的小尺寸光学变体（应提供 32×32 或更大方形 PNG）：
生成的 icon_16x16.png 与 icon_16x16@2x.png 都从该图缩放，其余尺寸从主源图缩放。
源图建议为 1024×1024 方形 PNG。
"""

from __future__ import annotations

import argparse
import json
import struct
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ICONSET = ROOT / "App" / "Assets.xcassets" / "AppIcon.appiconset"
CONTENTS = ICONSET / "Contents.json"


def png_size(path: Path) -> tuple[int, int]:
    data = path.read_bytes()
    if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path.name} 不是有效的 PNG 文件")
    if data[12:16] != b"IHDR":
        raise ValueError(f"{path.name} 缺少 IHDR 块")
    width, height = struct.unpack(">II", data[16:24])
    return width, height


def load_images() -> list[dict]:
    contents = json.loads(CONTENTS.read_text(encoding="utf-8"))
    return contents.get("images", [])


def expected_pixels(image: dict) -> tuple[int, int]:
    points = int(image["size"].split("x")[0])
    scale = int(image["scale"].rstrip("x"))
    return points * scale, points * scale


def validate() -> int:
    images = load_images()
    failures: list[str] = []
    if len(images) != 10:
        failures.append(f"Contents.json 声明了 {len(images)} 个图标，预期 10 个")
    seen: set[str] = set()
    for image in images:
        filename = image.get("filename")
        if not filename:
            failures.append(f"{image.get('size')}@{image.get('scale')} 缺少 filename")
            continue
        if filename in seen:
            failures.append(f"{filename} 在 Contents.json 中重复声明")
        seen.add(filename)
        path = ICONSET / filename
        if not path.is_file():
            failures.append(f"缺少 {filename}")
            continue
        try:
            width, height = png_size(path)
        except ValueError as error:
            failures.append(str(error))
            continue
        expected_width, expected_height = expected_pixels(image)
        if (width, height) != (expected_width, expected_height):
            failures.append(
                f"{filename}: 实际 {width}×{height}，应为 {expected_width}×{expected_height}"
            )
        else:
            print(f"OK  {filename}: {width}×{height} ({path.stat().st_size} bytes)")

    for path in sorted(ICONSET.glob("*.png")):
        if path.name not in seen:
            print(f"提示  {path.name} 未被 Contents.json 引用")

    if failures:
        for failure in failures:
            print(f"失败  {failure}", file=sys.stderr)
        return 1
    print(f"通过：{len(images)} 个图标尺寸全部匹配。")
    return 0


def generate(source: Path, optical_16: Path | None) -> int:
    if not source.is_file():
        print(f"找不到源图：{source}", file=sys.stderr)
        return 1
    width, height = png_size(source)
    if width != height or width < 1024:
        print(f"源图应为至少 1024×1024 的方形 PNG，实际 {width}×{height}", file=sys.stderr)
        return 1
    if optical_16 is not None:
        if not optical_16.is_file():
            print(f"找不到 16px 光学变体源图：{optical_16}", file=sys.stderr)
            return 1
        optical_size = png_size(optical_16)
        if optical_size[0] != optical_size[1] or optical_size[0] < 32:
            print(f"16px 光学变体源图应为至少 32×32 的方形 PNG，实际 {optical_size[0]}×{optical_size[1]}", file=sys.stderr)
            return 1

    ICONSET.mkdir(parents=True, exist_ok=True)
    for image in load_images():
        filename = image["filename"]
        target_width, target_height = expected_pixels(image)
        image_source = source
        if optical_16 is not None and filename in {"icon_16x16.png", "icon_16x16@2x.png"}:
            image_source = optical_16
        destination = ICONSET / filename
        subprocess.run(
            [
                "/usr/bin/sips",
                "-s", "format", "png",
                "-z", str(target_height), str(target_width),
                str(image_source),
                "--out", str(destination),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        print(f"生成  {filename}: {target_width}×{target_height}")
    return validate()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--generate", type=Path, help="从该方形 PNG 生成全部 10 个图标")
    parser.add_argument("--optical-16", type=Path, help="可选的 16pt 光学优化源图，用于 16×16 与 32×32 图标")
    args = parser.parse_args()
    if args.generate is None:
        if args.optical_16 is not None:
            print("--optical-16 需要与 --generate 一起使用", file=sys.stderr)
            return 2
        return validate()
    return generate(args.generate, args.optical_16)


if __name__ == "__main__":
    sys.exit(main())
