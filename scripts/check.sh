#!/bin/bash
# One command for developers: unit tests plus the isolated native fixture checks.
# Uses only synthetic data under .build/; never reads real Codex history or credentials.
set -euo pipefail
cd "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
step() { printf '\n== %s\n' "$1"; }
step "Unit tests";            swift test
step "Projects & agents";      ./scripts/verify-projects.sh
step "Get color back (AI)";   ./scripts/verify-ai-quiz.sh
step "Quiz grading";          ./scripts/verify-quiz.sh
step "Color preview";         ./scripts/verify-demo.sh
step "Question service proxy"; (cd proxy && npm ci --silent && npm run --silent typecheck && npm test --silent)
printf '\nAll checks passed.\n'
