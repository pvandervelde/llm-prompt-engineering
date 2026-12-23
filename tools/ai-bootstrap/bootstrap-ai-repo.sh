#!/usr/bin/env bash
# Sets up a repository for the agent workflow, and keeps it up to date.
# Mirrors bootstrap-ai-repo.ps1. See README.md in this directory.
#
# Usage, from anywhere inside the repository to configure:
#   bootstrap-ai-repo.sh [init]                    add whatever is missing
#   bootstrap-ai-repo.sh update [--discard-local]  bring framework files up to date
#   bootstrap-ai-repo.sh --force                   old name for update
set -euo pipefail

# Where the framework's files are copied FROM: this script's own checkout.
# Everything is written below $ROOT, which comes from git and the current
# directory, never from this script's location (see AGENTS.md).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FRAMEWORK_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
LOCK="tools/workflow/framework.lock"

step() { printf '\n%s\n' "$1"; }
ok()   { printf '  added    %s\n' "$1"; }
note() { printf '  %s\n' "$1"; }
fail() { printf 'error: %s\n' "$1" >&2; exit 1; }

COMMAND="init"; DISCARD_LOCAL=0
case "${1:-}" in
  ""|init) ;;
  update) COMMAND="update" ;;
  --force) COMMAND="update"; echo "--force no longer overwrites your settings; running update instead." ;;
  *) fail "usage: bootstrap-ai-repo.sh [init | update [--discard-local]]" ;;
esac
[ $# -eq 0 ] || shift
if [ "$COMMAND" = "update" ] && [ "${1:-}" = "--discard-local" ]; then DISCARD_LOCAL=1; shift; fi
[ $# -eq 0 ] || fail "unknown argument: $1"

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || fail "not in a git repository; run git init first"
ROOT="$(cd "$ROOT" && pwd -P)"
[ "$ROOT" != "$FRAMEWORK_ROOT" ] || fail "this is the framework's own repository; run it from the repository you want to set up"

# ---- managed files -----------------------------------------------------------
# engine: never edited in a project, replaced by update.
# shared: may be customised; update replaces it only while it is unchanged.

engine_files() {
  local f
  printf '%s\n' tools/workflow/workflow.sh tools/workflow/workflow.ps1 tools/workflow/hook.sh \
    tools/workflow/migrate-assertions.sh tools/workflow/migrate-assertions.ps1 \
    tools/workflow/README.md tools/workflow/checklists.md tools/workflow/files.md
  for f in "$FRAMEWORK_ROOT"/tools/workflow/lib/*; do printf 'tools/workflow/lib/%s\n' "$(basename "$f")"; done | LC_ALL=C sort
}

HOOK_FILES=".githooks/pre-commit .githooks/commit-msg .githooks/pre-push"

source_of() {
  case "$1" in
    .githooks/*) printf '%s/templates/hooks/%s' "$SCRIPT_DIR" "$(basename "$1")" ;;
    *) printf '%s/%s' "$FRAMEWORK_ROOT" "$1" ;;
  esac
}

exists() { [ -e "$ROOT/$1" ] || [ -L "$ROOT/$1" ]; }

# A symlink planted in the framework's tree could copy any file this user can
# read into the repository, so none is ever followed.
check_sources() {
  local f src
  [ ! -L "$FRAMEWORK_ROOT/tools/workflow/lib" ] || fail "refusing to follow symlink: tools/workflow/lib"
  for f in $(engine_files) workflow/pipelines.yml $HOOK_FILES; do
    src="$(source_of "$f")"
    [ ! -L "$src" ] || fail "refusing to follow symlink: $src"
    [ -f "$src" ] || fail "the framework checkout is incomplete: $src is missing"
  done
}

install_file() {
  mkdir -p "$(dirname "$ROOT/$1")"
  cp "$(source_of "$1")" "$ROOT/$1"
  case "$1" in *.sh|.githooks/*) chmod +x "$ROOT/$1" ;; esac
}

# add_file <path> <template>: creates one project-owned file.
add_file() {
  if exists "$1"; then note "kept     $1"; return 0; fi
  mkdir -p "$(dirname "$ROOT/$1")"
  cp "$SCRIPT_DIR/templates/$2" "$ROOT/$1"
  ok "$1"
}

# Hashes go through git so a CRLF checkout compares equal to an LF one.
new_hash() { git -C "$ROOT" hash-object --stdin --path="$1" < "$(source_of "$1")"; }
local_hash() { git -C "$ROOT" hash-object -- "$1"; }
lock_hash() { [ ! -f "$ROOT/$LOCK" ] || awk -v p="$1" '{ sub(/\r$/, "") } $2 == p { print $1; exit }' "$ROOT/$LOCK"; }

# True when the file is exactly as some version of the framework shipped it.
# Repositories set up before framework.lock existed are recognised by looking
# for the content in the framework's own history.
is_unchanged() {
  local have
  have="$(local_hash "$1")"
  [ "$have" = "$(new_hash "$1")" ] || [ "$have" = "$(lock_hash "$1")" ] \
    || git -C "$FRAMEWORK_ROOT" cat-file -e "$have" 2>/dev/null
}

write_lock() {
  local commit f removed=""
  # A hook that was installed and then removed stays listed, so that update can
  # tell it from a new one and doesn't bring it back.
  for f in $HOOK_FILES; do if ! exists "$f" && [ -n "$(lock_hash "$f")" ]; then removed="$removed $f"; fi; done
  commit="$(git -C "$FRAMEWORK_ROOT" rev-parse HEAD 2>/dev/null)" || commit="unknown"
  {
    echo "# Written by bootstrap-ai-repo. Commit it, don't edit it: \`workflow doctor\` compares files with it."
    echo "framework $commit"
    for f in $(engine_files) workflow/pipelines.yml $HOOK_FILES; do
      if exists "$f" || [[ " $removed " == *" $f "* ]]; then echo "$(new_hash "$f") $f"; fi
    done
  } > "$ROOT/$LOCK.tmp"
  mv "$ROOT/$LOCK.tmp" "$ROOT/$LOCK"
}

# Claude Code reads its hooks from a settings file that belongs to the project,
# so an existing one is only reported on, never changed.
note_claude_hooks() {
  if ! exists .claude/settings.json || ! grep -q 'tools/workflow/hook\.sh' "$ROOT/.claude/settings.json"; then
    note "missing  the workflow's hooks in .claude/settings.json (Claude Code only); copy them from $SCRIPT_DIR/templates/claude-settings.json"
  fi
}

run_doctor() {
  step "What is left to do (workflow doctor):"
  (cd "$ROOT" && bash tools/workflow/workflow.sh doctor > /dev/null) || true
}

# ---- init --------------------------------------------------------------------

# True when a file with one of these names is anywhere in the repository.
has_file() {
  local name specs=()
  for name in "$@"; do specs+=(":(glob)**/$name"); done
  [ -n "$(git -C "$ROOT" ls-files -co --exclude-standard -- "${specs[@]}" | sed -n 1p)" ]
}

add_tech_decisions() {
  local languages="" toolchain="null" file="$ROOT/.tech-decisions.yml"
  if exists .tech-decisions.yml; then note "kept     .tech-decisions.yml"; return 0; fi
  if has_file 'go.mod'; then languages="go"; fi
  if has_file 'pyproject.toml' 'setup.py' 'requirements.txt'; then languages="python${languages:+, $languages}"; fi
  if has_file 'package.json'; then
    toolchain="typescript"
    if has_file 'tsconfig.json'; then languages="typescript${languages:+, $languages}"
    else languages="javascript${languages:+, $languages}"; fi
  fi
  if has_file '*.csproj' '*.sln' '*.slnx'; then toolchain="dotnet"; languages="csharp${languages:+, $languages}"; fi
  if has_file 'Cargo.toml'; then toolchain="rust"; languages="rust${languages:+, $languages}"; fi
  sed -e "s/^languages: \[\]$/languages: [$languages]/" -e "s/^  default: null$/  default: $toolchain/" \
    "$SCRIPT_DIR/templates/tech-decisions.yml" > "$file"
  ok ".tech-decisions.yml (languages: ${languages:-none found}; toolchain: $toolchain)"
}

add_hooks() {
  local current hooks_dir f
  current="$(git -C "$ROOT" config --get core.hooksPath || true)"
  if [ -z "$current" ]; then
    hooks_dir="$(git -C "$ROOT" rev-parse --git-common-dir)"
    case "$hooks_dir" in /*) ;; *) hooks_dir="$ROOT/$hooks_dir" ;; esac
    for f in "$hooks_dir"/hooks/*; do
      case "$f" in *.sample) ;; *) [ ! -e "$f" ] || current="$hooks_dir/hooks" ;; esac
    done
  fi
  if [ -n "$current" ] && [ "$current" != ".githooks" ]; then
    note "kept     your git hooks in $current"
    note "         to run the workflow's checks there, call in pre-commit: bash tools/workflow/hook.sh commit"
    note "         and in pre-push: bash tools/workflow/hook.sh push"
    return 0
  fi
  for f in $HOOK_FILES; do
    if exists "$f"; then note "kept     $f"; else install_file "$f"; ok "$f"; fi
  done
  git -C "$ROOT" config core.hooksPath .githooks
  note "set      core.hooksPath to .githooks (local to this clone)"
}

do_init() {
  local f
  step "Setting up $ROOT"
  if exists tools/workflow/workflow.sh || exists tools/workflow/workflow.ps1; then
    note "kept     the workflow engine; run update to bring it up to date"
  else
    for f in $(engine_files); do
      if exists "$f"; then fail "$f already exists and is not the framework's; move it, then run init again"; fi
    done
    add_hooks
    for f in $(engine_files); do install_file "$f"; done
    ok "tools/workflow/ (the workflow engine)"
    if exists workflow/pipelines.yml; then note "kept     workflow/pipelines.yml"
    else install_file workflow/pipelines.yml; ok "workflow/pipelines.yml"; fi
    write_lock
    ok "$LOCK"
  fi
  add_tech_decisions
  add_file AGENTS.md AGENTS.md
  add_file docs/adr/ADR_TEMPLATE.md ADR_TEMPLATE.md
  add_file .llm/tasks.md tasks.md
  add_file .claude/settings.json claude-settings.json
  note_claude_hooks
  run_doctor
  step "tools/workflow/files.md explains each file. Review them, then commit."
}

# ---- update ------------------------------------------------------------------

do_update() {
  local f changed="" locked key added=0 updated=0
  exists tools/workflow/workflow.sh || exists tools/workflow/workflow.ps1 || fail "the workflow is not set up here; run init first"

  locked=""
  [ ! -f "$ROOT/$LOCK" ] || locked="$(awk '{ sub(/\r$/, "") } $1 == "framework" { print $2; exit }' "$ROOT/$LOCK")"
  if [ -n "$locked" ] && [ "$locked" != "$(git -C "$FRAMEWORK_ROOT" rev-parse HEAD 2>/dev/null)" ] \
    && git -C "$FRAMEWORK_ROOT" merge-base --is-ancestor HEAD "$locked" 2>/dev/null; then
    fail "your framework checkout is older than the version this repository uses; pull it first"
  fi

  # Nothing is written until every engine file is known to be safe to replace,
  # so a refused update never leaves a mix of versions behind.
  for f in $(engine_files); do
    if exists "$f" && ! is_unchanged "$f"; then changed="$changed $f"; fi
  done
  if [ -n "$changed" ] && [ "$DISCARD_LOCAL" -eq 0 ]; then
    echo "These engine files have local changes, so nothing was updated:" >&2
    for f in $changed; do echo "  $f" >&2; done
    echo "See the differences with: git diff --no-index <file> $FRAMEWORK_ROOT/<file>" >&2
    echo "Move the changes into the framework, or drop them with: update --discard-local" >&2
    exit 1
  fi

  step "Updating $ROOT"
  for f in $(engine_files) workflow/pipelines.yml $HOOK_FILES; do
    if ! exists "$f"; then
      # A hook is added only when it is new and the repository uses ours.
      case "$f" in .githooks/*) if ! exists .githooks/pre-commit || [ -n "$(lock_hash "$f")" ]; then continue; fi ;; esac
      install_file "$f"; ok "$f"; added=$((added + 1))
    elif [ "$(local_hash "$f")" = "$(new_hash "$f")" ]; then
      :
    elif is_unchanged "$f" || case "$f" in tools/workflow/*) true ;; *) false ;; esac; then
      install_file "$f"; note "updated  $f"; updated=$((updated + 1))
    elif [ "$(lock_hash "$f")" = "$(new_hash "$f")" ]; then
      note "kept     $f (yours; the framework's version has not changed)"
    else
      note "kept     $f (yours, but the framework's version changed; merge what you need)"
      note "         git diff --no-index $f $(source_of "$f")"
    fi
  done
  write_lock
  note "$updated updated, $added added; your settings were not touched"

  if exists .tech-decisions.yml; then
    for key in toolchains checks run mutation_targets criticality classify risk_paths; do
      grep -q "^$key:" "$ROOT/.tech-decisions.yml" \
        || note "missing  $key: in .tech-decisions.yml; copy it from $SCRIPT_DIR/templates/tech-decisions.yml"
    done
  fi
  note_claude_hooks
  run_doctor
}

check_sources
"do_$COMMAND"
