#!/bin/bash
set -euo pipefail
cd -P "$(dirname "$0")/.."

# 同一份预检可供本地、PR和标签构建使用。严格解码，禁止静默替换错误字节。
python3 -B - "$@" <<'PY'
from pathlib import Path
import re
import sys

def read(path):
    if not Path(path).is_file():
        sys.exit(f"Missing release input: {path}")
    data = Path(path).read_bytes()
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as error:
        sys.exit(f"{path} contains invalid UTF-8 at byte {error.start}")
    if not text.strip() or "\0" in text or "\ufffd" in text:
        sys.exit(f"Empty or invalid text in {path}")
    return text

value = read("VERSION")
if not re.fullmatch(r"(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\n?", value, flags=re.ASCII):
    sys.exit("VERSION must be a single major.minor.patch line")
version = value.strip()
if len(sys.argv) > 1 and sys.argv[1:] != ["v" + version]:
    sys.exit("Release tag must match v" + version)
notes = read(f"docs/releases/{version}.md")
if not re.search(r"(?<![\d.])" + re.escape(version) + r"(?![\d.])", notes.splitlines()[0]) or not "\n".join(notes.splitlines()[1:]).strip():
    sys.exit("Release notes need a version heading and a nonempty body")
for path in ("README.txt", "使用说明.txt"):
    if not re.match(r"^GeminiApprover " + re.escape(version) + r"(?![\d.])", read(path).splitlines()[0]):
        sys.exit(f"Stale version in {path}")
for path in ("BRIDGE.md", "BRIDGE.en.md"):
    if not re.search(r"GeminiApprover " + re.escape(version.rsplit(".", 1)[0]) + r"(?![\d.])", read(path).splitlines()[0]):
        sys.exit(f"Stale protocol in {path}")
read("LICENSE")
for language in ("en", "zh-Hans"):
    root = Path("resources") / (language + ".lproj")
    read(root / "Localizable.strings")
    read(root / "Localizable.stringsdict")
    for file in root.rglob("*"):
        if file.is_symlink():
            sys.exit(f"Unexpected localized resource link: {file}")
        if file.suffix in (".stringsdict", ".strings", ".md"):
            read(file)
print(f"Validated GeminiApprover {version} metadata and UTF-8 resources")
PY
