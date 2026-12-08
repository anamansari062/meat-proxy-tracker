#!/bin/bash
set -euo pipefail
TASK_PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$TASK_PROJECT_ROOT"
swift build
swiftc -DKEYCHAIN_WRITER -target "$(uname -m)-apple-macos13.0" -I .build/debug/Modules scripts/VerifyKeychain.swift .build/debug/MeatcheckCore.build/*.o -o .build/keychain-writer
swiftc -target "$(uname -m)-apple-macos13.0" -I .build/debug/Modules scripts/VerifyKeychain.swift .build/debug/MeatcheckCore.build/*.o -o .build/keychain-reader
codesign --force --sign - .build/keychain-writer
codesign --force --sign - .build/keychain-reader
python3 - <<'PY'
from pathlib import Path
import subprocess, uuid
root=Path.cwd()
writer=root/'.build/keychain-writer'
reader=root/'.build/keychain-reader'
scope=str(uuid.uuid4())
try:
    subprocess.run([str(writer),scope,'create'],check=True,timeout=12)
    subprocess.run([str(reader),scope,'check'],check=True,timeout=12)
finally:
    subprocess.run([str(writer),scope,'cleanup'],check=True,timeout=12)
PY
