#!/usr/bin/env python3
"""Package a local build with UTF-8 paths and UNIX modes, without Finder metadata."""
import sys
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED


def archive(app, target):
    if app.is_symlink() or not app.is_dir() or app.suffix != ".app":
        raise ValueError("Expected an application bundle")
    entries = sorted(app.rglob("*"))
    for item in entries:
        rel = item.relative_to(app)
        if item.is_symlink() or not (item.is_file() or item.is_dir()):
            raise ValueError(f"Unexpected bundle entry: {rel}")
        if any(part.startswith(".") for part in rel.parts):
            raise ValueError(f"Hidden item in staged bundle: {rel}")
        if item.suffix.lower() in {".jpg", ".jpeg", ".webp", ".heic", ".png", ".icns", ".psd", ".gif", ".pdf"}:
            if str(rel) not in {"Contents/Resources/AppIcon.icns", "Contents/Resources/Ari.png"}:
                raise ValueError(f"Unexpected art: {rel}")
    with ZipFile(target, "x", compression=ZIP_DEFLATED, compresslevel=9) as output:
        for entry in [app] + entries:
            output.write(entry, entry.relative_to(app.parent))
    with ZipFile(target) as result:
        if result.testzip() is not None:
            raise OSError("Corrupted archive")
        for item in entries:
            if item.is_file() and result.read(str(item.relative_to(app.parent))) != item.read_bytes():
                raise OSError("Archive mismatch")


if __name__ == "__main__":
    archive(Path(sys.argv[1]), Path(sys.argv[2]))
