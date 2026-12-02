#!/usr/bin/env python3
"""Compares two render dumps file by file and prints a table (scripts/render-compare.sh).

Usage: compare.py BASE HEAD

Byte-identical files pass. Raw RGBA files (an 8-byte little-endian width and height, then
RGBA8) that differ are compared pixel by pixel: the table gives the count of differing
pixels and their bounding box. Any difference, or a file only one side has, fails.
"""
import os
import struct
import sys


def pixels(x, y):
    wx, hx = struct.unpack("<II", x[:8])
    wy, hy = struct.unpack("<II", y[:8])
    if (wx, hx) != (wy, hy):
        return f"size {wx}x{hx} -> {wy}x{hy}"
    px, py = x[8:], y[8:]
    n, box = 0, None
    row = wx * 4
    for top in range(hx):
        a, b = px[top * row : (top + 1) * row], py[top * row : (top + 1) * row]
        if a == b:
            continue
        for i in range(0, row, 4):
            if a[i : i + 4] != b[i : i + 4]:
                n += 1
                c = i // 4
                box = (min(box[0], c), min(box[1], top), max(box[2], c), max(box[3], top)) if box else (c, top, c, top)
    return f"{n} of {wx * hx} pixels differ, in x {box[0]}-{box[2]}, y {box[1]}-{box[3]}"


def main(base, head):
    a, b = set(os.listdir(base)), set(os.listdir(head))
    rows, bad = [], 0
    for name in sorted(a | b):
        if name not in a or name not in b:
            rows.append((name, f"only in {'base' if name in a else 'head'}"))
            bad += 1
            continue
        x = open(os.path.join(base, name), "rb").read()
        y = open(os.path.join(head, name), "rb").read()
        if x == y:
            rows.append((name, "identical"))
            continue
        bad += 1
        if name.endswith(".rgba") and len(x) >= 8 and len(y) >= 8:
            rows.append((name, pixels(x, y)))
        else:
            rows.append((name, f"differs ({len(x)} -> {len(y)} bytes)"))
    width = max([len(r[0]) for r in rows] + [4])
    print(f"| {'File'.ljust(width)} | Result |")
    print(f"| {'-' * width} | --- |")
    for name, result in rows:
        print(f"| {name.ljust(width)} | {result} |")
    print(f"\n{len(rows) - bad} identical, {bad} differ or missing, of {len(rows)} files")
    return 1 if bad or not rows else 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        print(__doc__)
        sys.exit(2)
    sys.exit(main(sys.argv[1], sys.argv[2]))
