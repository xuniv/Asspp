#!/bin/bash
set -euo pipefail
xcode_path=$(python3 - <<'PY'
import plistlib, re
from pathlib import Path
choices = []
for alias in Path('/Applications').glob('Xcode*.app'):
    # Runner images also link Xcode_<version>.app to release candidates.
    path = alias.resolve()
    if re.search(r'beta|release[ _-]*candidate|[ _-]rc', path.name, re.I):
        continue
    with (path / 'Contents/Info.plist').open('rb') as stream:
        version = plistlib.load(stream)['CFBundleShortVersionString']
    if re.fullmatch(r'\d+(\.\d+)*', version) and int(version.split('.')[0]) >= 26:
        choices.append((tuple(map(int, version.split('.'))), path))
if not choices:
    raise SystemExit('No stable Xcode 26 or newer is installed')
print(max(choices)[1])
PY
)
# Keep selection local to this job, including on a persistent build host.
export DEVELOPER_DIR="$xcode_path/Contents/Developer"
if [[ -n "${GITHUB_ENV:-}" ]]; then
    printf 'DEVELOPER_DIR=%s\n' "$DEVELOPER_DIR" >> "$GITHUB_ENV"
fi
xcodebuild -version
