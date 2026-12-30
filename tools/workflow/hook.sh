#!/usr/bin/env bash
# What the git and Claude Code hooks run. Bash only: git runs hooks with Bash on
# every system, so there is no PowerShell version to keep in step.
#
#   hook.sh edit        Claude PreToolUse: keep agents from editing frozen tests
#   hook.sh agent-stop  Claude SubagentStop: quick checks before a coding agent finishes
#   hook.sh pre-commit  git pre-commit: secrets, large files, conflict markers, then commit
#   hook.sh commit      frozen tests, then the quick checks
#   hook.sh commit-msg <file>  git commit-msg: the message says enough
#   hook.sh push        git pre-push: the full checks
#
# Called as `workflow hook <mode>`. Its own files are found from its own folder;
# the repository comes from git and the current directory.
#
# Exit code: 0 to go on; 1 (git) or 2 (Claude) to stop, with the reason on stderr.
set -uo pipefail

# Git tells hooks which repository and index to use through variables. A build
# or test that runs git itself must not inherit them.
MODE="${1:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAGED=""; STAGED_OK=1
# shellcheck source=lib/git-hooks.sh
source "$SCRIPT_DIR/lib/git-hooks.sh"
if [ "$MODE" = commit-msg ]; then check_message "${2:?usage: hook.sh commit-msg <file>}"; exit; fi
if [ "$MODE" = pre-commit ]; then check_staged || STAGED_OK=0; fi
if [ "$MODE" = commit ] || [ "$MODE" = pre-commit ]; then
  STAGED="$(git -c core.quotePath=false diff --cached --name-only --no-renames)" || exit 1
fi
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
cd "$ROOT" || exit 0
STATE=".llm/workflow-state.md"
TECH=".tech-decisions.yml"
# shellcheck source=lib/run.sh
source "$SCRIPT_DIR/lib/run.sh"
# shellcheck source=lib/state.sh
source "$SCRIPT_DIR/lib/state.sh"

field() { state_get_field "$STATE" "$1" | sed -E 's/[[:space:]]+$//'; }

# ---- frozen tests ------------------------------------------------------------
# Tests are the specification while code is written to satisfy them, so from the
# end of RED until AUDIT nobody changes them. The exception is a gate that is
# paused: a wrong test is then corrected on purpose.

frozen_phase() { case "$(field 'Current Phase')" in GREEN) echo GREEN ;; REFACTOR) echo REFACTOR ;; esac; }

# ---- checks ------------------------------------------------------------------

# run_check <fast|full>. A repository without a toolchain has nothing to run
# here; `workflow doctor` and CI report that, instead of every commit failing.
run_check() {
  local args=(check)
  if [ -z "$(repo_stacks "$ROOT" "$TECH")" ]; then
    echo "workflow: no toolchain set in $TECH, so no checks were run" >&2
    return 0
  fi
  [ "$1" = full ] || args+=(--fast)
  bash "$SCRIPT_DIR/workflow.sh" "${args[@]}" > /dev/null
}

# ---- hooks -------------------------------------------------------------------

# json_text <name>: the first string with that name, with \ turned into /.
# Inside another string its quotes would be escaped, so it can't match there.
json_text() {
  printf '%s' "$INPUT" | grep -oE "\"$1\"[[:space:]]*:[[:space:]]*\"([^\"\\\\]|\\\\.)*\"" | sed -n 1p \
    | sed -E 's/^"[^"]*"[[:space:]]*:[[:space:]]*"//; s/"$//; s#\\\\#/#g; s#\\/#/#g'
}

hook_edit() {
  local phase path
  phase="$(frozen_phase)"
  [ -n "$phase" ] || return 0
  INPUT="$(cat)"
  case "$(json_text tool_name)" in Write|Edit|MultiEdit|NotebookEdit) ;; *) return 0 ;; esac
  path="$(json_text file_path)"
  [ -n "$path" ] || path="$(json_text notebook_path)"
  [ -n "$path" ] || return 0
  # Paths are absolute. Windows may differ in the case of the drive letter.
  shopt -s nocasematch
  case "$path" in
    "$ROOT"/*) path="${path:$((${#ROOT} + 1))}" ;;
    /*|[a-z]:*) return 0 ;;  # outside this repository
  esac
  shopt -u nocasematch
  load_test_globs "$ROOT" "$TECH"
  is_test "$path" || return 0
  if [ "$(field Status)" = paused ] && [ "$(json_text agent_type)" = Tester ]; then return 0; fi
  echo "BLOCKED: $path is a test file and the pipeline is in $phase. Tests are frozen after RED. If a test is wrong, report it to the Conductor as a spec gap; do not edit it." >&2
  return 2
}

hook_agent_stop() {
  INPUT="$(cat)"
  # Ask once. An agent that can't fix it must be able to stop and say so.
  if grep -qE '"stop_hook_active"[[:space:]]*:[[:space:]]*true' <<< "$INPUT"; then return 0; fi
  [ -n "$(git status --porcelain)" ] || return 0  # committed work was checked by pre-commit
  run_check fast && return 0
  echo "The quick checks fail (logs in .llm/check). Fix them before you finish. If you can't, say so in your report." >&2
  return 2
}

hook_commit() {
  local phase path blocked=0
  phase="$(frozen_phase)"
  if [ -n "$phase" ] && [ "$(field Status)" != paused ] && [ ! -e "$(git rev-parse --git-path MERGE_HEAD)" ]; then
    load_test_globs "$ROOT" "$TECH"
    while IFS= read -r path; do
      if [ -n "$path" ] && is_test "$path"; then
        echo "BLOCKED: $path is a test file and the pipeline is in $phase" >&2
        blocked=1
      fi
    done <<< "$STAGED"
    if [ "$blocked" -eq 1 ]; then
      echo "Tests are frozen after RED. If a test is wrong, report it to the Conductor as a spec gap." >&2
      return 1
    fi
  fi
  run_check fast
}

hook_pre_commit() {
  echo "  • Running the workflow's quick checks..."
  hook_commit || STAGED_OK=0
  echo ""
  if [ "$STAGED_OK" -eq 1 ]; then echo "✅ Pre-commit checks passed"; return 0; fi
  echo "❌ Pre-commit checks failed"
  echo "   Fix the issues above or use --no-verify to bypass (not recommended)"
  echo "   CI will re-run these checks and enforce them."
  return 1
}

hook_push() {
  local ref sha head mode=full found=0 other=0
  head="$(git rev-parse HEAD 2>/dev/null)" || return 0
  while read -r ref sha _; do
    case "$ref" in refs/tags/*|"(delete)") continue ;; esac
    if [ "$sha" = "$head" ]; then found=1; else other=1; fi
  done
  [ "$other" -eq 0 ] || echo "workflow: only the checked-out commit is checked here; CI checks the rest" >&2
  [ "$found" -eq 1 ] || return 0
  # Halfway a task the tests fail on purpose.
  case "$(field 'Current Phase')" in RED|GREEN) mode=fast ;; esac
  [ -z "$(git status --porcelain)" ] || echo "workflow: checking the files as they are now, including uncommitted changes" >&2
  echo "workflow: running the $mode checks before the push" >&2
  run_check "$mode" && return 0
  echo ""
  echo "❌ Push stopped: the checks failed (logs in .llm/check)"
  echo "   CI runs the same checks, so it would fail there too."
  return 1
}

case "$MODE" in
  edit) hook_edit ;;
  agent-stop) hook_agent_stop ;;
  pre-commit) hook_pre_commit ;;
  commit) hook_commit ;;
  push) hook_push ;;
  *) echo "usage: hook.sh pre-commit|commit|commit-msg|push|edit|agent-stop" >&2; exit 1 ;;
esac
