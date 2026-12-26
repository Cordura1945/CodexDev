#!/usr/bin/env python3
"""Collects the licence texts of every crate that is linked into the app, equal texts only once.

Usage: scripts/rust_licenses.py <codex-rs with the patch applied> <ripgrep source>
Writes App/Resources/Licenses/Rust-Bibliotheken.txt. Run it again whenever a Cargo.lock changes.
"""
import collections, json, pathlib, re, subprocess, sys

root = pathlib.Path(__file__).resolve().parent.parent
TARGET = "aarch64-apple-ios"


def linked(manifest, package):
    data = json.loads(subprocess.run(["cargo", "metadata", "--locked", "--format-version", "1", "--filter-platform", TARGET, "--manifest-path", manifest],
                                     check=True, capture_output=True).stdout)
    packages = {p["id"]: p for p in data["packages"]}
    nodes = {n["id"]: n for n in data["resolve"]["nodes"]}
    todo, seen = [next(i for i, p in packages.items() if p["name"] == package and i in nodes)], set()
    while todo:
        one = todo.pop()
        if one in seen:
            continue
        seen.add(one)
        # Build scripts and tests are not part of the app.
        todo += [d["pkg"] for d in nodes[one]["deps"] if any(k["kind"] is None for k in d["dep_kinds"])]
    return [packages[i] for i in seen if packages[i]["source"]]


crates = {}
for manifest, package in ((f"{sys.argv[1]}/Cargo.toml", "codexdev-embedded"), (str(root / "engine/git/Cargo.toml"), "codexdev-git"), (f"{sys.argv[2]}/Cargo.toml", "ripgrep")):
    for p in linked(manifest, package):
        crates[(p["name"], p["version"])] = p

texts, without = collections.defaultdict(list), []
for (name, version), p in sorted(crates.items()):
    folder = pathlib.Path(p["manifest_path"]).parent
    files = [f for f in sorted(folder.iterdir()) if f.is_file() and re.match(r"(?i)(licen[sc]e|copying|copyright|notice|unlicense)", f.name)]
    label = f"{name} {version} ({p['license'] or 'siehe Text'})"
    if not files:
        without.append(f"{label}  {p['repository'] or ''}")
    for f in files:
        text = f.read_text(errors="replace").replace("\r\n", "\n").strip()
        texts[re.sub(r"\s+", " ", text)].append((label, text))

out = [f"Rust-Bibliotheken in CodexDEV: {len(crates)}", ""]
for group in sorted(texts.values(), key=lambda g: g[0][0].lower()):
    out += ["=" * 72, *dict.fromkeys(label for label, _ in group), "-" * 72, group[0][1], ""]
if without:
    out += ["=" * 72, "Ohne eigene Lizenzdatei im Paket; es gilt die genannte Lizenz:", *without, ""]
target = root / "App/Resources/Licenses/Rust-Bibliotheken.txt"
target.parent.mkdir(parents=True, exist_ok=True)
target.write_text("\n".join(out))
print(len(crates), "crates,", len(texts), "texts,", len(without), "without a file,", target.stat().st_size, "bytes")
print(collections.Counter(p["license"] for p in crates.values()).most_common(60))
