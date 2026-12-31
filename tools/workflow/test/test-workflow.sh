#!/usr/bin/env bash
# Self-contained, dependency-free end-to-end test harness for
# tools/workflow/workflow.sh (issue #55).
#
# No Pester/bats, no external test-framework dependency -- this repo
# validates its shell/PowerShell tooling by actually running it against a
# scratch git repo, not by reading the script or mocking its dependencies.
# Mirrors test-workflow.ps1 scenario-for-scenario for contract parity.
#
# Usage: bash tools/workflow/test/test-workflow.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SHIM_DIR="${REPO_ROOT}/tools/ai-bootstrap/templates/shim"
PIPELINES_YML="${REPO_ROOT}/workflow/pipelines.yml"
# The scratch repositories get the scripts a real one has; those run this engine.
export WORKFLOW_ENGINE_DIR="$REPO_ROOT"

unset GITHUB_BASE_REF  # set when this suite runs in a pull request

PASS=0
FAIL=0
FAILED_NAMES=()

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL: $1 -- $2"; }

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    pass "$name"
  else
    fail "$name" "expected [$expected], got [$actual]"
  fi
}

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  case "$haystack" in
    *"$needle"*) pass "$name" ;;
    *) fail "$name" "expected output to contain [$needle], got [$haystack]" ;;
  esac
}

json_field() {
  # Minimal single-level field extractor for test assertions only. Handles
  # both quoted string values and bare literals (true/false/null/numbers).
  local json="$1" field="$2"
  printf '%s' "$json" | grep -o "\"${field}\":\"[^\"]*\"\|\"${field}\":[^,}]*" \
    | head -1 \
    | sed -E "s/\"${field}\"://" \
    | sed -E 's/^"(.*)"$/\1/'
}

# Writes a .tech-decisions.yml whose commands work in any shell on any OS.
# $2 replaces the smoke command, $3 the test command.
good_config() {
  cat > "$1/.tech-decisions.yml" <<TD
toolchains:
  default: fake  # comment
  detect:
    - if_exists: "*.nomatch|nomatch.txt"
      toolchain: other
  fake:
    build: "git --version"
    test:  "${3:-git --version}"
    lint:  null
checks:
  fast: [build]
  full: [build, test]  # comment
run:
  smoke: "${2:-git --version}"
  not_runnable: null
TD
}

# Sets up a fresh scratch git repo at $1 set up as bootstrap does, with a pipelines.yml of its own.
new_scratch() {
  local dir="$1"
  rm -rf "$dir"
  mkdir -p "$dir/workflow" "$dir/tools/workflow" "$dir/docs/spec" "$dir/.llm/spec-review"
  cp "$PIPELINES_YML" "$dir/workflow/pipelines.yml"
  cp "$SHIM_DIR"/* "$dir/tools/workflow/"
  echo v1.2.3 > "$dir/.workflow-version"
  good_config "$dir"
  (
    cd "$dir"
    git init -q
    git config user.email test@test.com
    git config user.name test
    echo "initial" > README.md
    git add -A
    git commit -q -m init
    git branch -m main 2>/dev/null || true
  )
}

wf() {
  local dir="$1"; shift
  (cd "$dir" && bash tools/workflow/workflow.sh "$@" 2>/dev/null)
}

echo "=== tools/workflow/test/test-workflow.sh ==="
echo

# --- Tier 1: happy path -----------------------------------------------------

echo "Tier 1 - happy path"

SCR="$(mktemp -d)"; new_scratch "$SCR"
out=$(wf "$SCR" init --task t1 --pipeline software)
assert_eq "01 init creates branch and returns first phase" "SPEC_REVIEW_GATE" "$(json_field "$out" phase)"
branch=$(cd "$SCR" && git branch --show-current)
assert_eq "02 init creates task/ branch from main" "task/t1" "$branch"
assert_eq "03 init returns first phase's agent name" "Spec Reviewer" "$(json_field "$out" agent)"

out=$(wf "$SCR" init --task t1 --pipeline software)
assert_eq "04 re-init on same task/branch reuses it (use)" "task/t1" "$(json_field "$out" branch)"

wf "$SCR" gate --phase SPEC_REVIEW_GATE --verdict CLEAR >/dev/null
out=$(wf "$SCR" next)
assert_contains "05 RED -> GREEN -> REFACTOR sequential advance (RED next)" "$out" '"phase":"RED"'
wf "$SCR" gate --phase RED --verdict done >/dev/null
out=$(wf "$SCR" next)
assert_contains "06 sequential advance (GREEN next)" "$out" '"phase":"GREEN"'
wf "$SCR" gate --phase GREEN --verdict done >/dev/null
out=$(wf "$SCR" next)
assert_contains "07 sequential advance (REFACTOR next)" "$out" '"phase":"REFACTOR"'
wf "$SCR" gate --phase REFACTOR --verdict CLEAN >/dev/null

out=$(wf "$SCR" next)
assert_contains "08 parallel stage returns both AUDIT and SECURITY" "$out" '"phase":"AUDIT"'
assert_contains "09 parallel stage returns both AUDIT and SECURITY (cont.)" "$out" '"phase":"SECURITY"'

wf "$SCR" gate --phase AUDIT --verdict CLEAR --actual 96 --target 95 >/dev/null
wf "$SCR" gate --phase SECURITY --verdict CLEAR >/dev/null
out=$(wf "$SCR" next)
assert_contains "10 both parallel phases done -> advances to DOCUMENT" "$out" '"phase":"DOCUMENT"'

wf "$SCR" gate --phase DOCUMENT --verdict done >/dev/null
out=$(wf "$SCR" next)
assert_contains "11 advances to RUN, which the engine executes" "$out" '"phase":"RUN","agent":"engine"'
out=$(wf "$SCR" run)
assert_eq "11b a passing run advances to VERIFY" "VERIFY" "$(json_field "$out" nextPhase)"

out=$(wf "$SCR" gate --phase VERIFY --verdict PASS)
assert_eq "12 VERIFY PASS triggers onPass=open-pr" "open-pr" "$(json_field "$out" onPass)"
out=$(wf "$SCR" next)
assert_contains "13 pipeline reports complete after VERIFY" "$out" '"status":"complete"'

echo "- [ ] t1 Do the thing" > "$SCR/.llm/tasks.md"
out=$(wf "$SCR" complete --task t1)
assert_eq "14 complete marks task done" "true" "$(json_field "$out" taskMarked)"
assert_contains "15 complete rewrites tasks.md checkbox" "$(cat "$SCR/.llm/tasks.md")" "[x] t1"

SCR_INFRA="$(mktemp -d)"; new_scratch "$SCR_INFRA"
wf "$SCR_INFRA" init --task i1 --pipeline infrastructure >/dev/null
out=$(wf "$SCR_INFRA" gate --phase IMPLEMENT --verdict done --pipeline infrastructure)
assert_eq "16 infra pipeline: IMPLEMENT advances to SECURITY" "SECURITY" "$(json_field "$out" nextPhase)"
wf "$SCR_INFRA" gate --phase SECURITY --verdict CLEAR --pipeline infrastructure >/dev/null
out=$(wf "$SCR_INFRA" gate --phase VERIFY --verdict PASS --pipeline infrastructure)
assert_eq "17 infra pipeline: VERIFY PASS -> open-pr, no further phase" "open-pr" "$(json_field "$out" onPass)"

echo
echo "Tier 2 - adversarial / boundary"

SCR2="$(mktemp -d)"; new_scratch "$SCR2"
wf "$SCR2" init --task t1 --pipeline software >/dev/null
out=$(wf "$SCR2" init --task t2 --pipeline software 2>&1); code=$?
assert_eq "18 init on a different task's branch asks (exit 2)" "2" "$code"
assert_contains "19 wrong-task-branch reason surfaced" "$out" "wrong-task-branch"

(cd "$SCR2" && git switch -c some-other-branch -q)
out=$(wf "$SCR2" init --task t2 --pipeline software 2>&1); code=$?
assert_eq "20 init on an unrecognized branch asks (exit 2)" "2" "$code"
assert_contains "21 ambiguous-branch reason surfaced" "$out" "ambiguous-branch"
(cd "$SCR2" && git switch task/t1 -q)

wf "$SCR2" gate --phase SPEC_REVIEW_GATE --verdict CLEAR >/dev/null
wf "$SCR2" gate --phase RED --verdict done >/dev/null
wf "$SCR2" gate --phase GREEN --verdict done >/dev/null
wf "$SCR2" gate --phase REFACTOR --verdict CLEAN >/dev/null

out=$(wf "$SCR2" gate --phase AUDIT --verdict CLEAR --actual 10 --target 95)
assert_eq "22 gate never ADVANCEs on an unmet threshold" "FAIL" "$(json_field "$out" result)"
out=$(wf "$SCR2" next)
assert_contains "23 AUDIT still pending after failed threshold (did not silently advance)" "$out" '"phase":"AUDIT"'

out=$(wf "$SCR2" gate --phase AUDIT --verdict CLEAR --actual 96 --target 95)
assert_eq "24 gate advances once threshold is actually met" "ADVANCE" "$(json_field "$out" result)"

out=$(wf "$SCR2" gate --phase SECURITY --verdict BLOCKED --reason critical-finding)
assert_eq "25 gate PAUSEs on a recognized pauseWhen reason" "PAUSE" "$(json_field "$out" result)"
assert_contains "26 Blocking Issues populated on PAUSE" "$(cat "$SCR2/.llm/workflow-state.md")" "critical-finding"

out1=$(wf "$SCR2" next)
out2=$(wf "$SCR2" next)
assert_eq "27 resumability: next is idempotent across repeated calls" "$out1" "$out2"
assert_contains "28 resumability: paused phase (SECURITY) still returned" "$out1" '"phase":"SECURITY"'

wf "$SCR2" gate --phase SECURITY --verdict CLEAR >/dev/null
assert_contains "29 clearing the pause resets Blocking Issues to [None]" "$(cat "$SCR2/.llm/workflow-state.md")" "[None]"
out=$(wf "$SCR2" next)
assert_contains "30 pipeline resumes forward after the block clears" "$out" '"phase":"DOCUMENT"'

out=$(wf "$SCR2" gate --phase DOCUMENT --verdict done --reason not-a-real-reason 2>&1); code=$?
assert_eq "31 an unrecognized --reason is rejected" "1" "$code"

SCR3="$(mktemp -d)"; new_scratch "$SCR3"
echo "## Verdict" > "$SCR3/.llm/spec-review/2026-01-01-test.md"
echo "CLEAR" >> "$SCR3/.llm/spec-review/2026-01-01-test.md"
wf "$SCR3" init --task t3 --pipeline software >/dev/null
out=$(wf "$SCR3" next)
assert_contains "32 SPEC_REVIEW_GATE auto-skips when a fresh CLEAR report exists" "$out" '"phase":"RED"'

SCR4="$(mktemp -d)"; new_scratch "$SCR4"
echo "## Verdict" > "$SCR4/.llm/spec-review/2026-01-01-test.md"
echo "CLEAR" >> "$SCR4/.llm/spec-review/2026-01-01-test.md"
sleep 2
echo "newer spec" > "$SCR4/docs/spec/foo.md"
(cd "$SCR4" && git add docs/spec/foo.md && git commit -q -m "update spec")
wf "$SCR4" init --task t4 --pipeline software >/dev/null
out=$(wf "$SCR4" next)
assert_contains "33 SPEC_REVIEW_GATE does not skip when the report predates a spec change" "$out" '"phase":"SPEC_REVIEW_GATE"'

SCR5="$(mktemp -d)"; new_scratch "$SCR5"
wf "$SCR5" init --task sw --pipeline software >/dev/null
(cd "$SCR5" && git switch main -q)
wf "$SCR5" init --task in --pipeline infrastructure >/dev/null
out=$(wf "$SCR5" next 2>&1); code=$?
assert_eq "34 next with two active pipelines and no --pipeline errors" "1" "$code"
out=$(wf "$SCR5" next --pipeline software)
assert_contains "35 next --pipeline disambiguates correctly" "$out" '"phase":"SPEC_REVIEW_GATE"'

SCR6="$(mktemp -d)"; new_scratch "$SCR6"
wf "$SCR6" init --task t1 --pipeline software >/dev/null
out=$(wf "$SCR6" complete --task t1 2>&1); code=$?
assert_eq "36 complete refuses when the pipeline isn't finished" "1" "$code"

echo
echo "Tier 3 - classify"

SCR7="$(mktemp -d)"; new_scratch "$SCR7"
cat > "$SCR7/.tech-decisions.yml" <<'TD'
classify:
  frontend: ["docs/spec/components/**", "docs/spec/ui/**"]
  backend: ["docs/spec/interfaces/**"]
  infrastructure: ["docs/spec/infrastructure/**", "docs/spec/modules/**"]
TD
cat > "$SCR7/.llm/tasks.md" <<'TASKS'
- [ ] t1 Implement auth
  - Context: docs/spec/interfaces/auth-operations.md
- [ ] t2 Build login form
  - Context: docs/spec/components/login-form.md
- [ ] t3 Nothing resolvable
  - Context: no spec path here
- [ ] t4 Conflicting signals
  - Context: docs/spec/interfaces/x.md and docs/spec/components/y.md
TASKS

out=$(wf "$SCR7" classify --task t1)
assert_eq "37 classify resolves backend from docs/spec/interfaces/" "backend" "$(json_field "$out" domain)"
out=$(wf "$SCR7" classify --task t2)
assert_eq "38 classify resolves frontend from docs/spec/components/" "frontend" "$(json_field "$out" domain)"
out=$(wf "$SCR7" classify --task t3)
assert_eq "39 classify with no resolvable path is ambiguous" "ambiguous" "$(json_field "$out" domain)"
out=$(wf "$SCR7" classify --task t4)
assert_eq "40 classify with conflicting signals is ambiguous (preserved from the old prose)" "ambiguous" "$(json_field "$out" domain)"
out=$(wf "$SCR7" classify --path docs/spec/infrastructure/network-vpc.md)
assert_eq "41 classify resolves infrastructure via direct --path" "infrastructure" "$(json_field "$out" domain)"
rm "$SCR7/.tech-decisions.yml"
out=$(wf "$SCR7" classify --task t1)
assert_eq "42 classify is ambiguous (not an error) when .tech-decisions.yml is absent" "ambiguous" "$(json_field "$out" domain)"

echo
echo "Tier 4 - context"

SCR8="$(mktemp -d)"; new_scratch "$SCR8"
mkdir -p "$SCR8/docs/spec"
cat > "$SCR8/docs/spec/assertions.md" <<'ASSERTIONS'
### ASSERT-0001: Login succeeds

```yaml
id: ASSERT-0001
module: auth
tags: [security]
given: a registered user with correct credentials
when: they submit the login form
then: a session token is issued
requirementRef: REQ-0001
```

### ASSERT-0002: Order total excludes tax

```yaml
id: ASSERT-0002
module: orders
given: a tax-exempt customer
when: an order total is calculated
then: tax is not applied
```
ASSERTIONS

out=$(wf "$SCR8" context --module auth)
assert_contains "43 context returns matching-module assertions" "$out" "ASSERT-0001"
assert_contains "43b context surfaces an assertion's requirementRef when present" "$out" "REQ-0001"
out=$(wf "$SCR8" context --module orders)
assert_contains "44 context scopes strictly to the requested module" "$out" "ASSERT-0002"
case "$out" in
  *ASSERT-0001*) fail "44b context must not leak other modules' assertions" "found ASSERT-0001 in orders query" ;;
  *) pass "44b context must not leak other modules' assertions" ;;
esac
out=$(wf "$SCR8" context --module orders --agent security-reviewer)
assert_eq "45 context filters to security-tagged only for security-reviewer" '{"module":"orders","assertions":[],"external":[]}' "$out"
out=$(wf "$SCR8" context --module auth --agent security-reviewer)
assert_contains "46 security-reviewer still sees security-tagged assertions for its module" "$out" "ASSERT-0001"
out=$(wf "$SCR8" context --module nothing)
assert_eq "47 context returns an empty list for an unmatched module, not an error" '{"module":"nothing","assertions":[],"external":[]}' "$out"
rm "$SCR8/docs/spec/assertions.md"
out=$(wf "$SCR8" context --module auth)
assert_eq "48 context is empty (not an error) when assertions.md doesn't exist" '{"module":"auth","assertions":[],"external":[]}' "$out"

echo
echo "Tier 5 - tasks next"

SCR9="$(mktemp -d)"; new_scratch "$SCR9"
cat > "$SCR9/.llm/tasks.md" <<'TASKS'
- [ ] 1.0 Core shared types

```yaml
id: "1.0"
title: "Core shared types"
issue: "#7"
deps: []
criticality: domain_logic
specRefs: []
status: ready
domain: backend
```

- [ ] 1.1 Domain types

```yaml
id: "1.1"
title: "Domain types"
deps: ["1.0"]
criticality: domain_logic
specRefs: []
status: ready
domain: backend
```
TASKS

out=$(wf "$SCR9" tasks next)
assert_eq "49 tasks next returns the task with no unmet deps first, with its issue" "1.0 #7" "$(json_field "$out" id) $(json_field "$out" issue)"

# Mark 1.0 done via a targeted line edit (sed -i global would touch every status: line).
line=$(grep -n '^status: ready' "$SCR9/.llm/tasks.md" | head -1 | cut -d: -f1)
sed -i "${line}s/status: ready/status: done/" "$SCR9/.llm/tasks.md"
out=$(wf "$SCR9" tasks next)
assert_contains "50 tasks next advances once the dependency is done" "$out" '"id":"1.1"'

line=$(grep -n '^status: ready' "$SCR9/.llm/tasks.md" | head -1 | cut -d: -f1)
sed -i "${line}s/status: ready/status: done/" "$SCR9/.llm/tasks.md"
out=$(wf "$SCR9" tasks next)
assert_eq "51 tasks next reports all-done once every task is done" '{"task":null,"reason":"all-done"}' "$out"

cat > "$SCR9/.llm/tasks.md" <<'CYCLE'
- [ ] 2.0 A

```yaml
id: "2.0"
title: "A"
deps: ["2.1"]
criticality: domain_logic
specRefs: []
status: ready
domain: backend
```

- [ ] 2.1 B

```yaml
id: "2.1"
title: "B"
deps: ["2.0"]
criticality: domain_logic
specRefs: []
status: ready
domain: backend
```
CYCLE
out=$(wf "$SCR9" tasks next)
assert_eq "52 tasks next detects a dependency cycle instead of silently misordering" "cycle-detected" "$(json_field "$out" reason)"

rm "$SCR9/.llm/tasks.md"
out=$(wf "$SCR9" tasks next)
assert_eq "53 tasks next is a clean no-op (not an error) when tasks.md is absent" '{"task":null,"reason":"no-tasks-file"}' "$out"

SCR10="$(mktemp -d)"; new_scratch "$SCR10"
cat > "$SCR10/.llm/tasks.md" <<'CTASK'
- [ ] c1 Some task

```yaml
id: "c1"
title: "Some task"
deps: []
criticality: domain_logic
specRefs: []
status: ready
domain: backend
demo: "git --version"
```
CTASK
wf "$SCR10" init --task c1 --pipeline software >/dev/null
wf "$SCR10" gate --phase SPEC_REVIEW_GATE --verdict CLEAR >/dev/null
wf "$SCR10" gate --phase RED --verdict done >/dev/null
wf "$SCR10" gate --phase GREEN --verdict done >/dev/null
wf "$SCR10" gate --phase REFACTOR --verdict CLEAN >/dev/null
wf "$SCR10" gate --phase AUDIT --verdict CLEAR >/dev/null
wf "$SCR10" gate --phase SECURITY --verdict CLEAR >/dev/null
wf "$SCR10" gate --phase DOCUMENT --verdict done >/dev/null
wf "$SCR10" run >/dev/null
wf "$SCR10" gate --phase VERIFY --verdict PASS >/dev/null
wf "$SCR10" complete --task c1 >/dev/null
assert_contains "54 complete also flips the structured task record's status to done" "$(cat "$SCR10/.llm/tasks.md")" "status: done"
assert_contains "55 complete still flips the prose checkbox too" "$(cat "$SCR10/.llm/tasks.md")" "- [x] c1"

echo
echo "Tier 6 - risk-tier gate"

SCR11="$(mktemp -d)"; new_scratch "$SCR11"
wf "$SCR11" init --task r1 --pipeline software >/dev/null

out=$(wf "$SCR11" tier --files-changed 2)
assert_eq "56 tier computes minimal for <=3 files changed, no risk paths" "minimal" "$(json_field "$out" tier)"
assert_contains "57 tier writes Tier + Tier Reason into the active state file" "$(cat "$SCR11/.llm/workflow-state.md")" "**Tier:** minimal"

out=$(wf "$SCR11" tier --files-changed 8)
assert_eq "58 tier computes standard for a mid-range file count" "standard" "$(json_field "$out" tier)"

out=$(wf "$SCR11" tier --files-changed 20)
assert_eq "59 tier computes elevated for >15 files changed" "elevated" "$(json_field "$out" tier)"

out=$(wf "$SCR11" tier --files-changed 2 --untested-module auth)
assert_eq "60 tier computes elevated when a touched module has no existing tests" "elevated" "$(json_field "$out" tier)"

cat > "$SCR11/.tech-decisions.yml" <<'TD'
risk_paths: ["src/auth/**", "src/safety/**"]
TD
out=$(wf "$SCR11" tier --files-changed 2 --path src/auth/session.rs)
assert_eq "61 tier computes elevated when a touched path matches risk_paths, regardless of file count" "elevated" "$(json_field "$out" tier)"

out=$(wf "$SCR11" tier --files-changed 2 --override elevated)
assert_eq "62 human override up (minimal -> elevated) is accepted" "elevated" "$(json_field "$out" tier)"
assert_eq "63 an accepted override reports overridden=true" "true" "$(json_field "$out" overridden)"

out=$(wf "$SCR11" tier --files-changed 2 --path src/auth/session.rs --override minimal)
assert_eq "64 override cannot force a risk_paths-triggered elevated tier down" "elevated" "$(json_field "$out" tier)"
assert_contains "65 a rejected override explains the refusal" "$out" "cannot override down from elevated"

# The same list written every other way YAML allows.
risk_case() {  # risk_case <name> <.tech-decisions.yml> <path>
  printf '%s\n' "$2" > "$SCR11/.tech-decisions.yml"
  out=$(wf "$SCR11" tier --files-changed 2 --path "$3" --override minimal)
  assert_eq "$1" "elevated" "$(json_field "$out" tier)"
}
risk_case "242 risk_paths as brackets over several lines" $'risk_paths: [\n  "src/auth/**",\n  "src/safety/**"\n]' src/safety/a.rs
risk_case "243 risk_paths as a block list" $'risk_paths:\n  - "src/auth/**"  # sign-in\n\n  # and safety\n  - \'src/safety/**\'\nother: 1' src/safety/a.rs
risk_case "244 risk_paths as a block list at the key's indent" $'risk_paths:\n- "src/auth/**"\n- src/safety/**' src/safety/a.rs
risk_case "245 risk_paths as brackets on the next line" $'risk_paths:\n  ["src/auth/**"]' src/auth/a.rs
risk_case "246 risk_paths with brackets and # inside quotes" $'risk_paths: [  # pages\n  "app/[[]id]/**",\n  "a #b/**"\n]' "app/[id]/page.ts"
risk_case "247 risk_paths in single quotes" "risk_paths: ['src/auth/**']" src/auth/a.rs

printf 'risk_paths: [\n  "src/auth/**"\n' > "$SCR11/.tech-decisions.yml"
out=$(wf "$SCR11" tier --files-changed 2 --path src/auth/a.rs); code=$?
assert_eq "248 a list that is never closed stops tier" "1" "$code"
assert_contains "249 and names the setting" "$out" "risk_paths"
printf 'risk_paths:\n  auth: src/auth/**\n' > "$SCR11/.tech-decisions.yml"
out=$(wf "$SCR11" tier --files-changed 2 --path src/auth/a.rs); code=$?
assert_eq "250 a map where the list belongs stops tier" "1" "$code"

printf 'classify:\n  frontend: [\n"src/ui/**"\n]\n  backend:\n    - "src/api/**"\n' > "$SCR11/.tech-decisions.yml"
out=$(wf "$SCR11" classify --path src/ui/a.ts)
assert_contains "251 classify reads brackets over several lines" "$out" '"domain":"frontend"'
out=$(wf "$SCR11" classify --path src/api/a.ts)
assert_contains "252 classify reads a block list" "$out" '"domain":"backend"'
rm "$SCR11/.tech-decisions.yml"

SCR12="$(mktemp -d)"; new_scratch "$SCR12"
wf "$SCR12" init --task r2 --pipeline software >/dev/null
wf "$SCR12" tier --files-changed 2 >/dev/null
wf "$SCR12" gate --phase SPEC_REVIEW_GATE --verdict CLEAR >/dev/null
wf "$SCR12" gate --phase RED --verdict done >/dev/null
wf "$SCR12" gate --phase GREEN --verdict done >/dev/null
out=$(wf "$SCR12" gate --phase REFACTOR --verdict CLEAN)
assert_eq "66 gate on REFACTOR advances to AUDIT even under tier:minimal (the skip is lazy, applied only by next)" "AUDIT" "$(json_field "$out" nextPhase)"
out=$(wf "$SCR12" next)
assert_contains "67 next under tier:minimal returns only SECURITY (AUDIT auto-skipped)" "$out" '"phase":"SECURITY"'
case "$out" in
  *'"phase":"AUDIT"'*) fail "68 AUDIT must not appear in next's phases under tier:minimal" "found AUDIT in $out" ;;
  *) pass "68 AUDIT must not appear in next's phases under tier:minimal" ;;
esac
out=$(wf "$SCR12" gate --phase SECURITY --verdict CLEAR)
assert_eq "69 gate on SECURITY advances to DOCUMENT even under tier:minimal (the skip is lazy)" "DOCUMENT" "$(json_field "$out" nextPhase)"
out=$(wf "$SCR12" next)
assert_contains "70 next under tier:minimal returns RUN directly (DOCUMENT auto-skipped, RUN never is)" "$out" '"phase":"RUN"'
assert_contains "70b a skipOnTier skip leaves an audit-trail entry Verifier can recognize as exempt" "$(cat "$SCR12/.llm/workflow-state.md")" "AUDIT: skipped (tier: minimal, skipOnTier)"

echo
echo "Tier 7 - code-review fixes (multi-reason pauseWhen, init resume, skip audit trail)"

SCR13="$(mktemp -d)"; new_scratch "$SCR13"
wf "$SCR13" init --task p1 --pipeline software >/dev/null
wf "$SCR13" gate --phase SPEC_REVIEW_GATE --verdict CLEAR >/dev/null
wf "$SCR13" gate --phase RED --verdict done >/dev/null
wf "$SCR13" gate --phase GREEN --verdict done >/dev/null
wf "$SCR13" gate --phase REFACTOR --verdict CLEAN >/dev/null
out=$(wf "$SCR13" gate --phase AUDIT --verdict BLOCKED --reason safety-critical-survivor)
assert_eq "71 AUDIT pauses on the FIRST of its two pauseWhen reasons (safety-critical-survivor)" "PAUSE" "$(json_field "$out" result)"

SCR14="$(mktemp -d)"; new_scratch "$SCR14"
wf "$SCR14" init --task p2 --pipeline software >/dev/null
wf "$SCR14" gate --phase SPEC_REVIEW_GATE --verdict CLEAR >/dev/null
wf "$SCR14" gate --phase RED --verdict done >/dev/null
wf "$SCR14" gate --phase GREEN --verdict done >/dev/null
wf "$SCR14" gate --phase REFACTOR --verdict CLEAN >/dev/null
out=$(wf "$SCR14" gate --phase AUDIT --verdict BLOCKED --reason formal-counterexample)
assert_eq "72 AUDIT pauses on the SECOND of its two pauseWhen reasons (formal-counterexample)" "PAUSE" "$(json_field "$out" result)"

SCR15="$(mktemp -d)"; new_scratch "$SCR15"
wf "$SCR15" init --task p3 --pipeline software >/dev/null
wf "$SCR15" gate --phase SPEC_REVIEW_GATE --verdict CLEAR >/dev/null
wf "$SCR15" gate --phase RED --verdict done >/dev/null
out=$(wf "$SCR15" init --task p3 --pipeline software)
assert_eq "73 re-running init on an in-progress task resumes (returns the current phase, not the first)" "GREEN" "$(json_field "$out" phase)"
assert_contains "74 re-running init does not reset Current Phase in the state file" "$(cat "$SCR15/.llm/workflow-state.md")" "**Current Phase:** GREEN"

echo
echo "Tier 8 - the gate fails closed (verdicts, phase order, malformed input)"

# Drives a fresh scratch repo up to (not past) the named software phase.
drive_to() {
  local dir="$1" stop="$2" p
  wf "$dir" init --task g1 --pipeline software >/dev/null
  for p in SPEC_REVIEW_GATE RED GREEN REFACTOR AUDIT SECURITY DOCUMENT RUN; do
    [ "$p" = "$stop" ] && return 0
    if [ "$p" = RUN ]; then wf "$dir" run >/dev/null; continue; fi
    wf "$dir" gate --phase "$p" --verdict done >/dev/null
  done
}

SCR16="$(mktemp -d)"; new_scratch "$SCR16"
drive_to "$SCR16" VERIFY
out=$(wf "$SCR16" gate --phase VERIFY --verdict FAIL)
assert_eq "75 verdict FAIL without a --reason never advances" "FAIL" "$(json_field "$out" result)"
assert_eq "76 verdict FAIL never returns onPass=open-pr" "null" "$(json_field "$out" onPass)"
assert_contains "77 verdict FAIL is recorded under Blocking Issues" "$(cat "$SCR16/.llm/workflow-state.md")" "**[VERIFY]** verdict-fail"
out=$(wf "$SCR16" next)
assert_contains "78 VERIFY is still pending after verdict FAIL" "$out" '"phase":"VERIFY"'
out=$(wf "$SCR16" gate --phase VERIFY --verdict BLOCKED)
assert_eq "79 verdict BLOCKED without a --reason pauses" "PAUSE" "$(json_field "$out" result)"
out=$(wf "$SCR16" gate --phase VERIFY --verdict fail --reason fail)
assert_eq "80 verdicts are case-insensitive and a pauseWhen reason still pauses" "PAUSE" "$(json_field "$out" result)"
out=$(wf "$SCR16" gate --phase VERIFY --verdict looks-good 2>&1); code=$?
assert_eq "81 an unrecognized --verdict is rejected" "1" "$code"
out=$(wf "$SCR16" gate --phase VERIFY --verdict PASS --reason critical-finding 2>&1); code=$?
assert_eq "82 a reason the phase does not list is rejected, not ignored" "1" "$code"
out=$(wf "$SCR16" gate --phase VERIFY --verdict PASS --actual 10 2>&1); code=$?
assert_eq "83 --actual without --target is rejected, not ignored" "1" "$code"
out=$(wf "$SCR16" gate --phase VERIFY --verdict PASS --actual unknown --target 80 2>&1); code=$?
assert_eq "84 a non-numeric threshold is rejected" "1" "$code"
out=$(wf "$SCR16" gate --phase VERIFY --verdict PASS)
assert_eq "85 VERIFY still passes once the verdict is PASS" "open-pr" "$(json_field "$out" onPass)"
out=$(wf "$SCR16" gate --phase VERIFY --verdict PASS --pipeline software 2>&1); code=$?
assert_eq "86 gating a finished pipeline is rejected" "1" "$code"

SCR17="$(mktemp -d)"; new_scratch "$SCR17"
drive_to "$SCR17" RED
out=$(wf "$SCR17" gate --phase VERIFY --verdict PASS 2>&1); code=$?
assert_eq "87 gating a later phase out of order is rejected" "1" "$code"
assert_contains "88 an out-of-order gate leaves Current Phase alone" "$(cat "$SCR17/.llm/workflow-state.md")" "**Current Phase:** RED"

SCR18="$(mktemp -d)"; new_scratch "$SCR18"
drive_to "$SCR18" AUDIT
out=$(wf "$SCR18" gate --phase SECURITY --verdict CLEAR); code=$?
assert_eq "89 parallel phases may gate in either order" "0" "$code"
out=$(wf "$SCR18" gate --phase SECURITY --verdict FAIL 2>&1); code=$?
assert_eq "90 re-gating a phase that already passed is rejected" "1" "$code"

echo
echo "Tier 9 - check, run, demos and stubs"

# task_file <dir> <status of s1> <demo of s1> <demo of s2>; an empty demo omits the field.
task_file() {
  local n demo status
  : > "$1/.llm/tasks.md"
  for n in 1 2; do
    if [ "$n" = 1 ]; then status="$2"; demo="$3"; else status="ready"; demo="$4"; fi
    printf -- '- [ ] s%s Slice\n\n```yaml\nid: "s%s"\ntitle: "Slice"\nissue: "#1%s"\ndeps: []\nstatus: %s\ndomain: backend\n' "$n" "$n" "$n" "$status" >> "$1/.llm/tasks.md"
    [ -z "$demo" ] || printf 'demo: "%s"\n' "$demo" >> "$1/.llm/tasks.md"
    printf '```\n\n' >> "$1/.llm/tasks.md"
  done
}
at_run() {  # drives task $2 to RUN on its own branch
  local p
  wf "$1" init --task "$2" --pipeline software >/dev/null
  for p in SPEC_REVIEW_GATE RED GREEN REFACTOR AUDIT SECURITY DOCUMENT; do wf "$1" gate --phase "$p" --verdict done >/dev/null; done
}

SCR20="$(mktemp -d)"; new_scratch "$SCR20"
out=$(wf "$SCR20" check); code=$?
assert_eq "91 check passes and exits 0 when every command does" "0 PASS 2" "$code $(json_field "$out" result) $(json_field "$out" steps)"
out=$(wf "$SCR20" check --fast)
assert_eq "92 check --fast runs only checks.fast" "1" "$(json_field "$out" steps)"
good_config "$SCR20" "" "git no-such-command"
out=$(wf "$SCR20" check); code=$?
assert_eq "93 one failing command fails check" "1 FAIL" "$code $(json_field "$out" result)"
assert_contains "94 check names what failed" "$out" '"failed":["test"]'
assert_contains "95 check keeps the failing command's output" "$(cat "$SCR20/.llm/check/test.log")" "no-such-command"
sed -i 's/full: .*/full: [build, lint]/' "$SCR20/.tech-decisions.yml"
out=$(wf "$SCR20" check); code=$?
assert_contains "96 a listed check with no command fails instead of being skipped" "$code $out" '"failed":["lint"]'
sed -i 's/full: .*/full: []/' "$SCR20/.tech-decisions.yml"
out=$(wf "$SCR20" check); code=$?
assert_eq "97 an empty check list is an error, not a pass" "1" "$code"
rm "$SCR20/.tech-decisions.yml"
out=$(wf "$SCR20" check); code=$?
assert_eq "98 check without .tech-decisions.yml fails" "1 FAIL" "$code $(json_field "$out" result)"
good_config "$SCR20"
mkdir -p "$SCR20/deep/er"; : > "$SCR20/deep/er/x.nomatch"
out=$(wf "$SCR20" check)
assert_eq "99 toolchain detection finds a match in a subfolder" "other" "$(json_field "$out" toolchain)"

SCRM="$(mktemp -d)"; new_scratch "$SCRM"
cat > "$SCRM/.tech-decisions.yml" <<'TD'
toolchains:
  default: fallback
  detect:
    - if_exists: "*.csproj|*.sln"
      toolchain: dotnet
    - if_exists: "package.json"
      toolchain: typescript
TD
mkdir -p "$SCRM/src/Api" "$SCRM/web/[id]" "$SCRM/.llm"
: > "$SCRM/App.sln"; : > "$SCRM/src/Api/Api.csproj"; : > "$SCRM/web/package.json"; : > "$SCRM/web/[id]/package.json"
cat > "$SCRM/.llm/tasks.md" <<'TASKS'
```yaml
id: "1.0"
paths: ["web/src/new.ts", "src/Api/"]
```
```yaml
id: "2.0"
```
TASKS
out=$(wf "$SCRM" toolchain --path web/src/new.ts)
assert_eq "M1 the nearest manifest wins over the root's" \
  '{"toolchains":[{"toolchain":"typescript","directories":["web"],"paths":["web/src/new.ts"]}]}' "$out"
out=$(wf "$SCRM" toolchain --task 1.0)
assert_eq "M2 a task across two stacks gets both" \
  '{"toolchains":[{"toolchain":"typescript","directories":["web"],"paths":["web/src/new.ts"]},{"toolchain":"dotnet","directories":["src/Api"],"paths":["src/Api/"]}]}' "$out"
out=$(wf "$SCRM" toolchain --task 2.0)
assert_eq "M3 a task without paths gets the repository's toolchain and says so" \
  '{"toolchains":[{"toolchain":"dotnet","directories":["."],"paths":[]}],"reason":"no-paths"}' "$out"
out=$(wf "$SCRM" toolchain --path 'web/[id]/a.ts')
assert_contains "M4 a folder name is not read as a pattern" "$out" '"directories":["web/[id]"]'
out=$(wf "$SCRM" toolchain --path docs/readme.md)
assert_contains "M5 a path with no manifest above it but the root's" "$out" '"toolchain":"dotnet","directories":["."]'
rm "$SCRM/App.sln"
out=$(wf "$SCRM" toolchain --path docs/readme.md)
assert_contains "M6 without a root manifest the repository's toolchain is used" "$out" '"toolchain":"dotnet","directories":["."]'
rm -rf "$SCRM"

# Each command succeeds only in the folder that holds its file.
SCRS="$(mktemp -d)"; new_scratch "$SCRS"
stacks_config() {
  cat > "$SCRS/.tech-decisions.yml" <<TD
toolchains:
  default: null
  ignore: [${1:-}]
  detect:
    - if_exists: "*.csproj|*.sln"
      toolchain: dotnet
    - if_exists: "package.json"
      toolchain: typescript
  dotnet:
    build: "git hash-object root.txt"
    test: "git --version"
  typescript:
    build: "git hash-object web.txt"
checks:
  fast: [build]
  full: [build, test]
TD
}
stacks_config
mkdir -p "$SCRS/src/Api" "$SCRS/web"
: > "$SCRS/App.sln"; : > "$SCRS/root.txt"; : > "$SCRS/src/Api/Api.csproj"; : > "$SCRS/web/package.json"; : > "$SCRS/web/web.txt"
out=$(wf "$SCRS" check --fast)
assert_eq "S1 check runs every stack, in its own folder, and a nested project once" "PASS dotnet,typescript 2" \
  "$(json_field "$out" result) $(printf '%s' "$out" | sed -E 's/.*"toolchain":"([^"]*)".*/\1/') $(json_field "$out" steps)"
rm "$SCRS/web/web.txt"
out=$(wf "$SCRS" check --fast)
assert_contains "S2 a failure names the stack" "$out" '"failed":["build-typescript-web"]'
out=$(wf "$SCRS" doctor)
assert_contains "S3 doctor wants every stack's commands" "$out" '"failed":["checks"'
stacks_config '"web/**"'
out=$(wf "$SCRS" check)
assert_eq "S4 an ignored manifest is no stack" "PASS dotnet 2" \
  "$(json_field "$out" result) $(json_field "$out" toolchain) $(json_field "$out" steps)"
rm -rf "$SCRS"

SCR21="$(mktemp -d)"; new_scratch "$SCR21"
at_run "$SCR21" s1
out=$(wf "$SCR21" gate --phase RUN --verdict PASS); code=$?
assert_eq "100 no verdict can gate RUN" "1" "$code"
good_config "$SCR21" "git no-such-command"
out=$(wf "$SCR21" run); code=$?
assert_eq "101 a failing smoke command fails RUN" "1 FAIL" "$code $(json_field "$out" result)"
assert_contains "102 RUN is still due after a failure" "$(wf "$SCR21" next)" '"phase":"RUN"'
sed -i 's/smoke: .*/smoke: null/' "$SCR21/.tech-decisions.yml"
out=$(wf "$SCR21" run); code=$?
assert_eq "103 RUN pauses when neither smoke nor not_runnable is set" "1 PAUSE run-not-configured" "$code $(json_field "$out" result) $(json_field "$out" reason)"
sed -i 's/not_runnable: .*/not_runnable: "a library"/' "$SCR21/.tech-decisions.yml"
task_file "$SCR21" ready "" "git --version"
out=$(wf "$SCR21" run)
assert_contains "104 a slice without a demo fails RUN" "$out" '"failed":["demo-s1"]'
task_file "$SCR21" ready "git --version" "git no-such-command"
out=$(wf "$SCR21" run); code=$?
assert_eq "105 not_runnable skips smoke only, and later slices' demos are not run" "0 ADVANCE 4" "$code $(json_field "$out" result) $(json_field "$out" steps)"
assert_contains "106 the skipped smoke is recorded" "$(cat "$SCR21/.llm/workflow-state.md")" "smoke skipped (run.not_runnable)"
out=$(wf "$SCR21" run); code=$?
assert_eq "107 run outside an engine phase is rejected" "1" "$code"

SCR22="$(mktemp -d)"; new_scratch "$SCR22"
at_run "$SCR22" s2
task_file "$SCR22" done "git no-such-command" "git --version"
out=$(wf "$SCR22" run)
assert_contains "108 a broken demo from an earlier slice fails RUN" "$out" '"failed":["demo-s1"]'
task_file "$SCR22" done "git status" "git --version"
mkdir -p "$SCR22/src" "$SCR22/tests"
echo 'throw new NotImplementedException();' > "$SCR22/src/a.cs"
out=$(wf "$SCR22" run)
assert_contains "109 a stub with no owner fails RUN" "$out" '"failed":["stubs"]'
assert_contains "110 the stub log gives the location" "$(cat "$SCR22/.llm/run/stubs.log")" "src/a.cs:1: no owner"
echo 'throw new NotImplementedException(); // STUB(#12)' > "$SCR22/src/a.cs"
out=$(wf "$SCR22" run)
assert_contains "111 a stub owned by the task being finished fails RUN" "$out" '"failed":["stubs"]'
echo 'throw new NotImplementedException(); // STUB(s2)' > "$SCR22/src/a.cs"
out=$(wf "$SCR22" run)
assert_contains "112 a stub that names a task id instead of an issue fails RUN" "$out" '"failed":["stubs"]'
printf '// STUB(PROJ-13): returned later\nthrow new NotImplementedException();\n' > "$SCR22/src/a.cs"
printf -- '- [ ] s3 Later\n\n```yaml\nid: "s3"\ntitle: "Later"\nissue: PROJ-13\ndeps: []\nstatus: ready\ndomain: backend\ndemo: "git --version"\n```\n' >> "$SCR22/.llm/tasks.md"
echo 'Assert.Throws<NotImplementedException>();' > "$SCR22/tests/a.cs"
out=$(wf "$SCR22" run); code=$?
assert_eq "113 a stub owned by an open task passes (marker on the line above, tests ignored)" "0 ADVANCE" "$code $(json_field "$out" result)"
out=$(wf "$SCR22" run --release)
assert_contains "114 release fails on the stub and on open tasks" "$out" '"failed":["stubs","security-controls","task-s2","task-s3"]'
rm "$SCR22/src/a.cs"
echo '| CTRL-01 | Deny by default | implemented | src/auth.cs |' > "$SCR22/docs/spec/security-controls.md"
sed -i 's/^status: ready/status: done/' "$SCR22/.llm/tasks.md"
out=$(wf "$SCR22" run --release); code=$?
assert_eq "115 release passes with every task done and no stubs" "0 PASS" "$code $(json_field "$out" result)"
rm "$SCR22/.llm/tasks.md"
out=$(wf "$SCR22" run --release); code=$?
assert_eq "116 release without structured tasks fails" "1 FAIL" "$code $(json_field "$out" result)"

SCR23="$(mktemp -d)"; new_scratch "$SCR23"
drive_to "$SCR23" VERIFY
wf "$SCR23" gate --phase VERIFY --verdict PASS >/dev/null
printf -- '- [ ] g1 Slice\n  - [x] 1.1 Built\n  - [ ] 1.2 Wired in\n- [ ] g2 Other\n  - [ ] 2.1 Later\n' > "$SCR23/.llm/tasks.md"
out=$(wf "$SCR23" complete --task g1); code=$?
assert_eq "117 complete refuses a task with unticked items" "1" "$code"
assert_contains "118 complete names the unticked items of that task only" "$out" "unticked items: 1.2\""
sed -i 's/\[ \] 1.2/[x] 1.2/' "$SCR23/.llm/tasks.md"
out=$(wf "$SCR23" complete --task g1)
assert_eq "119 complete succeeds once they are ticked" "true" "$(json_field "$out" taskMarked)"

SCR24="$(mktemp -d)"; new_scratch "$SCR24"
at_run "$SCR24" s1
echo 'while true; do sleep 1; done' > "$SCR24/hang.sh"
good_config "$SCR24" "bash hang.sh"
echo '  timeout_seconds: 1' >> "$SCR24/.tech-decisions.yml"
out=$(wf "$SCR24" run); code=$?
assert_eq "120 a smoke command that never ends is stopped and fails" "1 FAIL" "$code $(json_field "$out" result)"

SCR25="$(mktemp -d)"; new_scratch "$SCR25"
out=$(wf "$SCR25" next)
assert_contains "121 an error raised inside a captured call still reaches stdout" "$out" "no active task"

echo
echo "Tier 10 - external claims"

# claim_file <dir> <status> [extra yaml lines]
claim_file() {
  printf '### EXT-0001\n\n```yaml\nid: EXT-0001\nmodule: poller\nclaim: "Newest first unless order=asc is sent"\nstatus: %s\n%b```\n' "$2" "${3:-}" > "$1/docs/spec/assumptions.md"
}
SOURCED='source: https://example.com/docs\nversion: 2022-11-28\nchecked: 2026-01-15\n'

SCR26="$(mktemp -d)"; new_scratch "$SCR26"
claim_file "$SCR26" verified "$SOURCED"
out=$(wf "$SCR26" context --module poller)
assert_contains "122 context returns the module's external claims" "$out" '"external":[{"id":"EXT-0001","claim":"Newest first unless order=asc is sent","status":"verified","source":"https://example.com/docs","version":"2022-11-28","checked":"2026-01-15"}]'
assert_contains "123 context leaves out other modules' claims" "$(wf "$SCR26" context --module other)" '"external":[]'
at_run "$SCR26" s1
task_file "$SCR26" ready "git --version" "git --version"
sed -i '0,/^demo:.*/s//&\nexternalRefs: ["EXT-0001", "EXT-0002"]/' "$SCR26/.llm/tasks.md"
out=$(wf "$SCR26" run)
assert_contains "124 a task that references a missing claim fails RUN" "$out" '"failed":["external-claims"]'
assert_contains "125 the log names the missing claim" "$(cat "$SCR26/.llm/run/external-claims.log")" "EXT-0002: referenced by a task"
sed -i 's/, "EXT-0002"//' "$SCR26/.llm/tasks.md"
claim_file "$SCR26" verified
out=$(wf "$SCR26" run)
assert_contains "126 verified without a source fails RUN" "$out" '"failed":["external-claims"]'
claim_file "$SCR26" contradicted "$SOURCED"
out=$(wf "$SCR26" run)
assert_contains "127 a contradicted claim fails RUN" "$out" '"failed":["external-claims"]'
claim_file "$SCR26" probably "$SOURCED"
out=$(wf "$SCR26" run)
assert_contains "128 an unknown status fails RUN" "$out" '"failed":["external-claims"]'
claim_file "$SCR26" assumed
out=$(wf "$SCR26" run); code=$?
assert_eq "129 an assumed claim does not fail RUN" "0 ADVANCE" "$code $(json_field "$out" result)"
assert_contains "130 but it is reported" "$out" '"assumed":["EXT-0001"]'
assert_contains "131 and recorded in the state file" "$(cat "$SCR26/.llm/workflow-state.md")" "unverified claims: EXT-0001"

SCR27="$(mktemp -d)"; new_scratch "$SCR27"
wf "$SCR27" init --task f1 --pipeline software >/dev/null
printf '## Verdict\nCLEAR\n' > "$SCR27/.llm/spec-review/2020-01-01-x.md"
touch -d '2020-01-01' "$SCR27/.llm/spec-review/2020-01-01-x.md"
claim_file "$SCR27" assumed
(cd "$SCR27" && git add docs && git commit -qm claims)
assert_contains "132 recording a claim does not make the spec review stale" "$(wf "$SCR27" next)" '"phase":"RED"'
SCR28="$(mktemp -d)"; new_scratch "$SCR28"
wf "$SCR28" init --task f2 --pipeline software >/dev/null
printf '## Verdict\nCLEAR\n' > "$SCR28/.llm/spec-review/2020-01-01-x.md"
touch -d '2020-01-01' "$SCR28/.llm/spec-review/2020-01-01-x.md"
echo x > "$SCR28/docs/spec/architecture.md"
(cd "$SCR28" && git add docs && git commit -qm spec)
assert_contains "133 any other spec change still does" "$(wf "$SCR28" next)" '"phase":"SPEC_REVIEW_GATE"'

echo
echo "Tier 11 - security controls"

control() { printf '| ID | Control | Status | Evidence |\n|---|---|---|---|\n| CTRL-01 | Deny by default | %s | %s |\n' "$2" "$3" > "$1/docs/spec/security-controls.md"; }
SCR29="$(mktemp -d)"; new_scratch "$SCR29"
at_run "$SCR29" s1
task_file "$SCR29" ready "git --version" "git --version"
control "$SCR29" "planned (#11)" ""
out=$(wf "$SCR29" run)
assert_contains "134 a control planned for the task being finished fails RUN" "$out" '"failed":["security-controls"]'
control "$SCR29" "planned (s2)" ""
out=$(wf "$SCR29" run)
assert_contains "135 a control that names a task id instead of an issue fails RUN" "$out" '"failed":["security-controls"]'
control "$SCR29" implemented ""
out=$(wf "$SCR29" run)
assert_contains "136 implemented without evidence fails RUN" "$out" '"failed":["security-controls"]'
control "$SCR29" missing "nothing"
out=$(wf "$SCR29" run)
assert_contains "137 a missing control fails RUN" "$out" '"failed":["security-controls"]'
assert_contains "138 the log names the control" "$(cat "$SCR29/.llm/run/security-controls.log")" "CTRL-01: status 'missing'"
control "$SCR29" "planned (#12)" ""
out=$(wf "$SCR29" run --release)
assert_contains "139 a planned control fails a release" "$out" '"failed":["security-controls",'
out=$(wf "$SCR29" run); code=$?
assert_eq "140 a control planned for an open task passes RUN" "0 ADVANCE" "$code $(json_field "$out" result)"

echo
echo "Tier 12 - doctor"

SCR30="$(mktemp -d)"; new_scratch "$SCR30"; DOC_DIR="$SCR30"
doctor() { DOC_ERR=$(cd "$DOC_DIR" && bash tools/workflow/workflow.sh doctor "$@" 2>&1 >"$DOC_DIR/.llm/doctor.out"); DOC_CODE=$?; DOC_OUT=$(cat "$DOC_DIR/.llm/doctor.out"); }
wf_file() { mkdir -p "$DOC_DIR/.github/workflows"; printf '%b' "$2" > "$DOC_DIR/.github/workflows/$1"; }
ci_file() { wf_file ci.yml "$1"; }
rm "$SCR30/.workflow-version"
doctor
assert_eq "141 no CI configuration fails, and so does no version file" '1 {"result":"FAIL","failed":["engine","ci"],"warnings":[]}' "$DOC_CODE $DOC_OUT"
echo latest > "$SCR30/.workflow-version"
doctor
assert_contains "141a a version file that names no release fails" "$DOC_ERR" "FAIL  engine: .workflow-version must hold one release"
printf 'v1.2.3\r\n' > "$SCR30/.workflow-version"
ci_file 'steps:\n  - run: make test\n  # bash tools/workflow/workflow.sh check\n'
doctor
assert_eq "142 CI that only mentions the check in a comment fails" '1 {"result":"FAIL","failed":["ci"],"warnings":[]}' "$DOC_CODE $DOC_OUT"
ci_file 'steps:\n  - run: bash tools/workflow/workflow.sh check\n'
doctor
assert_eq "143 a healthy repository is OK" '0 {"result":"OK","failed":[],"warnings":[]}' "$DOC_CODE $DOC_OUT"
ci_file 'steps:\n  - run: bash tools/workflow/workflow.sh check || true\n'
doctor
assert_contains "144 CI that ignores the result fails" "$DOC_ERR" "ci.yml ignores the result"
ci_file 'steps:\n  - run: bash tools/workflow/workflow.sh check\n    continue-on-error: true\n'
doctor
assert_eq "145 continue-on-error warns" '0 {"result":"WARN","failed":[],"warnings":["ci"]}' "$DOC_CODE $DOC_OUT"
ci_file 'steps:\n  - run: bash tools/workflow/workflow.sh check --fast\n'
doctor
assert_contains "146 CI that only runs the fast check warns" "$DOC_ERR" "CI only runs check --fast"
ci_file 'steps:\n  - run: bash tools/workflow/workflow.sh check\n'
echo "# edited" >> "$SCR30/tools/workflow/workflow.sh"
doctor
assert_eq "147 a script that isn't the engine's warns" '0 {"result":"WARN","failed":[],"warnings":["engine"]}' "$DOC_CODE $DOC_OUT"
assert_contains "147a doctor says which engine ran" "$DOC_ERR" "workflow: engine $REPO_ROOT"
assert_contains "147b and that the repository has its own pipeline" "$DOC_ERR" "runs the application (this repository's own workflow/pipelines.yml)"
cp "$SHIM_DIR/workflow.sh" "$SCR30/tools/workflow/workflow.sh"
sed -i 's/agent: "engine"/agent: "Coder"/' "$SCR30/workflow/pipelines.yml"
sed -i 's/smoke: .*/smoke: null/; s/^  full: .*/  full: [build, lint]/' "$SCR30/.tech-decisions.yml"
mkdir -p "$SCR30/.githooks"; echo x > "$SCR30/.githooks/pre-commit"
doctor
assert_eq "148 no RUN phase, no smoke, a check without a command, hooks off" '1 {"result":"FAIL","failed":["checks"],"warnings":["pipeline","run","hooks"]}' "$DOC_CODE $DOC_OUT"
FAKE_BIN="$(mktemp -d)"
cat > "$FAKE_BIN/gh" <<'GH'
#!/bin/sh
case "$*" in
  "repo view"*) echo "o/r main" ;;
  *rules/branches*) [ "$FAKE_GH" != unreadable ] || exit 1; [ "$FAKE_GH" != required ] || echo "build"; [ "$FAKE_GH" != result ] || echo "CI result" ;;
  *) echo "" ;;
esac
GH
chmod +x "$FAKE_BIN/gh"
gh_case() { DOC_ERR=$(cd "$DOC_DIR" && PATH="$FAKE_BIN:$PATH" FAKE_GH="$1" bash tools/workflow/workflow.sh doctor --remote 2>&1 >/dev/null); }
gh_case required; assert_contains "149 --remote names the required checks" "$DOC_ERR" "OK    merge: merging into main requires: build."
gh_case none; assert_contains "150 no required check fails" "$DOC_ERR" "FAIL  merge: no check is required"
gh_case unreadable; assert_contains "151 unreadable rules only warn" "$DOC_ERR" "WARN  merge: could not read which checks"

# A repository that names the workflow and the job reporting CI, instead of a
# job that calls `workflow check` (issue #85). None of these pr.yml files
# mentions `workflow check`: not having to is the point.
SCR32="$(mktemp -d)"; new_scratch "$SCR32"; DOC_DIR="$SCR32"
# $1 replaces the result job's `if:` line, $2 its `needs:` line, $3 adds a line
# to the lint job. The defaults live in variables because a `${{ }}` expression
# cannot be written inside a `${1:-...}` default.
PR_IF='    if: ${{ always() }}\n'
PR_NEEDS='    needs: [lint, test]\n'
pr_yml() {
  wf_file pr.yml "name: PR\njobs:\n  lint:\n    runs-on: ubuntu-latest\n${3-}    steps:\n      - run: make lint\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make test\n  ci-result:\n    name: CI result\n${1:-$PR_IF}${2:-$PR_NEEDS}    steps:\n      - if: contains(needs.*.result, 'failure')\n        run: exit 1\n"
}
# Appends the ci: block; no arguments leaves it out. good_config rewrites the
# file first, so each case starts from the same settings.
name_ci() {
  good_config "$SCR32"
  [ $# -gt 0 ] || return 0
  printf 'ci:\n  workflow: "%s"\n  result_job: %s\n' "${1:-.github/workflows/pr.yml}" "${2-ci-result}" >> "$SCR32/.tech-decisions.yml"
}
pr_yml; name_ci ""
doctor
assert_eq "152 a named result job is OK with no workflow check anywhere in CI" '0 {"result":"OK","failed":[],"warnings":[]}' "$DOC_CODE $DOC_OUT"
assert_contains "153 the OK names the job and says what doctor cannot see" "$DOC_ERR" \
  "OK    ci: CI result comes from ci-result in pr.yml; make sure its jobs cover checks.full"
name_ci ".github/workflows/absent.yml"
doctor
assert_contains "154 a workflow that does not exist fails" "$DOC_ERR" "ci.workflow names .github/workflows/absent.yml, which does not exist"
name_ci "" gate
doctor
assert_contains "155 a result job not in the workflow fails, and names the jobs there" "$DOC_ERR" \
  "pr.yml has no job gate; it has: lint, test, ci-result"
name_ci ""
pr_yml "    if: \${{ github.event_name == 'push' }}\n"
doctor
assert_contains "156 a result job without if: always() fails" "$DOC_ERR" "ci-result in .github/workflows/pr.yml has no 'if: always()'"
pr_yml "" "    needs:\n      - test\n"
doctor
assert_contains "157 a needs that leaves a job out fails, and names it" "$DOC_ERR" "does not need: lint;"
pr_yml "" "" "    continue-on-error: true\n"
doctor
assert_eq "158 continue-on-error in the named workflow warns" '0 {"result":"WARN","failed":[],"warnings":["ci"]}' "$DOC_CODE $DOC_OUT"
pr_yml
name_ci "" null
doctor
assert_contains "159 only one of the two settings fails" "$DOC_ERR" "set both ci.workflow and ci.result_job"
name_ci
doctor
assert_contains "160 without the settings doctor still looks for workflow check" "$DOC_ERR" "FAIL  ci: CI does not run the workflow's checks"
name_ci ""
gh_case result
assert_contains "161 --remote accepts the result job under its display name" "$DOC_ERR" \
  "OK    merge: merging into main requires: CI result, which includes the result job ci-result"
gh_case required
assert_contains "162 --remote fails when the result job is not required" "$DOC_ERR" \
  "FAIL  merge: merging into main requires: build, but not the result job ci-result"
DOC_DIR="$SCR30"

echo
echo "Tier 13 - large pipeline files"
# More text than a pipe holds: a lookup that stops reading early must not fail.
SCR31="$(mktemp -d)"; new_scratch "$SCR31"
awk '/^  infrastructure:/ { for (i = 0; i < 4000; i++) print "    # padding padding padding padding padding padding" } { print }' \
  "$PIPELINES_YML" > "$SCR31/workflow/pipelines.yml"
wf "$SCR31" init --task big --pipeline software >/dev/null
out=$(wf "$SCR31" gate --phase SPEC_REVIEW_GATE --verdict CLEAR)
assert_eq "163 a pipeline longer than a pipe buffer still works" "RED" "$(json_field "$out" nextPhase)"

echo
echo "Tier 14 - check --only and the assertion-coverage gate"
SCR32="$(mktemp -d)"; new_scratch "$SCR32"
GATE=spec/assertion-coverage
# only <names> [more args]: sets out, code and the gate's log.
only() { out=$(wf "$SCR32" check --only "$@"); code=$?; LOG=$(cat "$SCR32/.llm/check/spec-assertion-coverage.log" 2>/dev/null); }
# assertion <id> <module> [extra yaml line]
assertion() {
  printf '### %s: x\n\n```yaml\nid: %s\nmodule: %s\n%s\n```\n\n' "$1" "$1" "$2" "${3:-}" >> "$SCR32/docs/spec/assertions.md"
}
commit32() { (cd "$SCR32" && git add -A && git commit -q -m "$1"); }

only build,test
assert_eq "164 --only runs the named checks" "PASS|only|2" "$(json_field "$out" result)|$(json_field "$out" mode)|$(json_field "$out" steps)"
only lint
assert_contains "165 --only fails a named check without a command" "$out" '"failed":["lint"]'
out=$(wf "$SCR32" check --only build --fast)
assert_contains "166 --only and --fast are refused together" "$out" "use --only or --fast"
out=$(wf "$SCR32" check --base main)
assert_contains "167 --base needs --only" "$out" "--base only applies to --only"
out=$(wf "$SCR32" check --only spec/nothing)
assert_contains "168 an unknown gate is refused" "$out" "unknown check or gate spec/nothing"
only "$GATE"
assert_eq "169 the gate fails without assertions.md" "FAIL|1" "$(json_field "$out" result)|$code"

mkdir -p "$SCR32/tests" "$SCR32/src/auth"
assertion ASSERT-0001 auth
assertion ASSERT-0002 billing
echo 'def test_assert_0001_locks(): pass' > "$SCR32/tests/test_a.py"
echo 'ASSERT-0002 is handled here' > "$SCR32/src/auth/a.txt"
only "$GATE"
assert_eq "170 an assertion named only outside test files fails" "FAIL" "$(json_field "$out" result)"
assert_contains "171 the log names the assertion" "$LOG" "ASSERT-0002 (module: billing): no test names it"
printf '# ASSERT-0002\n// assert_0002\n' >> "$SCR32/tests/test_a.py"
only "$GATE"
assert_eq "172 a comment does not count" "FAIL" "$(json_field "$out" result)"
echo 'def test_assert_0002_bills(): pass' >> "$SCR32/tests/test_a.py"
only "$GATE"
assert_eq "173 the gate passes when tests name every assertion" "PASS|0" "$(json_field "$out" result)|$code"
printf 'a\0b\nassert_0002\n' > "$SCR32/tests/fixture.bin"
err=$(cd "$SCR32" && bash tools/workflow/workflow.sh check --only "$GATE" 2>&1 >/dev/null | grep -v "^workflow: engine ")
assert_eq "173b a binary file among the tests makes no noise" "PASS  spec/assertion-coverage" "$err"
rm "$SCR32/tests/fixture.bin"
assertion ASSERT-0003 auth "status: deprecated"
only "$GATE,build"
assert_eq "174 a deprecated assertion is skipped; checks and gates combine" "PASS|2" "$(json_field "$out" result)|$(json_field "$out" steps)"
printf '### ASSERT-0004: prose only\n\n' >> "$SCR32/docs/spec/assertions.md"
only "$GATE"
assert_contains "175 a heading without a yaml block fails" "$LOG" "ASSERT-0004: no yaml block"
sed -i '/ASSERT-0004/d' "$SCR32/docs/spec/assertions.md"

assertion ASSERT-0005 auth
printf 'gates:\n  required: [%s]\nmodules:\n  auth: ["src/auth/**"]\n' "$GATE" >> "$SCR32/.tech-decisions.yml"
rm "$SCR32/src/auth/a.txt"
commit32 spec
(cd "$SCR32" && git switch -q -c feature)
only "$GATE" --base main
assert_eq "176 a mapped module that did not change is skipped" "PASS" "$(json_field "$out" result)"
only "$GATE"
assert_contains "177 mapped modules need a base branch" "$LOG" "no base branch"
only "$GATE" --base nowhere
assert_contains "178 an unknown base fails" "$LOG" "fetch-depth: 0"
echo x > "$SCR32/src/auth/b.txt"
only "$GATE" --base main
assert_contains "179 an uncommitted change to a mapped module counts" "$LOG" "ASSERT-0005 (module: auth)"
commit32 auth
(cd "$SCR32" && git update-ref refs/remotes/origin/main main)
out=$(cd "$SCR32" && GITHUB_BASE_REF=main bash tools/workflow/workflow.sh check --only "$GATE" 2>/dev/null)
assert_eq "180 the pull request's base branch is used" "FAIL" "$(json_field "$out" result)"
(cd "$SCR32" && git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main)
only "$GATE"
assert_contains "181 origin/HEAD is the fallback base" "$LOG" "ASSERT-0005 (module: auth)"
sed -i 's|  auth: \["src/auth/\*\*"\]|  auth:\n    - "src/other/**"|' "$SCR32/.tech-decisions.yml"
only "$GATE"
assert_eq "256 a module mapped with a block list is read" "PASS" "$(json_field "$out" result)"
sed -i 's|^    - "src/other/\*\*"$|    - ["src/other/**"]|' "$SCR32/.tech-decisions.yml"
only "$GATE"
assert_eq "182 a module mapped in a form that can't be read is still checked" "FAIL" "$(json_field "$out" result)"
mkdir -p "$SCR32/checks"
echo 'assert_0005' > "$SCR32/checks/a.py"
only "$GATE"
assert_eq "183 a folder outside test_paths is not a test" "FAIL" "$(json_field "$out" result)"
sed -i 's|^  fake:$|  fake:\n    test_paths: ["checks/"]|' "$SCR32/.tech-decisions.yml"
only "$GATE"
assert_eq "184 test_paths adds test files" "PASS" "$(json_field "$out" result)"
rm -r "$SCR32/checks"
out=$(wf "$SCR32" check)
assert_eq "185 a plain check runs no gate" "PASS|2" "$(json_field "$out" result)|$(json_field "$out" steps)"

echo
echo "Tier 15 - doctor and required gates"
DOC_DIR="$SCR32"
RUN_ONLY='bash tools/workflow/workflow.sh check --only'
# gates_case <gates.required> <CI run lines...>
gates_case() {
  good_config "$SCR32"
  [ -z "$1" ] || printf 'gates:\n  required: %s\n' "$1" >> "$SCR32/.tech-decisions.yml"
  shift
  mkdir -p "$SCR32/.github/workflows"
  { printf 'jobs:\n  a:\n    steps:\n'; for line in "$@"; do printf '      - run: %s\n' "$line"; done; } > "$SCR32/.github/workflows/ci.yml"
  doctor
}
gates_case "" "bash tools/workflow/workflow.sh check"
assert_eq "186 without required gates doctor says nothing about gates" "" "$(grep ' gates:' <<< "$DOC_ERR")"
gates_case "[$GATE]" "bash tools/workflow/workflow.sh check"
assert_contains "187 a required gate CI does not run fails" "$DOC_ERR" "FAIL  gates: CI does not run $GATE"
gates_case "[$GATE]" "bash tools/workflow/workflow.sh check" "$RUN_ONLY stubs,$GATE --base origin/main"
assert_contains "188 a required gate CI runs passes" "$DOC_ERR" "OK    gates: CI runs every required gate"
gates_case "[$GATE]" "$RUN_ONLY $GATE"
assert_contains "189 check --only does not count as the full check" "$DOC_ERR" "FAIL  ci: CI does not run the workflow's checks"
gates_case "[$GATE]" "$RUN_ONLY $GATE || true"
assert_contains "190 an ignored gate result fails" "$DOC_ERR" "ignores the result of $GATE"
gates_case "[spec/nothing]" "$RUN_ONLY spec/nothing"
assert_contains "191 an unknown required gate fails" "$DOC_ERR" "lists spec/nothing, which is not a gate"
gates_case $'\n    - spec/assertion-coverage' "$RUN_ONLY $GATE"
assert_contains "192 a block list of required gates is read" "$DOC_ERR" "OK    gates: CI runs every required gate"
gates_case $'\n    - spec/nothing' "$RUN_ONLY spec/nothing"
assert_contains "255 and each of its entries is checked" "$DOC_ERR" "lists spec/nothing, which is not a gate"
printf 'jobs:\n  b:\n    steps:\n      - run: %s %s\n' "$RUN_ONLY" "$GATE" > "$SCR32/.github/workflows/other.yml"
good_config "$SCR32"
printf 'gates:\n  required: [%s]\nci:\n  workflow: .github/workflows/ci.yml\n  result_job: a\n' "$GATE" >> "$SCR32/.tech-decisions.yml"
printf 'jobs:\n  a:\n    if: always()\n    steps:\n      - run: true\n' > "$SCR32/.github/workflows/ci.yml"
doctor
assert_contains "193 with ci.workflow the gate must be in that workflow" "$DOC_ERR" "FAIL  gates: CI does not run $GATE"

echo
echo "Tier 16 - traceability and red-green integrity"
SCR33="$(mktemp -d)"; new_scratch "$SCR33"
# gate <gate> [args]: sets out, code and the gate's log.
gate() { out=$(wf "$SCR33" check --only "$@"); code=$?; LOG=$(cat "$SCR33/.llm/check/${1//\//-}.log" 2>/dev/null); }
commit33() { (cd "$SCR33" && git add -A && git commit -q -m "$1"); }
T=spec/traceability; R=test/red-green-integrity
gate "$T"
assert_eq "194 traceability fails without assertions.md" "FAIL" "$(json_field "$out" result)"
mkdir -p "$SCR33/tests" "$SCR33/src"
echo '**Assertion RCA-001: another format**' > "$SCR33/docs/spec/assertions.md"
gate "$T"
assert_contains "194b traceability fails when no assertion can be read" "$LOG" "has no assertions"
printf '```yaml\nid: ASSERT-0001\n```\n```yaml\nid: ASSERT-0002\nstatus: deprecated\n```\n' > "$SCR33/docs/spec/assertions.md"
printf 'def test_assert_0001(): assert_200(r)\n' > "$SCR33/tests/test_a.py"
gate "$T"
assert_eq "195 tests naming real assertions pass; assert_200 is not one" "PASS|0" "$(json_field "$out" result)|$code"
printf 'def test_assert_0002(): pass\ndef test_assert_0009(): pass\n' >> "$SCR33/tests/test_a.py"
gate "$T"
assert_contains "196 a deprecated assertion in a test fails" "$LOG" "ASSERT-0002: named by a test, but deprecated"
assert_contains "197 an unknown assertion in a test fails" "$LOG" "ASSERT-0009: named by a test, but not in"

echo 'x = 1' > "$SCR33/src/a.py"
commit33 "chore: base"
(cd "$SCR33" && git switch -q -c feature)
gate "$R"
assert_contains "198 red-green needs a base" "$LOG" "no base branch"
echo 'def test_b(): pass' > "$SCR33/tests/test_b.py"
commit33 "test: red"
echo 'x = 2' > "$SCR33/src/a.py"
echo 'def test_c(): pass' > "$SCR33/tests/test_c.py"
commit33 "feat: green, with a new test"
gate "$R" --base main
assert_eq "199 code and new tests after a test commit pass" "PASS|0" "$(json_field "$out" result)|$code"
echo '# looser' >> "$SCR33/tests/test_b.py"
commit33 "test(mutation): kill a mutant"
gate "$R" --base main
assert_eq "200 a test(scope): commit may change a test" "PASS" "$(json_field "$out" result)"
echo '# weaker' >> "$SCR33/tests/test_b.py"
commit33 "feat: make it pass"
gate "$R" --base main
assert_eq "201 another commit changing a test fails" "FAIL|1" "$(json_field "$out" result)|$code"
assert_contains "202 the log names the commit and the test" "$LOG" '"feat: make it pass" changes the test tests/test_b.py'
(cd "$SCR33" && git reset -q --hard HEAD~1 && git rm -q tests/test_a.py && git commit -q -m "refactor: tidy")
gate "$R" --base main
assert_contains "203 deleting a test fails" "$LOG" "changes the test tests/test_a.py"
(cd "$SCR33" && git reset -q --hard HEAD~1 && git mv tests/test_b.py src/b.py && git commit -q -m "fix: move")
gate "$R" --base main
assert_contains "204 moving a test away fails" "$LOG" "changes the test tests/test_b.py"
(cd "$SCR33" && git reset -q --hard HEAD~1)
gate "$R" --base main
assert_eq "205 the branch passes again without those commits" "PASS" "$(json_field "$out" result)"

echo
echo "Tier 17 - coverage ratchet and mutation"
SCR34="$(mktemp -d)"; new_scratch "$SCR34"
gate34() { out=$(wf "$SCR34" check --only "$@"); code=$?; LOG=$(cat "$SCR34/.llm/check/${1//\//-}.log" 2>/dev/null); }
C=quality/coverage-ratchet; M=quality/mutation
# cov <file> <line-rate>
cov() { printf '<?xml version="1.0"?>\n<coverage\n  line-rate="%s" version="1">\n<packages/></coverage>\n' "$2" > "$SCR34/$1"; }
mkdir -p "$SCR34/out" "$SCR34/src/safety"
echo 'out/' > "$SCR34/.gitignore"
gate34 "$C"
assert_contains "206 coverage without settings fails" "$LOG" "set gates.coverage.report"
printf 'gates:\n  coverage:\n    report: out/head.xml\n    base_report: out/base.xml\n' >> "$SCR34/.tech-decisions.yml"
cov out/head.xml 0.80
gate34 "$C"
assert_contains "207 a missing base report fails" "$LOG" "out/base.xml does not exist"
cov out/base.xml 0.80
gate34 "$C"
assert_eq "208 equal coverage passes" "PASS|0" "$(json_field "$out" result)|$code"
cov out/head.xml 0.7999
gate34 "$C"
assert_contains "209 lower coverage fails" "$LOG" "coverage went down"
echo '<nothing/>' > "$SCR34/out/head.xml"
gate34 "$C"
assert_contains "210 an unreadable report fails" "$LOG" "no line-rate found"
cov out/head.xml 0.9
(cd "$SCR34" && git add -f out/head.xml && git commit -q -m report)
gate34 "$C"
assert_contains "211 a committed report fails" "$LOG" "is committed"
(cd "$SCR34" && git rm -q --cached out/head.xml && git commit -q -m unreport)

# mutation_config <engine>
mutation_config() {
  good_config "$SCR34"
  sed -i "s|^  fake:\$|  fake:\n    mutation_engine: \"$1\"|" "$SCR34/.tech-decisions.yml"
  cat >> "$SCR34/.tech-decisions.yml" <<TD
gates:
  mutation:
    report: out/mutation.json
mutation_targets:
  $1:
    safety_critical: 90
    domain_logic: 50
criticality:
  safety_critical: ["src/safety/**"]
  domain_logic: []
TD
}
# cargo_report "<file> <summary>"...
cargo_report() {
  local list='{"scenario":"Baseline","summary":"Success"}' item
  for item in "$@"; do list+=",{\"scenario\":{\"Mutant\":{\"file\":\"${item% *}\"}},\"summary\":\"${item#* }\"}"; done
  printf '{"outcomes":[%s]}\n' "$list" > "$SCR34/out/mutation.json"
}
mutation_config cargo-mutants
(cd "$SCR34" && git add -A && git commit -q -m config && git switch -q -c feature)
gate34 "$M" --base main
assert_eq "212 no changed source file passes without a report" "PASS" "$(json_field "$out" result)"
echo 'fn a() {}' > "$SCR34/src/a.rs"
echo 'fn s() {}' > "$SCR34/src/safety/s.rs"
gate34 "$M" --base main
assert_contains "213 changed source without a report fails" "$LOG" "out/mutation.json does not exist"
cargo_report "src/a.rs CaughtMutant" "src/a.rs MissedMutant" "src/a.rs Unviable" "src/safety/s.rs Timeout"
gate34 "$M" --base main
assert_eq "214 scores on target pass" "PASS|0" "$(json_field "$out" result)|$code"
assert_contains "215 the log has a score per class" "$LOG" "domain_logic: 1 of 2 mutants detected, target 50%"
cargo_report "src/a.rs CaughtMutant" "src/safety/s.rs CaughtMutant" "src/safety/s.rs MissedMutant"
gate34 "$M" --base main
assert_contains "216 a class below its target fails" "$LOG" "safety_critical is below its target"
sed -i 's|^  safety_critical: \["src/safety/\*\*"\]$|  safety_critical: [\n    "src/safety/**"\n]|' "$SCR34/.tech-decisions.yml"
gate34 "$M" --base main
assert_contains "253 criticality as brackets over several lines" "$LOG" "safety_critical is below its target"
mutation_config cargo-mutants
sed -i 's|^  safety_critical: \["src/safety/\*\*"\]$|  safety_critical:\n    - "src/safety/**"|' "$SCR34/.tech-decisions.yml"
gate34 "$M" --base main
assert_contains "254 criticality as a block list" "$LOG" "safety_critical is below its target"
cargo_report "src/other.rs CaughtMutant"
gate34 "$M" --base main
assert_contains "217 a report without the changed files fails" "$LOG" "no mutant in any changed source file"
cargo_report "src/a.rs Failure"
gate34 "$M" --base main
assert_eq "218 an unknown mutant result fails" "FAIL" "$(json_field "$out" result)"
printf '{"outcomes":[{"scenario":"Baseline","summary":"Failure"}]}' > "$SCR34/out/mutation.json"
gate34 "$M" --base main
assert_contains "218b a failed unmutated run is named" "$LOG" "unmutated test run failed"
echo '{"modules":[]}' > "$SCR34/out/mutation.json"
gate34 "$M" --base main
assert_contains "219 a report of another shape fails" "$LOG" "can't be read as a cargo-mutants or Stryker report"

mutation_config stryker-js
printf '{"files":{"src/a.js":{"mutants":[{"status":"Killed"},{"status":"NoCoverage"},{"status":"Ignored"}]}}}' > "$SCR34/out/mutation.json"
echo 'x' > "$SCR34/src/a.js"
gate34 "$M" --base main
assert_eq "220 a Stryker report on target passes" "PASS" "$(json_field "$out" result)"
printf '{"projectRoot":"%s","files":{"src/a.js":{"mutants":[{"status":"Survived"}]}}}' "$SCR34" > "$SCR34/out/mutation.json"
gate34 "$M" --base main
assert_contains "221 a surviving mutant under projectRoot counts" "$LOG" "domain_logic is below its target"
mutation_config mystery
gate34 "$M" --base main
assert_contains "222 an unknown engine fails" "$LOG" "mutation_engine must be"

# Two stacks: Rust at the root and TypeScript in web/.
mutation_config cargo-mutants
sed -i 's|    - if_exists: "\*\.nomatch\|nomatch.txt"|    - if_exists: "rs.manifest"\n      toolchain: fake\n    - if_exists: "js.manifest"\n      toolchain: web\n    - if_exists: "*.nomatch\|nomatch.txt"|; s|^  fake:$|  web:\n    mutation_engine: "stryker-js"\n  fake:|; s|    report: out/mutation.json|    report: [out/mutation.json, out/web.json]|; s|^mutation_targets:$|mutation_targets:\n  stryker-js:\n    domain_logic: 50|' "$SCR34/.tech-decisions.yml"
mkdir -p "$SCR34/web"
touch "$SCR34/rs.manifest" "$SCR34/web/js.manifest"
rm "$SCR34/src/a.js"; echo 'x' > "$SCR34/web/b.ts"
cargo_report "src/a.rs CaughtMutant" "src/safety/s.rs CaughtMutant"
gate34 "$M" --base main
assert_contains "222b a changed second language needs its own report" "$LOG" "the stryker-js report has no mutant in any changed source file"
printf '{"files":{"web/b.ts":{"mutants":[{"status":"Survived"}]}}}' > "$SCR34/out/web.json"
gate34 "$M" --base main
assert_contains "222c the second language is scored" "$LOG" "domain_logic: 0 of 1 mutants detected, target 50% (stryker-js)"
printf '{"files":{"web/b.ts":{"mutants":[{"status":"Killed"}]}}}' > "$SCR34/out/web.json"
gate34 "$M" --base main
assert_eq "222d both languages on target pass" "PASS|0" "$(json_field "$out" result)|$code"
rm "$SCR34/web/b.ts" "$SCR34/out/web.json"
gate34 "$M" --base main
assert_eq "222e an unchanged language needs no report" "PASS" "$(json_field "$out" result)"

echo
echo "Tier 18 - security findings"
SCR35="$(mktemp -d)"; new_scratch "$SCR35"
S=security/findings
sec() { out=$(wf "$SCR35" check --only "$S"); code=$?; LOG=$(cat "$SCR35/.llm/check/security-findings.log" 2>/dev/null); }
# sarif <results json> [rule security-severity] [extra run fields]
sarif() {
  printf '{"version":"2.1.0","runs":[{%s"tool":{"driver":{"name":"x","rules":[{"id":"R1","properties":{"security-severity":"%s"}},{"id":"R2"}]}},"results":[%s]}]}\n' \
    "${3:-}" "${2:-9.8}" "$1" > "$SCR35/out/scan.sarif"
}
mkdir -p "$SCR35/out"
sec
assert_contains "223 security without settings fails" "$LOG" "set gates.security.reports"
printf 'gates:\n  security:\n    reports: [out/scan.sarif]\n' >> "$SCR35/.tech-decisions.yml"
sec
assert_contains "224 a missing scan report fails" "$LOG" "out/scan.sarif does not exist"
sarif ""
sec
assert_eq "225 a scan without findings passes" "PASS|0" "$(json_field "$out" result)|$code"
sarif '{"ruleId":"R1","locations":[{"physicalLocation":{"artifactLocation":{"uri":"src/a.c"},"region":{"startLine":3}}}]}'
sec
assert_eq "226 a critical finding fails" "FAIL|1" "$(json_field "$out" result)|$code"
assert_contains "227 the log says where" "$LOG" "R1 (9.8) at src/a.c:3"
sarif '{"ruleId":"R1","level":"error"}' 6.9
sec
assert_eq "228 a medium finding passes, whatever its level" "PASS" "$(json_field "$out" result)"
sarif '{"ruleIndex":0}' 7.0
sec
assert_eq "229 a high finding named by rule index fails" "FAIL" "$(json_field "$out" result)"
sarif '{"ruleId":"R2","level":"error"}'
sec
assert_eq "230 an unscored error fails" "FAIL" "$(json_field "$out" result)"
sarif '{"ruleId":"R2"}'
sec
assert_eq "231 an unscored warning passes" "PASS" "$(json_field "$out" result)"
sarif '{"ruleId":"R1","suppressions":[{"kind":"external","status":"accepted"}]}'
sec
assert_eq "232 an accepted suppression resolves a finding" "PASS" "$(json_field "$out" result)"
sarif '{"ruleId":"R1","suppressions":[{"kind":"external","status":"underReview"}]}'
sec
assert_eq "233 a suppression under review does not" "FAIL" "$(json_field "$out" result)"
sarif "" 9.8 '"invocations":[{"executionSuccessful":false}],'
sec
assert_contains "234 a scan that did not finish fails" "$LOG" "can't be read as a SARIF report"
echo '{}' > "$SCR35/out/scan.sarif"
sec
assert_eq "235 a file that is not SARIF fails" "FAIL" "$(json_field "$out" result)"
sarif ""
(cd "$SCR35" && git add -f out/scan.sarif && git commit -q -m scan)
sec
assert_contains "236 a committed scan report fails" "$LOG" "is committed"

echo
echo "Tier 17 - what comes with the engine"

SCR36="$(mktemp -d)"; new_scratch "$SCR36"; rm -r "$SCR36/workflow"
out=$(wf "$SCR36" init --task t1 --pipeline software)
assert_eq "237 without a pipeline file the engine's own is used" "SPEC_REVIEW_GATE" "$(json_field "$out" phase)"
assert_eq "238 doc prints a document" "$(cat "$REPO_ROOT/tools/workflow/checklists.md")" "$(wf "$SCR36" doc checklists)"
out=$(wf "$SCR36" doc ../workflow); code=$?
assert_eq "239 and nothing else" '1 {"error":"doc: usage: workflow.sh doc <readme|checklists|files>"}' "$code $out"
printf '### ASSERT-0001: a\n\n**Module:** m\n**Given** g\n**When** w\n**Then** t\n' > "$SCR36/docs/spec/assertions.md"
wf "$SCR36" migrate-assertions >/dev/null
assert_contains "240 migrate-assertions converts the repository's file" "$(cat "$SCR36/docs/spec/assertions.md")" "id: ASSERT-0001"
out=$(wf "$SCR36" migrate-assertions nosuch.md); code=$?
assert_eq "241 and passes on a failure" "1" "$code"

echo
echo "=== Results: $PASS passed, $FAIL failed ==="
if [ "$FAIL" -gt 0 ]; then
  echo "Failed scenarios:"
  for n in "${FAILED_NAMES[@]}"; do echo "  - $n"; done
  exit 1
fi
exit 0
