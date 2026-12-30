#!/usr/bin/env bash
# Runs every check this repo has, in parallel, and summarises the outcome.
# CI (.github/workflows/ci.yml) calls this same script, so a local pass and a
# CI pass mean the same thing. Dev-only: never distributed to other repos.
#
# Usage: ./scripts/check.sh [--strict]
#   --strict  a check skipped because its tool is missing counts as a failure
#
# Logs: .llm/check/<check>.log   Exit code: 0 only if nothing failed.
set -uo pipefail

STRICT=0
case "${1:-}" in
  "") ;;
  --strict) STRICT=1 ;;
  *) echo "usage: check.sh [--strict]" >&2; exit 2 ;;
esac

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "not inside a git repository" >&2; exit 2; }
cd "$ROOT" || exit 2
LOG_DIR="$ROOT/.llm/check"
mkdir -p "$LOG_DIR" || exit 2

NAMES=(); PIDS=(); SKIPPED=()

start() {
  local name="$1"; shift
  "$@" > "$LOG_DIR/$name.log" 2>&1 &
  NAMES+=("$name"); PIDS+=("$!")
}

skip() { SKIPPED+=("$1"); echo "SKIP  $1 ($2)"; }

check_shell_scripts() {
  local f bad=0 count=0
  while IFS= read -r f; do
    count=$((count + 1))
    bash -n "$f" || bad=1
    # lib/ files are sourced, never run. Windows has no executable bit.
    case "$f" in */lib/*) continue ;; esac
    if [ "$WINDOWS" -eq 0 ] && [ ! -x "$f" ]; then
      echo "not executable (chmod +x, then commit): $f"
      bad=1
    fi
  done < <(git ls-files --cached --others --exclude-standard -- '*.sh')
  echo "$count scripts checked"
  [ "$count" -gt 0 ] && [ "$bad" -eq 0 ]
}

case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) WINDOWS=1 ;; *) WINDOWS=0 ;; esac

start shell-scripts check_shell_scripts
start copilot-agents ./scripts/sync-copilot-agents.sh --check
start hooks bash tools/workflow/test/test-hooks.sh
start shim-bash bash tools/ai-bootstrap/test/test-shim.sh
if [ "$WINDOWS" -eq 0 ]; then
  start workflow-bash bash tools/workflow/test/test-workflow.sh
  start install-bash bash tools/ai-bootstrap/test/test-install.sh
  start bootstrap-bash bash tools/ai-bootstrap/test/test-bootstrap.sh
else
  echo "NOTE  the other bash suites run on Linux/macOS only"
fi

if command -v pwsh >/dev/null 2>&1; then
  start install-pwsh pwsh -NoProfile -File tools/ai-bootstrap/test/test-install.ps1
  start shim-pwsh pwsh -NoProfile -File tools/ai-bootstrap/test/test-shim.ps1
  if pwsh -NoProfile -Command 'if (-not (Get-Module -ListAvailable powershell-yaml)) { exit 1 }' >/dev/null 2>&1; then
    start workflow-pwsh pwsh -NoProfile -File tools/workflow/test/test-workflow.ps1
    start bootstrap-pwsh pwsh -NoProfile -File tools/ai-bootstrap/test/test-bootstrap.ps1
  else
    skip workflow-pwsh "run: Install-Module powershell-yaml -Scope CurrentUser"
    skip bootstrap-pwsh "needs powershell-yaml too"
  fi
else
  skip install-pwsh "pwsh not installed"
  skip shim-pwsh "pwsh not installed"
  skip workflow-pwsh "pwsh not installed"
  skip bootstrap-pwsh "pwsh not installed"
fi

FAILED=()
for i in "${!PIDS[@]}"; do
  if wait "${PIDS[$i]}"; then
    echo "PASS  ${NAMES[$i]}"
  else
    echo "FAIL  ${NAMES[$i]}"
    FAILED+=("${NAMES[$i]}")
  fi
done

for name in "${FAILED[@]:-}"; do
  [ -n "$name" ] || continue
  echo
  echo "--- $name: last 30 lines of .llm/check/$name.log"
  tail -n 30 "$LOG_DIR/$name.log"
done

echo
echo "${#PIDS[@]} run, ${#FAILED[@]} failed, ${#SKIPPED[@]} skipped. Logs: .llm/check/"
[ "${#FAILED[@]}" -eq 0 ] || exit 1
[ "$STRICT" -eq 0 ] || [ "${#SKIPPED[@]}" -eq 0 ] || { echo "--strict: skipped checks count as failures"; exit 1; }
