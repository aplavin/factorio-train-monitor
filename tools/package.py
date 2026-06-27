#!/usr/bin/env python3
"""
Build a self-contained mod zip for the Factorio mod portal.

Produces ../<name>_<version>.zip containing a single top-level folder "<name>_<version>/" with the
publishable mod files. Excludes development-only things: the tools/ folder, screenshot.png, the git
metadata, and any zip artifacts. (The output zip is *.zip, which the repo's .gitignore already
ignores.)

Usage: python3 tools/package.py
"""
import json, os, sys, zipfile

TOOLS = os.path.dirname(os.path.abspath(__file__))
MOD_ROOT = os.path.dirname(TOOLS)

EXCLUDE_DIRS = {"tools", ".git"}
EXCLUDE_FILES = {".DS_Store", ".gitignore", "screenshot.png"}


def main():
    with open(os.path.join(MOD_ROOT, "info.json")) as f:
        info = json.load(f)
    root = f"{info['name']}_{info['version']}"        # required portal layout: one folder, name_version
    out = os.path.join(MOD_ROOT, root + ".zip")
    if os.path.exists(out):
        os.remove(out)

    n = 0
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for dirpath, dirnames, filenames in os.walk(MOD_ROOT):
            dirnames[:] = [d for d in dirnames if d not in EXCLUDE_DIRS]
            for name in filenames:
                if name in EXCLUDE_FILES or name.endswith(".zip"):
                    continue
                full = os.path.join(dirpath, name)
                rel = os.path.relpath(full, MOD_ROOT)
                z.write(full, os.path.join(root, rel))
                n += 1

    print(f"wrote {out}  ({n} files)")


if __name__ == "__main__":
    main()
