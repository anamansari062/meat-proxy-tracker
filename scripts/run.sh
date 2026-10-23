#!/bin/bash
set -euo pipefail
TASK_PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
"$TASK_PROJECT_ROOT/scripts/build-app.sh"
open "$TASK_PROJECT_ROOT/dist/Meatcheck.app"
