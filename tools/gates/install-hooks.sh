#!/usr/bin/env bash
set -euo pipefail

ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"

if [ "${1:-}" = "--uninstall" ]; then
  git config --unset core.hooksPath || true
  echo "Uninstalled pre-commit hook (core.hooksPath cleared)"
  exit 0
fi

chmod +x tools/gates/pre-commit
git config core.hooksPath tools/gates
echo "Installed pre-commit hook: core.hooksPath=tools/gates"
echo "Run 'tools/gates/install-hooks.sh --uninstall' to disable."
