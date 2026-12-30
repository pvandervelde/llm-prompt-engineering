#!/usr/bin/env bash
# End-to-end tests for hook.sh and the git hooks that call it, run against
# scratch repositories. Also runs on Windows, in Git Bash. Dev-only.
set -uo pipefail

SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCRATCH="$(mktemp -d)"
trap 'cd /; rm -rf "${SCRATCH:?}"' EXIT
export GIT_CONFIG_GLOBAL="$SCRATCH/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.email test@test.com
git config --global user.name test
git config --global init.defaultBranch main
git config --global core.autocrlf false

PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; echo "        expected [$2], got [$3]"; fi; }
has() { case "$2" in *"$3"*) check "$1" y y ;; *) check "$1" "text containing: $3" "$2" ;; esac; }

# The folder is called "test", so a guard that looks at the whole path instead
# of the part inside the repository would freeze every file in it.
mkdir -p "$SCRATCH/test/my repo"
REPO="$(cd "$SCRATCH/test/my repo" && git init -q . && git rev-parse --show-toplevel)"
cd "$REPO" || exit 1
mkdir -p tools/workflow .githooks .llm src
cp "$SOURCE_ROOT"/tools/ai-bootstrap/templates/shim/* tools/workflow/
export WORKFLOW_ENGINE_DIR="$SOURCE_ROOT"
cp "$SOURCE_ROOT"/tools/ai-bootstrap/templates/hooks/* .githooks/
chmod +x .githooks/*
printf '.llm/\n' > .gitignore
config() {
  cat > .tech-decisions.yml <<TD
toolchains:
  default: ${1}
  fake:
    build: "test -z \"\${GIT_INDEX_FILE:-}\" && test ! -e broken"
    test: "test ! -e failing"
    test_paths: ["**/*.Specs/", "src/**/checks.rs"]
checks:
  fast: [build]
  full: [build, test]
TD
}
config fake
git add -A; git commit -qm "Set up the repository"
git config core.hooksPath .githooks

phase() { printf '# State\n\n**Task:** t1\n**Current Phase:** %s\n**Status:** %s\n' "$1" "${2:-in-progress}" > .llm/workflow-state.md; }
# edit <tool> <path> [agent] [field name]: exit code of the Claude edit hook.
edit() {
  ERR=$(printf '{"hook_event_name":"PreToolUse","agent_type":"%s","tool_name":"%s","tool_input":{"%s":"%s","content":"say \\"file_path\\":\\"tests/x\\""}}' \
    "${3:-Coder}" "$1" "${4:-file_path}" "$2" | bash tools/workflow/hook.sh edit 2>&1 >/dev/null); CODE=$?
}

echo "edit"
phase GREEN
edit Write "$REPO/tests/a.rs"; check "01 a test is frozen in GREEN" 2 "$CODE"
has "02 the message names the file, inside the repository" "$ERR" "BLOCKED: tests/a.rs is a test file and the pipeline is in GREEN"
edit Edit "$REPO/src/a.rs"; check "03 other files are not" 0 "$CODE"
edit Read "$REPO/tests/a.rs"; check "04 reading a test is allowed" 0 "$CODE"
edit Edit "$SCRATCH/elsewhere/tests/a.rs"; check "05 so is editing outside the repository" 0 "$CODE"
edit NotebookEdit "$REPO/test/a.ipynb" Coder notebook_path; check "06 notebooks are frozen too" 2 "$CODE"
edit Edit "tests/a.rs"; check "07 a relative path is recognised" 2 "$CODE"
edit Edit "tests\\\\unit\\\\a.rs"; check "08 so is a Windows path" 2 "$CODE"
codes=""
for f in a.test.ts a.spec.jsx FooTests.cs FooTest.cs a_test.go test_a.py src/a/test_b.py App.Specs/Helper.cs lib/App.Specs/x/Helper.cs src/checks.rs src/a/b/checks.rs; do edit Edit "$REPO/$f"; codes+="$CODE"; done
check "09 usual test names, and those in test_paths" 22222222222 "$codes"
codes=""
for f in src/contest/a.rs src/latest.ts src/mychecks.rs contest.py src/Tests.csproj; do edit Edit "$REPO/$f"; codes+="$CODE"; done
check "10 names that only look alike are not frozen" 00000 "$codes"
codes=""
for p in RED AUDIT green ""; do phase "$p"; edit Write "$REPO/tests/a.rs"; codes+="$CODE"; done
phase REFACTOR; edit Write "$REPO/tests/a.rs"; codes+="$CODE"
check "11 frozen in GREEN and REFACTOR only" 00002 "$codes"
phase GREEN paused
edit Edit "$REPO/tests/a.rs" Tester; check "12 the Tester may correct a test while the gate is paused" 0 "$CODE"
edit Edit "$REPO/tests/a.rs" Coder; check "13 the Coder may not" 2 "$CODE"
phase GREEN
edit Edit "$REPO/tests/a.rs" Tester; check "14 nor may the Tester without a pause" 2 "$CODE"
echo 'not json' | bash tools/workflow/hook.sh edit; check "15 unreadable input is allowed" 0 "$?"
rm .llm/workflow-state.md
edit Write "$REPO/tests/a.rs"; check "16 nothing is frozen without a task" 0 "$CODE"

cat > .tech-decisions.yml <<'TD'
toolchains:
  default: null
  detect:
    - if_exists: "app.root"
      toolchain: fake
    - if_exists: "web.pkg"
      toolchain: other
  fake:
    test_paths: ["**/*.Specs/"]
  other:
    test_paths: ["specs/"]
TD
mkdir -p web; : > app.root; : > web/web.pkg
phase GREEN
edit Edit "$REPO/web/specs/a.x"; check "S1 test_paths are relative to their stack's folder" 2 "$CODE"
edit Edit "$REPO/specs/a.x"; check "S2 and do not apply outside it" 0 "$CODE"
edit Edit "$REPO/App.Specs/a.x"; check "S3 the other stack's still apply" 2 "$CODE"
mkdir -p "web/[id]"; : > "web/[id]/web.pkg"; rm web/web.pkg
edit Edit "$REPO/web/[id]/specs/a.x"; check "S4 a stack folder named like a pattern is matched" 2 "$CODE"
edit Edit "$REPO/web/i/specs/a.x"; check "S5 and only that folder" 0 "$CODE"
rm -r web app.root .llm/workflow-state.md; config fake

echo "agent-stop"
stop() { ERR=$(echo "{\"stop_hook_active\": $1}" | bash tools/workflow/hook.sh agent-stop 2>&1); CODE=$?; }
touch broken; stop false
check "17 an agent can't finish while the quick checks fail" 2 "$CODE"
has "18 and is told what failed" "$ERR" "FAIL  build"
stop true; check "19 but is only asked once" 0 "$CODE"
rm broken; touch new; stop false; check "20 passing checks let it finish" 0 "$CODE"
rm new

echo "commit"
commit() { git add -A; OUT=$(git commit -m "Change something for the test" 2>&1); CODE=$?; }
touch broken; commit
check "21 a commit runs the quick checks from .tech-decisions.yml" 1 "$CODE"
has "22 and shows the one that fails" "$OUT" "FAIL  build"
git rm -qf broken
printf '<<<<<<< HEAD\na\n=======\nb\n>>>>>>> other\n' > src/a.txt; commit
has "23 conflict markers are found" "$CODE $OUT" "Merge conflict markers found"
check "24 and stop the commit" 1 "$CODE"
printf 'Heading\n=======\n' > src/a.txt; commit
check "25 a Markdown heading is not a conflict, and git's own variables don't reach the checks" 0 "$CODE"
phase GREEN; mkdir -p tests; echo a > tests/a.rs; commit
has "26 a commit can't change a frozen test, whatever edited it" "$CODE $OUT" "BLOCKED: tests/a.rs"
phase GREEN paused; commit
check "27 it can while the gate is paused" 0 "$CODE"
phase GREEN; git mv tests/a.rs src/moved.rs; commit
has "28 moving a test away counts as a change" "$OUT" "BLOCKED: tests/a.rs"
git reset -q --hard; rm .llm/workflow-state.md
config null; touch broken; commit
check "29 without a toolchain a commit is not blocked" 0 "$CODE"
has "30 but says that nothing was checked" "$OUT" "no toolchain set"
config fake; rm broken; commit
echo b > src/b.txt; git add -A
OUT=$(git commit -m "fix" 2>&1); CODE=$?
has "30a a commit message that says too little stops it" "$CODE $OUT" "Commit message too vague: 'fix'"
check "30b with a failure" 1 "$CODE"
echo c > src/c.txt
OUT=$(git commit -m "Change only one of the staged files" src/b.txt 2>&1); CODE=$?
check "30c a commit of part of the staged files is checked" "0 src/b.txt" "$CODE $(git show --name-only --format= HEAD)"
git worktree add -q "$SCRATCH/linked" -b linked; touch "$SCRATCH/linked/broken"
OUT=$(cd "$SCRATCH/linked" && git add -A && git commit -m "Change something in a linked worktree" 2>&1); CODE=$?
has "30d the hooks check a linked worktree itself" "$CODE $OUT" "FAIL  build"
git worktree remove --force "$SCRATCH/linked"; commit
OUT=$(bash tools/workflow/hook.sh commit 2>&1 </dev/null); check "30e hook.sh commit still works for a hook of your own" 0 "$?"

echo "push"
git init -q --bare "$SCRATCH/remote.git"; git remote add origin "$SCRATCH/remote.git"
push() { OUT=$(git push "$@" 2>&1); CODE=$?; }
touch failing; git add -A; git commit -qm "Break the full check only"
push origin main
check "31 a push runs the full checks" 1 "$CODE"
has "32 and shows the one that fails" "$OUT" "FAIL  test"
phase RED; push origin main
check "33 halfway a task the failing tests don't stop it" 0 "$CODE"
rm .llm/workflow-state.md failing; git add -A; git commit -qm "Repair the full check again"
push origin main; check "34 passing checks let it through" 0 "$CODE"
touch failing
git branch other HEAD~1; push origin other
has "35 a branch that is not checked out is left to CI" "$CODE $OUT" "0 workflow: only the checked-out commit"
push origin --delete other; check "36 deleting a branch runs nothing" 0 "$CODE"
rm failing

echo "settings"
SETTINGS="$SOURCE_ROOT/tools/ai-bootstrap/templates/claude-settings.json"
command_for() { grep -oE '"command": "bash .*"' "$SETTINGS" | grep "$1\"" | sed -E 's/^"command": "//; s/"$//; s/\\"/"/g'; }
phase GREEN
ERR=$(cd src && printf '{"tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$REPO/tests/a.rs" | sh -c "$(command_for edit)" 2>&1); CODE=$?
check "37 the edit command in the Claude settings works from a subfolder" 2 "$CODE"
touch broken; echo '{}' | sh -c "$(command_for agent-stop)" >/dev/null 2>&1
check "38 so does the agent-stop command" 2 "$?"

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
