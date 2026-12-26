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

# A copy of the framework with its own history, so versions can move forward.
FW="$SCRATCH/frame work"
mkdir -p "$FW/tools/ai-bootstrap" "$FW/tools/workflow" "$FW/workflow"
cp -r "$SOURCE_ROOT/tools/ai-bootstrap/bootstrap-ai-repo.sh" "$SOURCE_ROOT/tools/ai-bootstrap/templates" "$FW/tools/ai-bootstrap/"
cp -r "$SOURCE_ROOT"/tools/workflow/*.* "$SOURCE_ROOT/tools/workflow/lib" "$FW/tools/workflow/"
cp "$SOURCE_ROOT/workflow/pipelines.yml" "$FW/workflow/"
save() { git -C "$1" add -A && git -C "$1" commit -qm "$2"; }
git init -q "$FW"; save "$FW" v1

new_repo() { REPO="$SCRATCH/$1"; git init -q "$REPO"; }
boot() { OUT=$(cd "$REPO" && bash "$FW/tools/ai-bootstrap/bootstrap-ai-repo.sh" "$@" 2>&1); CODE=$?; }
changes() { git -C "$REPO" status --porcelain; }

echo "init"
new_repo "new repo"
mkdir -p "$REPO/src/app"; touch "$REPO/src/app/App.slnx"
OUT=$(cd "$REPO/src/app" && bash "$FW/tools/ai-bootstrap/bootstrap-ai-repo.sh" 2>&1); CODE=$?
check "01 works from a subfolder of a path with spaces" 0 "$CODE"
check "02 adds exactly the documented files" ".claude/settings.json .githooks/commit-msg .githooks/pre-commit .githooks/pre-push .llm/tasks.md .tech-decisions.yml AGENTS.md docs/adr/ADR_TEMPLATE.md tools/workflow/framework.lock workflow/pipelines.yml" \
  "$(cd "$REPO" && git ls-files -co | grep -v '^src/' | grep -vxF "$(cd "$FW" && git ls-files tools/workflow)" | LC_ALL=C sort | paste -sd' ' -)"
has "03 finds a toolchain below the root" "$(grep -A1 '^toolchains' "$REPO/.tech-decisions.yml")" "default: dotnet"
has "04 ends with what is left to do" "$OUT" "FAIL  ci: no CI configuration found"
check "05 turns its hooks on" .githooks "$(git -C "$REPO" config core.hooksPath)"
check "06 the installed engine is executable" y "$([ -x "$REPO/tools/workflow/workflow.sh" ] && echo y)"
has "07 the starter task file is valid" "$(cd "$REPO" && bash tools/workflow/workflow.sh tasks next)" '"reason":"no-structured-tasks"'
git -C "$REPO" config core.hooksPath /dev/null; save "$REPO" setup; git -C "$REPO" config core.hooksPath .githooks
boot init
check "08 a second init changes nothing" "0 " "$CODE $(changes)"

new_repo existing
echo mine > "$REPO/AGENTS.md"; echo "languages: [mine]" > "$REPO/.tech-decisions.yml"
mkdir -p "$REPO/.git/hooks"; echo x > "$REPO/.git/hooks/pre-push"
boot init
check "09 existing settings are kept" "mine languages: [mine]" "$(cat "$REPO/AGENTS.md") $(cat "$REPO/.tech-decisions.yml")"
check "10 existing git hooks stay in charge" "0 none" "$CODE $(git -C "$REPO" config core.hooksPath || echo none)$(ls -d "$REPO/.githooks" 2>/dev/null)"

new_repo husky
git -C "$REPO" config core.hooksPath .husky
mkdir -p "$REPO/tools/workflow"; echo mine > "$REPO/tools/workflow/README.md"
boot init
check "11 init refuses to overwrite a file that is not the framework's" "1 mine" "$CODE $(cat "$REPO/tools/workflow/README.md")"
check "12 and writes nothing else" "?? tools/" "$(changes)"
rm "$REPO/tools/workflow/README.md"
boot init
check "13 another hooks folder is kept" .husky "$(git -C "$REPO" config core.hooksPath)"

echo "update"
new_repo old
boot init
git -C "$REPO" config core.hooksPath /dev/null; save "$REPO" setup
OLD="$REPO"
cp -r "$OLD" "$SCRATCH/unlocked"; cp -r "$OLD" "$SCRATCH/edited"; cp -r "$OLD" "$SCRATCH/custom"
V1=$(git -C "$FW" rev-parse HEAD)
echo "# v2" >> "$FW/tools/workflow/workflow.sh"; echo "# v2" >> "$FW/workflow/pipelines.yml"; echo "# v2" >> "$FW/tools/ai-bootstrap/templates/hooks/pre-commit"
echo "# new" > "$FW/tools/workflow/lib/new.sh"
save "$FW" v2
boot update
check "14 unchanged files are updated, new ones added, nothing else touched" \
  "0  M .githooks/pre-commit| M tools/workflow/framework.lock| M tools/workflow/workflow.sh| M workflow/pipelines.yml|?? tools/workflow/lib/new.sh" "$CODE $(changes | paste -sd'|' -)"

REPO="$SCRATCH/unlocked"; rm "$REPO/tools/workflow/framework.lock"
boot update
has "15 a repository from before framework.lock is recognised" "$OUT" "updated  tools/workflow/workflow.sh"

REPO="$SCRATCH/edited"
echo "# local" >> "$REPO/tools/workflow/lib/run.sh"; save "$REPO" local
boot update
check "16 a changed engine file stops the update before anything is written" "1 " "$CODE $(changes)"
has "17 and is named" "$OUT" "tools/workflow/lib/run.sh"
boot update --discard-local
check "18 --discard-local replaces it" "0 0" "$CODE $(grep -c '^# local' "$REPO/tools/workflow/lib/run.sh")"

REPO="$SCRATCH/custom"
echo "# local" >> "$REPO/workflow/pipelines.yml"
sed -i.bak '/^run:/,/^$/d' "$REPO/.tech-decisions.yml"; rm "$REPO/.tech-decisions.yml.bak"
rm -r "$REPO/.githooks"
save "$REPO" local; before=$(cat "$REPO/workflow/pipelines.yml" "$REPO/.tech-decisions.yml")
boot --force
check "19 customised files are kept, also with the old --force" "$before" "$(cat "$REPO/workflow/pipelines.yml" "$REPO/.tech-decisions.yml")"
has "20 a framework change to a customised file is reported" "$OUT" "workflow/pipelines.yml (yours, but the framework's version changed"
has "21 a settings block the engine needs is reported" "$OUT" "missing  run: in .tech-decisions.yml"
check "22 removed hooks are not put back" "" "$(ls -d "$REPO/.githooks" 2>/dev/null)"
boot update
has "23 the same change is reported only once" "$OUT" "the framework's version has not changed"

REPO="$OLD"; save "$REPO" v2
sed -i.bak "s/\$/$(printf '\r')/" "$REPO/tools/workflow/workflow.ps1"; rm "$REPO/tools/workflow/workflow.ps1.bak"
git -C "$REPO" config core.autocrlf true
boot update
check "24 Windows line endings are not a local change" 0 "$CODE"
git -C "$REPO" config core.autocrlf false; git -C "$REPO" checkout -q -- .
git -C "$FW" checkout -q "$V1"
boot update
check "25 an older framework checkout is refused" "1 " "$CODE $(changes)"
has "26 and says why" "$OUT" "older than the version this repository uses"
git -C "$FW" checkout -q main

# The version before pre-push existed: its files and its lock lack that hook.
new_repo hooks; boot init
rm "$REPO/.githooks/pre-push"; sed -i.bak '/pre-push/d' "$REPO/tools/workflow/framework.lock"; rm "$REPO/tools/workflow/framework.lock.bak"
echo '{}' > "$REPO/.claude/settings.json"
boot update
check "27 a hook that is new in the framework is added" y "$([ -x "$REPO/.githooks/pre-push" ] && echo y)"
has "28 missing Claude Code hooks are reported, not added" "$OUT $(cat "$REPO/.claude/settings.json")" "missing  the workflow's hooks in .claude/settings.json"
rm "$REPO/.githooks/pre-push"
boot update; boot update
check "29 a hook that was removed is not put back" "" "$(ls "$REPO/.githooks/pre-push" 2>/dev/null)"

echo "safety"
REPO="$SCRATCH"; boot init
has "30 refuses outside a git repository" "$CODE $OUT" "1 error: not in a git repository"
REPO="$FW"; boot init
has "31 refuses to run on the framework itself" "$CODE $OUT" "1 error: this is the framework's own repository"
new_repo linked
echo secret > "$SCRATCH/secret"; ln -s "$SCRATCH/secret" "$FW/tools/workflow/lib/link.sh"
boot init
has "32 never follows a symlink in the framework" "$CODE $OUT" "1 error: refusing to follow symlink"
check "33 and writes nothing" "" "$(changes)"

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
