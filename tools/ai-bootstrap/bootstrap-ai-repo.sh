#!/usr/bin/env bash
# Sets up a repository for the agent workflow, and keeps it up to date.
# Mirrors bootstrap-ai-repo.ps1. See README.md in this directory.
#
# Usage, from anywhere inside the repository to configure:
#   bootstrap-ai-repo.sh [init]                    add whatever is missing
#   bootstrap-ai-repo.sh update [--discard-local]  bring these scripts and hooks up to date
#   bootstrap-ai-repo.sh --force                   old name for update
set -euo pipefail

# Where the framework's files are copied FROM: this script's own checkout.
# Everything is written below $ROOT, which comes from git and the current
# directory, never from this script's location (see AGENTS.md).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FRAMEWORK_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
VERSION_FILE=".workflow-version"
# Written by older versions, which copied the whole engine into the repository.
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
# shim: runs the engine named in .workflow-version. Never edited in a project,
#       replaced by update.
# hooks: may be customised; update replaces one only while it is unchanged.
# The engine itself is downloaded, not copied: see docs/design/engine-distribution.md.

SHIM_FILES="tools/workflow/workflow.sh tools/workflow/workflow.ps1 tools/workflow/hook.sh"
HOOK_FILES=".githooks/pre-commit .githooks/commit-msg .githooks/pre-push"

source_of() {
  case "$1" in
    .githooks/*) printf '%s/templates/hooks/%s' "$SCRIPT_DIR" "$(basename "$1")" ;;
    tools/workflow/*) printf '%s/templates/shim/%s' "$SCRIPT_DIR" "$(basename "$1")" ;;
    *) printf '%s/%s' "$FRAMEWORK_ROOT" "$1" ;;
  esac
}

exists() { [ -e "$ROOT/$1" ] || [ -L "$ROOT/$1" ]; }

# A symlink planted in the framework's tree could copy any file this user can
# read into the repository, so none is ever followed.
check_sources() {
  local f src
  for f in shim hooks; do
    [ ! -L "$SCRIPT_DIR/templates/$f" ] || fail "refusing to follow symlink: $SCRIPT_DIR/templates/$f"
  done
  for f in $SHIM_FILES $HOOK_FILES; do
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
# Empty for a file the framework no longer has.
new_hash() { [ ! -f "$(source_of "$1")" ] || git -C "$ROOT" hash-object --stdin --path="$1" < "$(source_of "$1")"; }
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

# The newest release in this checkout. The repository starts on that one, so it
# must be a release that works with the scripts installed here.
RELEASE=""
find_release() {
  RELEASE="$(git -C "$FRAMEWORK_ROOT" describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null)" || RELEASE=""
  [[ "$RELEASE" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    && git -C "$FRAMEWORK_ROOT" cat-file -e "$RELEASE:tools/ai-bootstrap/templates/shim/workflow.sh" 2>/dev/null \
    || fail "this framework checkout has no release to use${RELEASE:+ ($RELEASE is too old)}; run in $FRAMEWORK_ROOT: git pull --tags"
}

write_version() {
  printf '%s\n' "$RELEASE" > "$ROOT/$VERSION_FILE"
  ok "$VERSION_FILE ($RELEASE)"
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
    note "kept     tools/workflow/; run update to bring it up to date"
  else
    for f in $SHIM_FILES; do
      if exists "$f"; then fail "$f already exists and is not the framework's; move it, then run init again"; fi
    done
    exists "$VERSION_FILE" || find_release
    add_hooks
    for f in $SHIM_FILES; do install_file "$f"; done
    ok "tools/workflow/ (runs the workflow engine)"
    if exists "$VERSION_FILE"; then note "kept     $VERSION_FILE"; else write_version; fi
  fi
  add_tech_decisions
  add_file AGENTS.md AGENTS.md
  add_file docs/adr/ADR_TEMPLATE.md ADR_TEMPLATE.md
  add_file .llm/tasks.md tasks.md
  add_file .claude/settings.json claude-settings.json
  note_claude_hooks
  run_doctor
  step "\`bash tools/workflow/workflow.sh doc files\` explains each file. Review them, then commit."
}

# ---- update ------------------------------------------------------------------

# The files of a copied engine that are still here. $LOCK lists what was
# installed; the rest is for repositories from before it existed.
copied_files() {
  {
    printf 'tools/workflow/%s\n' README.md checklists.md files.md migrate-assertions.sh migrate-assertions.ps1
    [ ! -f "$ROOT/$LOCK" ] || awk '{ sub(/\r$/, "") } $2 ~ /^tools\/workflow\/(lib\/)?[A-Za-z0-9_-][A-Za-z0-9._-]*$/ { print $2 }' "$ROOT/$LOCK"
    (cd "$ROOT" && for f in tools/workflow/lib/*; do echo "$f"; done)
  } | LC_ALL=C sort -u | while IFS= read -r f; do
    case " $SHIM_FILES " in *" $f "*) continue ;; esac
    if exists "$f"; then echo "$f"; fi
  done
}

# Refuses to go back to older scripts than the repository has.
check_checkout() {
  local used=""
  if exists "$VERSION_FILE"; then used="$(tr -d '\r' < "$ROOT/$VERSION_FILE" | sed -n 1p)"
  elif [ -f "$ROOT/$LOCK" ]; then used="$(awk '{ sub(/\r$/, "") } $1 == "framework" { print $2; exit }' "$ROOT/$LOCK")"; fi
  [[ "$used" =~ ^(v[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]{40})$ ]] || return 0
  if ! git -C "$FRAMEWORK_ROOT" cat-file -e "$used^{commit}" 2>/dev/null; then
    # An engine copied from a local commit can be unknown here; a release can't.
    case "$used" in v*) ;; *) return 0 ;; esac
  elif [ "$(git -C "$FRAMEWORK_ROOT" rev-parse "$used^{commit}")" = "$(git -C "$FRAMEWORK_ROOT" rev-parse HEAD)" ] \
    || ! git -C "$FRAMEWORK_ROOT" merge-base --is-ancestor HEAD "$used^{commit}"; then
    return 0
  fi
  fail "your framework checkout is older than the version this repository uses; run in $FRAMEWORK_ROOT: git pull --tags"
}

do_update() {
  local f changed="" key added=0 updated=0 removed=0 convert=0 copied=()
  exists tools/workflow/workflow.sh || exists tools/workflow/workflow.ps1 || fail "the workflow is not set up here; run init first"
  check_checkout
  # Files are removed below, so they must really be in this repository.
  for f in tools tools/workflow tools/workflow/lib workflow; do
    [ ! -L "$ROOT/$f" ] || fail "refusing to follow symlink: $f"
  done
  if ! exists "$VERSION_FILE" || exists "$LOCK"; then convert=1; fi
  exists "$VERSION_FILE" || find_release
  while IFS= read -r f; do [ -z "$f" ] || copied+=("$f"); done <<< "$(copied_files)"
  # Once converted, a file with one of those names is the repository's own.
  [ "$convert" -eq 1 ] || copied=()

  # Nothing is written until every file is known to be safe to replace or remove,
  # so a refused update never leaves a mix of versions behind.
  for f in $SHIM_FILES ${copied[@]+"${copied[@]}"}; do
    if exists "$f" && ! is_unchanged "$f"; then changed="$changed $f"; fi
  done
  if [ -n "$changed" ] && [ "$DISCARD_LOCAL" -eq 0 ]; then
    echo "These workflow files have local changes, so nothing was updated:" >&2
    for f in $changed; do echo "  $f" >&2; done
    echo "The originals are in $FRAMEWORK_ROOT, or in its git history" >&2
    echo "Move the changes into the framework, or drop them with: update --discard-local" >&2
    exit 1
  fi

  step "Updating $ROOT"
  if [ "$convert" -eq 1 ]; then
    note "The engine is no longer copied into the repository: $VERSION_FILE names the release to download."
    exists "$VERSION_FILE" || write_version
  fi
  for f in $SHIM_FILES $HOOK_FILES; do
    if ! exists "$f"; then
      # A hook is added only when it is new and the repository uses ours. The
      # list of what was installed tells a new one from one that was removed.
      case "$f" in .githooks/*)
        exists .githooks/pre-commit || continue
        if [ ! -f "$ROOT/$LOCK" ] || [ -n "$(lock_hash "$f")" ]; then continue; fi ;;
      esac
      install_file "$f"; ok "$f"; added=$((added + 1))
    elif [ "$(local_hash "$f")" = "$(new_hash "$f")" ]; then
      :
    elif is_unchanged "$f" || case "$f" in tools/workflow/*) true ;; *) false ;; esac; then
      install_file "$f"; note "updated  $f"; updated=$((updated + 1))
    else
      note "kept     $f (yours; it differs from the framework's)"
      note "         git diff --no-index $f $(source_of "$f")"
    fi
  done
  if [ "$convert" -eq 1 ]; then
    if ! exists workflow/pipelines.yml; then :
    elif is_unchanged workflow/pipelines.yml; then copied+=(workflow/pipelines.yml)
    else note "kept     workflow/pipelines.yml (yours; it is used instead of the engine's)"
    fi
    for f in ${copied[@]+"${copied[@]}"}; do rm -f "$ROOT/$f"; note "removed  $f"; removed=$((removed + 1)); done
    rm -f "$ROOT/$LOCK"
    rmdir "$ROOT/tools/workflow/lib" "$ROOT/workflow" 2>/dev/null || true
  fi
  note "$updated updated, $added added, $removed removed; your settings were not touched"
  note "This repository uses engine $(sed -n 1p "$ROOT/$VERSION_FILE"). To change that, edit $VERSION_FILE or let Renovate do it."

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
