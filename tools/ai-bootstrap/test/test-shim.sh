#!/usr/bin/env bash
# End-to-end tests for the scripts in templates/shim, with a local repository as
# the source of the engine. Kept in step with test-shim.ps1. Also runs on
# Windows, in Git Bash. Exit code: 0 if every scenario passes.
set -uo pipefail

SOURCE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SHIM="$SOURCE_ROOT/tools/ai-bootstrap/templates/shim"
SCRATCH="$(mktemp -d)"
trap 'cd /; rm -rf "${SCRATCH:?}"' EXIT
export GIT_CONFIG_GLOBAL="$SCRATCH/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.email test@test.com
git config --global user.name test
git config --global init.defaultBranch main
git config --global core.autocrlf false
unset WORKFLOW_ENGINE_DIR WORKFLOW_ENGINE_VERSION XDG_CACHE_HOME

PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "  PASS: $1"; else FAIL=$((FAIL + 1)); echo "  FAIL: $1"; echo "        expected [$2], got [$3]"; fi; }
has() { case "$2" in *"$3"*) check "$1" y y ;; *) check "$1" "text containing: $3" "$2" ;; esac; }

# An engine that says which one it is, what it was given and where it runs.
engine_repo() {
  git init -q "$1"; mkdir -p "$1/tools/workflow"
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\necho "%s [$*] $(basename "$PWD") index=${GIT_INDEX_FILE:+set}"\n[ "${1:-}" != fail ] || exit 7\n' "$2" > "$1/tools/workflow/workflow.sh"
  git -C "$1" add -A; git -C "$1" commit -qm "$2"
}
FW="$SCRATCH/framework"
engine_repo "$FW" one; git -C "$FW" tag v1.0.0
sed -i.bak 's/one/two/' "$FW/tools/workflow/workflow.sh"; rm "$FW/tools/workflow/workflow.sh.bak"
git -C "$FW" commit -qam two; git -C "$FW" tag -a v1.10.0 -m "an annotated tag"
sed -i.bak 's/two/three/' "$FW/tools/workflow/workflow.sh"; rm "$FW/tools/workflow/workflow.sh.bak"
git -C "$FW" commit -qam three; UNRELEASED="$(git -C "$FW" rev-parse HEAD)"
git clone -q --bare "$FW" "$SCRATCH/source.git"
export WORKFLOW_SOURCE="$SCRATCH/source.git" WORKFLOW_CACHE="$SCRATCH/the cache"

REPO="$SCRATCH/my repo"
git init -q "$REPO"; mkdir -p "$REPO/tools/workflow" "$REPO/sub"
cp "$SHIM"/* "$REPO/tools/workflow/"
cd "$REPO" || exit 1
want() { printf '%b' "$1" > .workflow-version; }
wf() { OUT=$(bash "$REPO/tools/workflow/workflow.sh" "$@" 2>"$SCRATCH/err"); CODE=$?; ERR=$(cat "$SCRATCH/err"); }

echo "versions"
want 'v1.0.0\n'; wf check --only "a b"
check "01 runs the release that is named" "0 one [check --only a b] my repo index=" "$CODE $OUT"
has "02 and says that it downloads it" "$ERR" "workflow: downloading engine v1.0.0"
wf fail; check "03 the engine's exit code is kept" 7 "$CODE"
OUT=$(cd sub && bash ../tools/workflow/workflow.sh x 2>&1); check "04 the engine runs where it was called, without downloading again" "one [x] sub index=" "$OUT"
want 'v1.10.0\r\n'; wf x; check "05 an annotated tag, and Windows line endings" "0 two [x] my repo index=" "$CODE $OUT"
want "$UNRELEASED"; wf x; check "06 a full commit id" "0 three [x] my repo index=" "$CODE $OUT"
results=""
for bad in '' latest stable-1 main 1.0.0 v1.0 v1.0.0-rc.1 ../v1.0.0 "${UNRELEASED:0:12}" 'v1.0.0\nv1.10.0' '--upload-pack=x'; do want "$bad"; wf x; results+="$CODE"; done
check "07 anything else is refused" 11111111111 "$results"
has "08 with JSON on stdout" "$OUT" '{"error":".workflow-version must hold one release'
rm .workflow-version; wf x; has "09 so is a missing file" "$CODE $OUT" '1 {"error":".workflow-version is missing'

echo "cache"
mv "$SCRATCH/source.git" "$SCRATCH/gone.git"
want 'v1.0.0\n'; wf x; check "10 a cached engine needs no source" "0 one [x] my repo index=" "$CODE $OUT"
want 'v1.11.0\n'; wf x
has "11 no other version is used instead" "$CODE $OUT" "1 {\"error\":\"could not get engine v1.11.0 from $SCRATCH/source.git\"}"
wf hook edit; check "12 a hook gets the reason on stderr only" "1 " "$CODE $OUT"
has "13 and it names the version and the source" "$ERR" "could not get engine v1.11.0 from $SCRATCH/source.git"
mv "$SCRATCH/gone.git" "$SCRATCH/source.git"
check "14 a failed download leaves nothing behind" "" "$(find "$WORKFLOW_CACHE" -name '.new.*')"
engine_repo "$SCRATCH/fork" fork; git -C "$SCRATCH/fork" tag v1.0.0
want 'v1.0.0\n'; OUT=$(WORKFLOW_SOURCE="$SCRATCH/fork" bash tools/workflow/workflow.sh x 2>/dev/null)
check "15 the same release of another source is kept apart" "fork [x] my repo index=" "$OUT"
wf x; check "16 in both directions" "one [x] my repo index=" "$OUT"
rm -rf "${WORKFLOW_CACHE:?}"
for i in 1 2 3 4 5 6 7 8; do bash tools/workflow/workflow.sh x > "$SCRATCH/par.$i" 2>/dev/null & done; wait
check "17 parallel first runs all work" "8 one [x] my repo index=" "$(cat "$SCRATCH"/par.* | sort | uniq -c | sed 's/^ *//')"
check "18 and leave one complete engine" "1 " "$(find "$WORKFLOW_CACHE" -name .engine-commit | wc -l | tr -d ' ') $(find "$WORKFLOW_CACHE" -name '.new.*')"
OUT=$(WORKFLOW_ENGINE_DIR="$FW" WORKFLOW_SOURCE=nowhere bash tools/workflow/workflow.sh x 2>&1)
check "19 WORKFLOW_ENGINE_DIR runs a checkout as it is" "three [x] my repo index=" "$OUT"
OUT=$(WORKFLOW_ENGINE_DIR="$SCRATCH" bash tools/workflow/workflow.sh x 2>/dev/null)
has "20 and says when there is no engine in it" "$OUT" '{"error":"there is no workflow engine in'
OUT=$(cd "$SCRATCH" && bash "$REPO/tools/workflow/workflow.sh" x 2>/dev/null)
check "21 outside a repository it stops" '{"error":"not inside a git repository"}' "$OUT"

echo "hooks"
mkdir .githooks; cp "$SOURCE_ROOT"/tools/ai-bootstrap/templates/hooks/* .githooks/; chmod +x .githooks/*
git config core.hooksPath .githooks
rm -rf "${WORKFLOW_CACHE:?}"
git add -A; OUT=$(git commit -m "First commit" 2>&1); CODE=$?
has "22 the first commit downloads the engine, which still sees git's variables" "$CODE $OUT" "one [hook pre-commit] my repo index=set"
has "23 the commit-msg hook passes the file on" "$OUT" "one [hook commit-msg .git/COMMIT_EDITMSG]"
check "24 the commit has only this repository's files" "$(git ls-files | sort)" "$(git show --name-only --format= HEAD | sort)"
git worktree add -q "$SCRATCH/linked" -b linked; rm -rf "${WORKFLOW_CACHE:?}"
BEFORE="$(git rev-parse HEAD)"
OUT=$(cd "$SCRATCH/linked" && echo a > a && git add a && git commit -m "In a linked worktree" 2>&1); CODE=$?
has "25 the same from a linked worktree" "$CODE $OUT" "one [hook pre-commit] linked index=set"
check "26 downloading leaves the repository alone" "$BEFORE  a" "$(git rev-parse HEAD) $(git status --porcelain) $(git show --name-only --format= linked)"
want 'v1.11.0\n'; git add -A; OUT=$(git commit -m "No such engine" 2>&1); CODE=$?
has "27 a commit stops when there is no engine" "$CODE $OUT" "1 workflow: downloading engine v1.11.0"

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
