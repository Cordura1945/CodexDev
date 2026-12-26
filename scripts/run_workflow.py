#!/usr/bin/env python3
"""Runs the `run:` steps of a filled template's workflow in its folder, to test the real commands."""
import pathlib, subprocess, sys

folder = pathlib.Path(sys.argv[1])
lines = (folder / ".github/workflows/build.yml").read_text(encoding="utf-8").splitlines()
steps, i = [], 0
while i < len(lines):
    text = lines[i].strip().removeprefix("- ")
    if text.startswith("run:"):
        command = text[4:].strip()
        if command == "|":
            indent = len(lines[i + 1]) - len(lines[i + 1].lstrip())
            block = []
            while i + 1 < len(lines) and (not lines[i + 1].strip() or len(lines[i + 1]) - len(lines[i + 1].lstrip()) >= indent):
                i += 1
                block.append(lines[i][indent:])
            command = "\n".join(block)
        steps.append(command)
    i += 1
assert steps
# On Windows a plain "bash" is the one of WSL.
bash = r"C:\Program Files\Git\bin\bash.exe" if sys.platform == "win32" else "bash"
for command in steps:
    print("+", command, flush=True)
    subprocess.run([bash, "-eo", "pipefail", "-c", command], cwd=folder, check=True)
found = [p for p in (folder / "ausgabe").iterdir() if p.suffix in (".ipa", ".apk", ".exe")]
assert len(found) == 1 and found[0].stat().st_size > 10_000, found
print("built", found[0].name, found[0].stat().st_size)
