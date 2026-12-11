#!/usr/bin/env python3
"""规范化 XcodeGen 生成的 Products 组顺序。

XcodeGen 用字典值数组构建 Products 组，不同机器/二进制上的迭代顺序不同，
会让 Xcode 工程出现只涉及顺序的 diff。按对象 UUID 排序后结果稳定。
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

PRODUCTS_PATTERN = re.compile(
    r"(\t\t[A-F0-9]{24} /\* Products \*/ = \{\n"
    r"\t\t\tisa = PBXGroup;\n"
    r"\t\t\tchildren = \(\n)"
    r"(.*?)"
    r"(\t\t\t\);)",
    re.DOTALL,
)


def normalize(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    match = PRODUCTS_PATTERN.search(text)
    if match is None:
        raise SystemExit(f"错误：{path} 中未找到 Products 组")
    children = [line for line in match.group(2).splitlines() if line.strip()]
    children.sort(key=lambda line: line.strip())
    body = "".join(f"{line}\n" for line in children)
    path.write_text(
        text[: match.start()] + match.group(1) + body + match.group(3) + text[match.end() :],
        encoding="utf-8",
    )


def main() -> int:
    if len(sys.argv) != 2:
        print("用法：normalize-project.py <project.pbxproj>", file=sys.stderr)
        return 2
    normalize(Path(sys.argv[1]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
