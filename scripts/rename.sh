#!/bin/bash
set -euo pipefail
usage="usage: scripts/rename.sh <Display Name> <slug>: renames the product everywhere it is named"
[ "$#" -eq 2 ] || { echo "$usage" >&2; exit 2; }
new_name="$1"
new_slug="$2"
[[ "$new_name" =~ ^[A-Za-z0-9][A-Za-z0-9\ ]{0,40}$ ]] || { echo "rename: the display name may hold only letters, digits and spaces" >&2; exit 2; }
[[ "$new_slug" =~ ^[a-z0-9][a-z0-9-]{0,40}$ ]] || { echo "rename: the slug may hold only lower-case letters, digits and hyphens" >&2; exit 2; }
root="$(git rev-parse --show-toplevel)"
cd "$root"
python3 -I - "$new_name" "$new_slug" <<'PY'
import pathlib, sys, tomllib
new_name, new_slug = sys.argv[1:]
product = tomllib.load(open("Cargo.toml", "rb"))["workspace"]["metadata"]["product"]
old_name, old_slug = product["name"], product["slug"]
for path in ("Cargo.toml", "crates/api/src/lib.rs", "crates/app/tauri.conf.json", "README.md", "NOTICE"):
    p = pathlib.Path(path)
    p.write_text(p.read_text().replace(old_name, new_name).replace(old_slug, new_slug))
print(f"rename: {old_name} ({old_slug}) -> {new_name} ({new_slug})")
PY
cargo run -q -p cli -- schema > schema/api.schema.json
python3 -I scripts/check/repo_rules.py
