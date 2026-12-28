#!/bin/bash
set -euo pipefail
TASK_PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$TASK_PROJECT_ROOT"
swift build
swiftc -DDEBUG -target "$(uname -m)-apple-macos13.0" -I .build/debug/Modules \
    Sources/Meatcheck/AppStore.swift Sources/Meatcheck/Theme.swift Sources/Meatcheck/Views.swift \
    Sources/Meatcheck/PetView.swift Sources/Meatcheck/PetPreview.swift \
    Sources/Meatcheck/ChatEvidenceView.swift Sources/Meatcheck/QuizView.swift scripts/VerifyDemo.swift \
    .build/debug/MeatcheckCore.build/*.o -o .build/verify-demo
.build/verify-demo --data-directory "$TASK_PROJECT_ROOT/.build/demo-verification" --agent-home "$TASK_PROJECT_ROOT/.build/demo-verification/agent-home"
