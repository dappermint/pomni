"""Check tracked and new files for remnants of the removed extension stack."""

import argparse
import os
from pathlib import Path
import re
import subprocess


REMOVED = re.compile(
    rb"luau|(?<!p)omnishell|omniflex|scripthost|configscript|flexrecipe|communitycatalog"
    rb"|(?<!pomni)shell[ _-]?(?:widget|profile|theme|app|style|service|action|request|core|default|gesturetrack|glassprobe)"
    rb"|script[ _-]?(?:shortcut|command|binding|rule|hotkey|gesture)",
    re.I,
)
LUA = re.compile(rb"\blua|\.lua\b", re.I)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-v", "--verbose", action="store_true")
    args = parser.parse_args()
    os.chdir(Path(__file__).resolve().parent.parent)
    names = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
    )
    violations = 0
    for name in names.split(b"\0"):
        if not name or name == b"Scripts/check-native-config.py":
            continue
        path = Path(os.fsdecode(name))
        if not path.is_file() or path.is_symlink():
            continue
        if REMOVED.search(name) or LUA.search(name):
            violations += 1
            if args.verbose:
                print(path)
        with path.open("rb") as source:
            if b"\0" in source.read(8192):
                continue
            source.seek(0)
            for number, line in enumerate(source, 1):
                # The external Neovim theme exporter writes files for Neovim to load.
                editor_output = path.name == "AppThemeNeovimTests.swift" or b"nvim/" in line or b"neovim" in line.lower()
                if REMOVED.search(line) or (not editor_output and LUA.search(line)):
                    violations += 1
                    if args.verbose:
                        print(f"{path}:{number}: {line[:170].decode(errors='replace').strip()}")
    print(f"Native configuration violations: {violations}")
    return int(violations > 0)


if __name__ == "__main__":
    raise SystemExit(main())
