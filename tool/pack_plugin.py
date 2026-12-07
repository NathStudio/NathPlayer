#!/usr/bin/env python3
"""Packs a plugin folder into a .mplugin file (a plain ZIP archive).

Usage: python tool/pack_plugin.py examples/internet-archive out/my-plugin.mplugin

The folder must contain manifest.json and the entry file named in it.
Files are written in a fixed order with a fixed timestamp so the same input
always produces the same bytes (and the same SHA-256).
"""
import json
import os
import sys
import zipfile

ALLOWED_EXTRA = {"README.md", "LICENSE", "icon.png"}


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    src, out = sys.argv[1], sys.argv[2]
    with open(os.path.join(src, "manifest.json"), encoding="utf-8") as f:
        entry = json.load(f)["entry"]
    names = ["manifest.json", entry] + sorted(
        n for n in os.listdir(src) if n in ALLOWED_EXTRA
    )
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zf:
        for name in names:
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            with open(os.path.join(src, name), "rb") as f:
                zf.writestr(info, f.read())
    print(f"wrote {out} ({os.path.getsize(out)} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
