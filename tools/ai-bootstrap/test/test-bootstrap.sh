#!/usr/bin/env bash
# End-to-end tests for bootstrap-ai-repo.sh, run against scratch repositories.
# Kept in step with test-bootstrap.ps1. Exit code: 0 if every scenario passes.
set -uo pipefail

SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "${SCRATCH:?}"' EXIT
export GIT_CONFIG_GLOBAL="$SCRATCH/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.email test@test.com
git config --global user.name test
git config --global init.defaultBranch main
git config --global core.autocrlf false

PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; echo "        expected [$2], got [$3]"; fi; }
has() { case "$2" in *"$3"*) check "$1" y y ;; *) check "$1" "text containing: $3" "$2" ;; esac; }

# A copy of the framework with its own history. v1.0.0 still copied the engine
# into repositories; v1.1.0 is the first release that is downloaded.
FW="$SCRATCH/frame work"
mkdir -p "$FW/tools/ai-bootstrap/templates/hooks" "$FW/tools/workflow/lib" "$FW/workflow"
save() { git -C "$1" add -A && git -C "$1" commit -qm "$2"; }
OLD_FILES="tools/workflow/README.md tools/workflow/lib/run.sh tools/workflow/lib/state.sh tools/workflow/migrate-assertions.ps1 tools/workflow/migrate-assertions.sh"
for f in $OLD_FILES tools/workflow/workflow.sh tools/workflow/workflow.ps1 tools/workflow/hook.sh workflow/pipelines.yml; do echo "# old $f" > "$FW/$f"; done
for f in pre-commit commit-msg; do echo "# old $f" > "$FW/tools/ai-bootstrap/templates/hooks/$f"; done
git init -q "$FW"; save "$FW" v1; git -C "$FW" tag v1.0.0; OLD_COMMIT="$(git -C "$FW" rev-parse HEAD)"
cp -r "$FW" "$SCRATCH/old framework"
rm -r "$FW/tools" "$FW/workflow"; mkdir -p "$FW/tools/ai-bootstrap" "$FW/tools/workflow" "$FW/workflow"
cp -r "$SOURCE_ROOT/tools/ai-bootstrap/bootstrap-ai-repo.sh" "$SOURCE_ROOT/tools/ai-bootstrap/templates" "$FW/tools/ai-bootstrap/"
cp -r "$SOURCE_ROOT"/tools/workflow/*.* "$SOURCE_ROOT/tools/workflow/lib" "$FW/tools/workflow/"
cp "$SOURCE_ROOT/workflow/pipelines.yml" "$FW/workflow/"
save "$FW" v2
unset WORKFLOW_ENGINE_DIR WORKFLOW_ENGINE_VERSION
export WORKFLOW_SOURCE="$FW" WORKFLOW_CACHE="$SCRATCH/cache"

new_repo() { REPO="$SCRATCH/$1"; git init -q "$REPO"; }
# A repository set up by v1.0.0.
old_repo() {
  local f src
  new_repo "$1"; mkdir -p "$REPO/tools/workflow/lib" "$REPO/workflow" "$REPO/.githooks" "$REPO/.claude"
  cp "$SOURCE_ROOT/tools/ai-bootstrap/templates/tech-decisions.yml" "$REPO/.tech-decisions.yml"
  cp "$SOURCE_ROOT/tools/ai-bootstrap/templates/claude-settings.json" "$REPO/.claude/settings.json"
  { echo "# comment"; echo "framework $OLD_COMMIT"; } > "$REPO/tools/workflow/framework.lock"
  for f in $OLD_FILES tools/workflow/workflow.sh tools/workflow/workflow.ps1 tools/workflow/hook.sh workflow/pipelines.yml .githooks/pre-commit .githooks/commit-msg; do
    case "$f" in .githooks/*) src="tools/ai-bootstrap/templates/hooks/${f##*/}" ;; *) src="$f" ;; esac
    cp "$SCRATCH/old framework/$src" "$REPO/$f"
    echo "$(git hash-object "$REPO/$f") $f" >> "$REPO/tools/workflow/framework.lock"
  done
  save "$REPO" setup
}
boot() { OUT=$(cd "$REPO" && bash "$FW/tools/ai-bootstrap/bootstrap-ai-repo.sh" "$@" 2>&1); CODE=$?; }
changes() { git -C "$REPO" status --porcelain; }
sorted() { LC_ALL=C sort | paste -sd' ' -; }

echo "init"
new_repo "new repo"
mkdir -p "$REPO/src/app"; touch "$REPO/src/app/App.slnx"
boot
has "01 needs a release that can be downloaded" "$OUT" "error: this framework checkout has no release to use (v1.0.0 is too old)"
check "02 and writes nothing without one" "?? src/" "$(changes)"
git -C "$FW" tag v1.1.0
OUT=$(cd "$REPO/src/app" && bash "$FW/tools/ai-bootstrap/bootstrap-ai-repo.sh" 2>&1); CODE=$?
check "03 works from a subfolder of a path with spaces" 0 "$CODE"
check "04 adds exactly the documented files" ".claude/settings.json .githooks/commit-msg .githooks/pre-commit .githooks/pre-push .llm/tasks.md .tech-decisions.yml .workflow-version AGENTS.md docs/adr/ADR_TEMPLATE.md tools/workflow/hook.sh tools/workflow/workflow.ps1 tools/workflow/workflow.sh" \
  "$(cd "$REPO" && git ls-files -co | grep -v '^src/' | sorted)"
check "05 starts on the newest release" v1.1.0 "$(cat "$REPO/.workflow-version")"
has "06 finds a toolchain below the root" "$(grep -A1 '^toolchains' "$REPO/.tech-decisions.yml")" "default: dotnet"
has "07 downloads the engine" "$OUT" "OK    engine: this repository uses v1.1.0"
has "08 and ends with what is left to do" "$OUT" "FAIL  ci: no CI configuration found"
check "09 turns its hooks on" .githooks "$(git -C "$REPO" config core.hooksPath)"
check "10 the installed script is executable" y "$([ -x "$REPO/tools/workflow/workflow.sh" ] && echo y)"
has "11 the starter task file is valid" "$(cd "$REPO" && bash tools/workflow/workflow.sh tasks next)" '"reason":"no-structured-tasks"'
git -C "$REPO" config core.hooksPath /dev/null; save "$REPO" setup; git -C "$REPO" config core.hooksPath .githooks
boot init
check "12 a second init changes nothing" "0 " "$CODE $(changes)"
INSTALLED="$REPO"

new_repo existing
echo mine > "$REPO/AGENTS.md"; echo "languages: [mine]" > "$REPO/.tech-decisions.yml"
mkdir -p "$REPO/.git/hooks"; echo x > "$REPO/.git/hooks/pre-push"
boot init
check "13 existing settings are kept" "mine languages: [mine]" "$(cat "$REPO/AGENTS.md") $(cat "$REPO/.tech-decisions.yml")"
check "14 existing git hooks stay in charge" "0 none" "$CODE $(git -C "$REPO" config core.hooksPath || echo none)$(ls -d "$REPO/.githooks" 2>/dev/null)"

new_repo husky
git -C "$REPO" config core.hooksPath .husky
mkdir -p "$REPO/tools/workflow"; echo mine > "$REPO/tools/workflow/hook.sh"
boot init
check "15 init refuses to overwrite a file that is not the framework's" "1 mine" "$CODE $(cat "$REPO/tools/workflow/hook.sh")"
check "16 and writes nothing else" "?? tools/" "$(changes)"
rm "$REPO/tools/workflow/hook.sh"
boot init
check "17 another hooks folder is kept" .husky "$(git -C "$REPO" config core.hooksPath)"

echo "update a repository with a copied engine"
old_repo clean; echo "# mine" > "$REPO/tools/workflow/notes.md"; save "$REPO" notes
sed -i.bak "s/\$/$(printf '\r')/" "$REPO/tools/workflow/README.md"; rm "$REPO/tools/workflow/README.md.bak"
git -C "$REPO" config core.autocrlf true
boot update
git -C "$REPO" config core.autocrlf false
check "18 leaves the scripts, the version, the hooks and other files" \
  "0 .claude/settings.json .githooks/commit-msg .githooks/pre-commit .githooks/pre-push .tech-decisions.yml .workflow-version tools/workflow/hook.sh tools/workflow/notes.md tools/workflow/workflow.ps1 tools/workflow/workflow.sh" \
  "$CODE $(cd "$REPO" && find . -name .git -prune -o -type f -print | sed 's#^\./##' | grep -v '^\.llm/' | sorted)"
check "19 no empty folders stay behind" "" "$(cd "$REPO" && find tools workflow -type d -empty 2>/dev/null; ls -d "$REPO/workflow" 2>/dev/null)"
has "20 the engine works" "$OUT" "OK    engine: this repository uses v1.1.0"
save "$REPO" converted; boot update
check "21 a second update changes nothing" "0 " "$CODE $(changes)"

old_repo unlocked; rm "$REPO/tools/workflow/framework.lock"; save "$REPO" unlocked
boot update
check "22 a repository from before framework.lock is recognised" "0 " "$CODE $(ls "$REPO/tools/workflow/lib" 2>/dev/null)"

old_repo edited
echo "# local" >> "$REPO/tools/workflow/lib/run.sh"; save "$REPO" local
boot update
check "23 a changed engine file stops the update before anything is written" "1 " "$CODE $(changes)"
has "24 and is named" "$OUT" "tools/workflow/lib/run.sh"
boot update --discard-local
check "25 --discard-local removes it" "0 " "$CODE $(ls "$REPO/tools/workflow/lib" 2>/dev/null)"

old_repo custom
echo "# local" >> "$REPO/workflow/pipelines.yml"; echo "# local" >> "$REPO/.githooks/pre-commit"
sed -i.bak '/^run:/,/^$/d' "$REPO/.tech-decisions.yml"; rm "$REPO/.tech-decisions.yml.bak"
echo '{}' > "$REPO/.claude/settings.json"
save "$REPO" local
mine() { cat "$REPO/workflow/pipelines.yml" "$REPO/.tech-decisions.yml" "$REPO/.githooks/pre-commit" "$REPO/.claude/settings.json"; }
before=$(mine)
boot --force
check "26 customised files are kept, also with the old --force" "$before" "$(mine)"
has "27 and named" "$OUT" "kept     workflow/pipelines.yml (yours; it is used instead of the engine's)"
has "28 so is a hook" "$OUT" "kept     .githooks/pre-commit (yours; it differs from the framework's)"
has "29 a settings block the engine needs is reported" "$OUT" "missing  run: in .tech-decisions.yml"
has "30 missing Claude Code hooks are reported, not added" "$OUT" "missing  the workflow's hooks in .claude/settings.json"

old_repo nohooks; rm -r "$REPO/.githooks"; save "$REPO" local
boot update
check "31 removed hooks are not put back" "" "$(ls -d "$REPO/.githooks" 2>/dev/null)"

old_repo linkedlib; rm -r "$REPO/tools/workflow/lib"; ln -s "$SCRATCH/old framework/tools/workflow/lib" "$REPO/tools/workflow/lib"
boot update
has "32 nothing is removed through a symlink" "$CODE $OUT $(ls "$SCRATCH/old framework/tools/workflow/lib")" "1 error: refusing to follow symlink: tools/workflow/lib run.sh"

echo "update a repository that downloads the engine"
REPO="$INSTALLED"
rm "$REPO/.githooks/pre-push"; git -C "$REPO" config core.hooksPath /dev/null; save "$REPO" "without pre-push"
echo "# v3" >> "$FW/tools/ai-bootstrap/templates/shim/workflow.sh"; echo "# v3" >> "$FW/tools/ai-bootstrap/templates/hooks/pre-commit"
save "$FW" v3; git -C "$FW" tag v1.2.0
boot update
check "33 scripts and hooks are updated, the version and a removed hook are not" "0  M .githooks/pre-commit| M tools/workflow/workflow.sh" "$CODE $(changes | paste -sd'|' -)"
has "34 doctor sees scripts that don't belong to the engine" "$OUT" "WARN  engine: tools/workflow/workflow.sh differs"
echo v1.2.0 > "$REPO/.workflow-version"; save "$REPO" v1.2.0
git -C "$FW" checkout -q v1.1.0; boot update
check "35 an older framework checkout is refused" "1 " "$CODE $(changes)"
has "36 and says why" "$OUT" "older than the version this repository uses"
git -C "$FW" checkout -q main
echo "# local" >> "$REPO/tools/workflow/hook.sh"; boot update
has "37 a changed script stops the update" "$CODE $OUT" "1 These workflow files have local changes"

echo "safety"
REPO="$SCRATCH"; boot init
has "38 refuses outside a git repository" "$CODE $OUT" "1 error: not in a git repository"
REPO="$FW"; boot init
has "39 refuses to run on the framework itself" "$CODE $OUT" "1 error: this is the framework's own repository"
new_repo linked
echo secret > "$SCRATCH/secret"; rm "$FW/tools/ai-bootstrap/templates/shim/hook.sh"; ln -s "$SCRATCH/secret" "$FW/tools/ai-bootstrap/templates/shim/hook.sh"
boot init
has "40 never follows a symlink in the framework" "$CODE $OUT" "1 error: refusing to follow symlink"
check "41 and writes nothing" "" "$(changes)"

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
