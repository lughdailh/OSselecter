#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-build/OSselecter.app}
/usr/bin/codesign --verify --deep --strict '-R=identifier org.osselecter.app' "$app"
/usr/bin/python3 - "$app/Contents/MacOS/OSselecter" <<'PY'
import json
import subprocess
import sys
import uuid

binary = sys.argv[1]
boot = ["/usr/sbin/bless", "--getBoot"]
before = subprocess.check_output(boot)
systems = json.loads(subprocess.check_output([binary, "--list"]))
if sum(v["current"] for v in systems) != 1:
    sys.exit("Expected one active system")

def check(identifier, expected):
    result = subprocess.run([binary, "--dry-run", identifier], capture_output=True)
    if result.returncode != expected:
        sys.exit(f"Unexpected dry-run status {result.returncode} (expected {expected})")

for volume in systems:
    check(volume["uuid"], 2 if volume["current"] else 0)
check(str(uuid.uuid4()).upper(), 2)
if subprocess.check_output(boot) != before:
    sys.exit("Default startup disk changed")
print("PASS active, unknown, unchanged boot device")
print(f"PASS {len(systems)-1} alternative(s)" if len(systems)>1 else "SKIP no alternative")
PY
