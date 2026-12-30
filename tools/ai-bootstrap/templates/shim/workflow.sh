#!/usr/bin/env bash
# Runs the version of the workflow engine named in .workflow-version, and
# downloads it once per machine. Installed by bootstrap-ai-repo, so don't edit it
# here. Mirrors workflow.ps1. For what the engine does: workflow.sh doc readme
#
#   .workflow-version    a release (v1.2.3) or a full commit id, on one line
#   WORKFLOW_ENGINE_DIR  run the engine in this framework checkout instead
#   WORKFLOW_SOURCE      download from this git URL instead
#   WORKFLOW_CACHE       keep downloaded engines in this folder instead
set -euo pipefail

DEFAULT_SOURCE="https://github.com/pvandervelde/llm-prompt-engineering"
COMMAND="${1:-}"

# Errors look like the engine's own: JSON on stdout. A hook has no use for that.
die() {
  echo "workflow: $1" >&2
  [ "$COMMAND" = hook ] || printf '{"error":"%s"}\n' "$(printf '%s' "$1" | sed -E 's/\\/\\\\/g; s/"/\\"/g')"
  exit 1
}

run_engine() {
  local entry="$1/tools/workflow/workflow.sh"
  shift
  [ -f "$entry" ] || die "there is no workflow engine in ${entry%/tools/workflow/workflow.sh}"
  exec bash "$entry" "$@"
}

cache_dir() {
  local base
  if [ -n "${WORKFLOW_CACHE:-}" ]; then printf '%s' "$WORKFLOW_CACHE"; return; fi
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) if [ -n "${LOCALAPPDATA:-}" ]; then base="$(cygpath -u "$LOCALAPPDATA")"; fi ;;
  esac
  printf '%s/agent-workflow' "${base:-${XDG_CACHE_HOME:-${HOME:?}/.cache}}"
}

# fetch <source> <version> <target folder>. In a subshell: a git hook runs with
# variables that point git at the target repository, and only the engine needs
# those. The folder is renamed into place when complete, so that parallel runs
# never see half an engine.
fetch() (
  # shellcheck disable=SC2046
  unset $(git rev-parse --local-env-vars)
  export GIT_TERMINAL_PROMPT=0
  case "$2" in v*) ref="refs/tags/$2" ;; *) ref="$2" ;; esac
  mkdir -p "$(dirname "$3")" || exit 1
  tmp="$(mktemp -d "$(dirname "$3")/.new.XXXXXX")" || exit 1
  trap 'rm -rf "${tmp:?}"' EXIT
  git init -q --template= "$tmp" || exit 1
  git -C "$tmp" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 fetch -q --depth 1 -- "$1" "$ref" || exit 1
  git -C "$tmp" -c core.hooksPath=/dev/null -c core.autocrlf=false -c advice.detachedHead=false checkout -q FETCH_HEAD || exit 1
  git -C "$tmp" rev-parse HEAD > "$tmp/.engine-commit" || exit 1
  rm -rf "${tmp:?}/.git"
  # If another run got there first, mv puts this copy inside its folder instead.
  if [ ! -d "$3" ]; then mv "$tmp" "$3" 2>/dev/null || true; fi
  rm -rf "${3:?}/$(basename "$tmp")"
  [ -f "$3/.engine-commit" ]
)

if [ -n "${WORKFLOW_ENGINE_DIR:-}" ]; then
  export WORKFLOW_ENGINE_VERSION="$WORKFLOW_ENGINE_DIR"
  run_engine "$WORKFLOW_ENGINE_DIR" "$@"
fi

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
[ -f "$ROOT/.workflow-version" ] || die ".workflow-version is missing; it names the engine release to run, such as v1.2.3"
VERSION="$(tr -d '\r' < "$ROOT/.workflow-version" | sed -E 's/[[:space:]]+$//')"
[[ "$VERSION" =~ ^(v[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]{40})$ ]] \
  || die ".workflow-version must hold one release, such as v1.2.3, or one full commit id"

SOURCE="${WORKFLOW_SOURCE:-$DEFAULT_SOURCE}"
ENGINES="$(cache_dir)/engines"
# Another source can have a different release with the same name.
[ "$SOURCE" = "$DEFAULT_SOURCE" ] || ENGINES="$ENGINES/$(printf '%s' "$SOURCE" | git hash-object --stdin)"
ENGINE="$ENGINES/$VERSION"

if [ ! -f "$ENGINE/.engine-commit" ]; then
  echo "workflow: downloading engine $VERSION" >&2
  fetch "$SOURCE" "$VERSION" "$ENGINE" >&2 || die "could not get engine $VERSION from $SOURCE"
fi
WORKFLOW_ENGINE_VERSION="$VERSION ($(cut -c1-12 "$ENGINE/.engine-commit"))"
export WORKFLOW_ENGINE_VERSION
run_engine "$ENGINE" "$@"
