#!/usr/bin/env bash
# `workflow doctor`: reports what is missing or wrong in this repository's
# workflow setup. Reads only. Mirrors Doctor.ps1. Sourced by workflow.sh.

DOCTOR_FAILED=()
DOCTOR_WARNED=()

# doctor_report <OK|WARN|FAIL> <check> <message>
doctor_report() {
  printf '%-4s  %s: %s\n' "$1" "$2" "$3" >&2
  case "$1" in
    FAIL) [[ " ${DOCTOR_FAILED[*]-} " == *" $2 "* ]] || DOCTOR_FAILED+=("$2") ;;
    WARN) [[ " ${DOCTOR_WARNED[*]-} " == *" $2 "* ]] || DOCTOR_WARNED+=("$2") ;;
  esac
}

# .workflow-version names the engine, and three small scripts in the repository
# start it. They must be the ones this engine came with. Git does the hashing,
# so line endings don't matter.
doctor_engine() {
  local root="$1" file="$1/.workflow-version" shim="$ENGINE_ROOT/tools/ai-bootstrap/templates/shim" version name path old=""
  if [ ! -f "$file" ]; then
    doctor_report FAIL engine ".workflow-version is missing; run bootstrap-ai-repo update"
    return 0
  fi
  version=$(tr -d '\r' < "$file" | sed -E 's/[[:space:]]+$//')
  if ! [[ "$version" =~ ^(v[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]{40})$ ]]; then
    doctor_report FAIL engine ".workflow-version must hold one release, such as v1.2.3, or one full commit id"
    return 0
  fi
  for name in workflow.sh workflow.ps1 hook.sh; do
    path="tools/workflow/$name"
    if [ ! -f "$root/$path" ]; then
      doctor_report FAIL engine "$path is missing; run bootstrap-ai-repo update"
      return 0
    fi
    [ "$(git -C "$root" hash-object -- "$path")" = "$(git -C "$root" hash-object --stdin --path="$path" < "$shim/$name")" ] || old+="${old:+, }$path"
  done
  if [ -n "$old" ]; then
    doctor_report WARN engine "$old differs from the version that belongs to this engine; run bootstrap-ai-repo update"
  else
    doctor_report OK engine "this repository uses $version"
  fi
}

doctor_pipeline() {
  local file block phase own=""
  file="$(pipelines_file)"
  [ "$file" != "$1/workflow/pipelines.yml" ] || own=" (this repository's own workflow/pipelines.yml)"
  block=$(pl_pipeline_block "$file" software)
  phase=$(pl_phase_block "$block" RUN)
  if [ "$(pl_phase_scalar "$phase" agent)" != "engine" ]; then
    doctor_report WARN pipeline "the software pipeline has no RUN phase, so nothing proves the application starts$own"
  else
    doctor_report OK pipeline "the software pipeline runs the application$own"
  fi
}

doctor_checks() {
  local file="$1/.tech-decisions.yml" toolchains toolchain mode names name cmd bad=0
  if [ ! -f "$file" ]; then doctor_report FAIL checks ".tech-decisions.yml is missing; run bootstrap-ai-repo init"; return 0; fi
  toolchains=$(stack_toolchains "$(repo_stacks "$1" "$file")")
  for mode in fast full; do
    names=$(check_names "$file" "$mode")
    [ -n "$names" ] || { doctor_report FAIL checks "checks.$mode is empty"; bad=1; }
    while IFS= read -r name; do
      if [ -z "$name" ] || [ "$name" = "stubs" ]; then continue; fi
      if [ -z "$toolchains" ]; then
        doctor_report FAIL checks "no toolchain found; set toolchains.detect or toolchains.default in .tech-decisions.yml"
        return 0
      fi
      for toolchain in ${toolchains//,/ }; do
        cmd=$(tech_value "$file" toolchains "$name" "$toolchain") || cmd=""
        [ -n "$cmd" ] || { doctor_report FAIL checks "checks.$mode lists $name, but toolchains.$toolchain.$name has no command"; bad=1; }
      done
    done <<< "$names"
  done
  [ "$bad" -eq 1 ] || doctor_report OK checks "every check has a command (toolchain: $toolchains)"
}

doctor_run() {
  local file="$1/.tech-decisions.yml" smoke reason
  smoke=$(tech_value "$file" run smoke) || smoke=""
  reason=$(tech_value "$file" run not_runnable) || reason=""
  if [ -n "$smoke" ]; then doctor_report OK run "the RUN phase runs: $smoke"
  elif [ -n "$reason" ]; then doctor_report OK run "nothing to run: $reason"
  else doctor_report WARN run "set run.smoke in .tech-decisions.yml to a command that starts and exercises the application, or run.not_runnable to the reason there is none"
  fi
}

# The CI files a repository may have, from the root.
ci_files() {
  git -C "$1" -c core.quotePath=false ls-files -co --exclude-standard -- \
    '.github/workflows/*.yml' '.github/workflows/*.yaml' '.gitea/workflows/*' '.forgejo/workflows/*' \
    '.gitlab-ci.yml' 'azure-pipelines*.yml' '.azure-pipelines/*' '.circleci/config.yml' \
    'bitbucket-pipelines.yml' '.buildkite/*' '.woodpecker*' 'Jenkinsfile'
}

# Without ci.workflow and ci.result_job: CI should call `workflow check`, so
# that a local pass and a CI pass mean the same thing. Only looks at the CI
# files themselves, not at scripts they call.
doctor_ci_search() {
  local root="$1" path hits count=0 full=0 calls=0
  while IFS= read -r path; do
    [ -f "$root/$path" ] || continue
    count=$((count + 1))
    hits=$(grep -vE '^[[:space:]]*(#|//)' "$root/$path" | grep -E "workflow\.(sh|ps1)[\"']?[[:space:]]+check([^A-Za-z_-]|$)" | grep -vE -- '--only' || true)
    [ -n "$hits" ] || continue
    calls=1
    if grep -qvE -- '--fast' <<< "$hits"; then full=1; fi
    if grep -qE '\|\|[[:space:]]*(true|:|echo|exit 0)' <<< "$hits"; then
      doctor_report FAIL ci "$path ignores the result of workflow check"
    fi
    if grep -vE '^[[:space:]]*(#|//)' "$root/$path" | grep -E "(continue-on-error|continueOnError|allow_failure):[[:space:]]*[\"']?(true|[$])" >/dev/null; then
      doctor_report WARN ci "$path lets a step or job fail without failing the build; make sure it is not the one that runs workflow check"
    fi
  done < <(ci_files "$root")
  if [ "$count" -eq 0 ]; then doctor_report FAIL ci "no CI configuration found; it should run: bash tools/workflow/workflow.sh check"
  elif [ "$calls" -eq 0 ]; then doctor_report FAIL ci "CI does not run the workflow's checks; add this step: bash tools/workflow/workflow.sh check"
  elif [ "$full" -eq 0 ]; then doctor_report WARN ci "CI only runs check --fast; run the full check before merging"
  else doctor_report OK ci "CI runs workflow check"
  fi
}

# ---- named CI workflow -----------------------------------------------------
#
# When .tech-decisions.yml sets ci.workflow and ci.result_job, doctor reads
# that one workflow instead of searching every CI file for `workflow check`.
#
# These three functions are NOT a general YAML parser. They understand the one
# shape GitHub Actions allows for `jobs:`: a top-level `jobs:` key holding a
# map of job ids, each holding a map of properties. Doctor.ps1 hands the same
# file to powershell-yaml; both agree on that subset. Readers that stop early
# (`grep -q`) take their input from a here-string, never from a pipe -- see
# the note at the top of pipeline.sh.

# The job ids of workflow file $1, one per line.
ci_job_ids() {
  awk '
    { sub(/\r$/, "") }
    /^[^ #]/ { inj = (index($0, "jobs:") == 1); next }
    !inj || $0 ~ /^[[:space:]]*(#|$)/ { next }
    {
      match($0, /^ +/); ind = RLENGTH
      if (depth == 0) depth = ind
      if (ind != depth) next
      id = substr($0, depth + 1); sub(/:.*$/, "", id)
      if (id ~ /^[A-Za-z_][A-Za-z0-9_-]*$/) print id
    }
  ' "$1"
}

# The property lines of job $2 in workflow file $1, as written.
ci_job_block() {
  awk -v job="$2" '
    { sub(/\r$/, "") }
    /^[^ #]/ { inj = (index($0, "jobs:") == 1); found = 0; next }
    !inj || $0 ~ /^[[:space:]]*(#|$)/ { next }
    {
      match($0, /^ +/); ind = RLENGTH
      if (depth == 0) depth = ind
      if (ind == depth) {
        id = substr($0, depth + 1); sub(/:.*$/, "", id)
        found = (id == job)
      } else if (found) print
    }
  ' "$1"
}

# Raw value of the job-level key $2 in the block $1: the text after `<key>:`
# plus any lines indented deeper than it, so folded scalars and block lists
# come through whole. Keys of a step, which are indented deeper, never match.
ci_job_field() {
  awk -v key="$2" '
    { sub(/\r$/, ""); match($0, /^ +/); ind[NR] = RLENGTH; line[NR] = $0 }
    END {
      base = -1
      for (i = 1; i <= NR; i++) if (base < 0 || ind[i] < base) base = ind[i]
      for (i = 1; i <= NR; i++) {
        if (collecting) {
          if (ind[i] > base) { print substr(line[i], base + 1); continue }
          break
        }
        if (ind[i] != base) continue
        t = substr(line[i], base + 1)
        if (index(t, key ":") == 1) {
          v = substr(t, length(key) + 2); sub(/^[ \t]+/, "", v)
          print v; collecting = 1
        }
      }
    }
  ' <<< "$1"
}

# The job ids in a `needs:` field, one per line. Accepts `needs: a`,
# `needs: [a, b]` and a block list of `- a` lines.
ci_job_needs() {
  local item
  while IFS= read -r item; do
    item=$(printf '%s' "$item" | sed -E 's/^[[:space:]]*-[[:space:]]*//')
    [ -n "$item" ] || continue
    split_list "$item"
  done <<< "$(ci_job_field "$1" needs)"
  return 0
}

# "a, b" from one id per line.
ci_join() {
  local out="" name
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    out+="${out:+, }$name"
  done
  printf '%s' "$out"
}

# The check names a result job can appear under: its id, and its `name:` when
# it sets one. A matrix job's name is not resolved -- a result job has no matrix.
ci_result_contexts() {
  local root="$1" job="$2" wf="$3" name
  printf '%s\n' "$job"
  [ -n "$wf" ] && [ -f "$root/$wf" ] || return 0
  name=$(ci_job_field "$(ci_job_block "$root/$wf" "$job")" name | sed -n 1p)
  name=$(yaml_scalar "$name")
  [ -z "$name" ] || [ "$name" = "$job" ] || printf '%s\n' "$name"
}

# The repository says which workflow decides CI and which job reports it, so
# doctor checks that job is wired up instead of grepping for `workflow check`.
# It cannot tell whether the jobs it needs cover checks.full; the OK says so.
doctor_ci_named() {
  local wf="$2" job="$3" path="$1/$2" ids block cond needs hits id missing="" bad=0
  if [ -z "$wf" ] || [ -z "$job" ]; then
    doctor_report FAIL ci "set both ci.workflow and ci.result_job in .tech-decisions.yml, or neither"
    return 0
  fi
  if [ ! -f "$path" ]; then
    doctor_report FAIL ci "ci.workflow names $wf, which does not exist"
    return 0
  fi
  ids=$(ci_job_ids "$path")
  if ! grep -qxF "$job" <<< "$ids"; then
    doctor_report FAIL ci "$wf has no job $job; it has: $(ci_join <<< "$ids")"
    return 0
  fi
  block=$(ci_job_block "$path" "$job")
  cond=$(ci_job_field "$block" if)
  if ! grep -qE 'always\(\)|![[:space:]]*cancelled\(\)' <<< "$cond"; then
    doctor_report FAIL ci "$job in $wf has no 'if: always()', so it is skipped when another job fails"
    bad=1
  fi
  needs=$(ci_job_needs "$block")
  while IFS= read -r id; do
    [ -n "$id" ] && [ "$id" != "$job" ] || continue
    grep -qxF "$id" <<< "$needs" || missing+="${missing:+, }$id"
  done <<< "$ids"
  if [ -n "$missing" ]; then
    doctor_report FAIL ci "$job in $wf does not need: $missing; a failure there never reaches it"
    bad=1
  fi
  hits=$(grep -vE '^[[:space:]]*(#|//)' "$path" | grep -E "(continue-on-error|continueOnError|allow_failure):[[:space:]]*[\"']?(true|[$])" || true)
  if [ -n "$hits" ]; then
    doctor_report WARN ci "$wf lets a step or job fail without failing the build; make sure it is not one $job depends on"
  fi
  [ "$bad" -eq 1 ] || doctor_report OK ci "CI result comes from $job in ${wf##*/}; make sure its jobs cover checks.full"
}

doctor_ci() {
  local file="$1/.tech-decisions.yml" wf job
  wf=$(tech_value "$file" ci workflow) || wf=""
  job=$(tech_value "$file" ci result_job) || job=""
  if [ -n "$wf" ] || [ -n "$job" ]; then doctor_ci_named "$1" "$wf" "$job"
  else doctor_ci_search "$1"
  fi
}

# Each gate in gates.required must be run by CI, in ci.workflow when that is
# set. Only a `check --only` written on one line is seen. No list, no check.
doctor_gates() {
  local root="$1" file="$1/.tech-decisions.yml" raw wf files path lines hits gate bad=0 names
  raw=$(tech_raw "$file" gates required) || return 0
  if [ -z "$raw" ] || [[ "$raw" == \[* && "$raw" != *\]* ]]; then
    doctor_report FAIL gates "write gates.required as a list on one line, e.g. [spec/assertion-coverage]"
    return 0
  fi
  names=$(split_list "$raw")
  case "$names" in ""|null) return 0 ;; esac
  wf=$(tech_value "$file" ci workflow) || wf=""
  if [ -n "$wf" ]; then files="$wf"; else files=$(ci_files "$root"); fi
  while IFS= read -r gate; do
    if [[ " $GATE_NAMES " != *" $gate "* ]]; then
      doctor_report FAIL gates "gates.required lists $gate, which is not a gate; known: ${GATE_NAMES// /, }"
      bad=1; continue
    fi
    hits=""
    while IFS= read -r path; do
      [ -n "$path" ] && [ -f "$root/$path" ] || continue
      lines=$(grep -vE '^[[:space:]]*(#|//)' "$root/$path" \
        | grep -E "workflow\.(sh|ps1)[\"']?[[:space:]]+check[[:space:]](.*[[:space:]])?--only[[:space:]]+[\"']?([A-Za-z0-9/_-]+,)*${gate}([,\"' ;&|]|$)" || true)
      [ -n "$lines" ] || continue
      hits+="$lines"
      if grep -qE '\|\|[[:space:]]*(true|:|echo|exit 0)' <<< "$lines"; then
        doctor_report FAIL gates "$path ignores the result of $gate"; bad=1
      fi
      if grep -vE '^[[:space:]]*(#|//)' "$root/$path" | grep -E "(continue-on-error|continueOnError|allow_failure):[[:space:]]*[\"']?(true|[$])" >/dev/null; then
        doctor_report WARN gates "$path lets a step or job fail without failing the build; make sure it is not the one that runs $gate"
      fi
    done <<< "$files"
    if [ -z "$hits" ]; then
      doctor_report FAIL gates "CI does not run $gate; add this step: bash tools/workflow/workflow.sh check --only $gate"
      bad=1
    fi
  done <<< "$names"
  [ "$bad" -eq 1 ] || doctor_report OK gates "CI runs every required gate"
}

doctor_hooks() {
  local current
  current=$(git -C "$1" config --get core.hooksPath || true)
  if [ -f "$1/.githooks/pre-commit" ] && [ "$current" != ".githooks" ]; then
    doctor_report WARN hooks "the hooks in .githooks are off in this clone; run: git config core.hooksPath .githooks"
  else
    doctor_report OK hooks "nothing to do"
  fi
}

# True when one of the checks in $4 (comma-separated) is the result job $2.
ci_requires_result() {
  local required ctx
  required=$(printf '%s' "$4" | tr ',' '\n' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  while IFS= read -r ctx; do
    [ -n "$ctx" ] || continue
    if grep -qxF "$ctx" <<< "$required"; then return 0; fi
  done <<< "$(ci_result_contexts "$1" "$2" "$3")"
  return 1
}

# Only with --remote: asks GitHub, as the signed-in gh user, which checks a
# merge requires. Rulesets and classic branch protection are separate APIs.
doctor_merge() {
  local target repo branch rules classic unread=0 names file="$1/.tech-decisions.yml" job wf
  if ! command -v gh >/dev/null 2>&1; then doctor_report WARN merge "needs the GitHub CLI (gh)"; return 0; fi
  target=$(cd "$1" && gh repo view --json nameWithOwner,defaultBranchRef --jq '.nameWithOwner + " " + .defaultBranchRef.name' 2>/dev/null) || target=""
  repo="${target%% *}"; branch="${target#* }"
  if [ -z "$repo" ] || [ -z "$branch" ]; then doctor_report WARN merge "could not read the repository from GitHub"; return 0; fi
  rules=$(gh api "repos/$repo/rules/branches/$branch" --jq '[.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | join(", ")' 2>/dev/null) || { rules=""; unread=1; }
  classic=$(gh api "repos/$repo/branches/$branch" --jq '(.protection.required_status_checks.contexts // []) | join(", ")' 2>/dev/null) || { classic=""; unread=1; }
  names="$rules${rules:+${classic:+, }}$classic"
  job=$(tech_value "$file" ci result_job) || job=""
  wf=$(tech_value "$file" ci workflow) || wf=""
  if [ -z "$names" ]; then
    if [ "$unread" -eq 1 ]; then doctor_report WARN merge "could not read which checks $branch requires"
    else doctor_report FAIL merge "no check is required to merge into $branch, so a failing check does not stop a merge"
    fi
  elif [ -z "$job" ]; then
    doctor_report OK merge "merging into $branch requires: $names. Make sure one of them runs workflow check"
  elif ci_requires_result "$1" "$job" "$wf" "$names"; then
    doctor_report OK merge "merging into $branch requires: $names, which includes the result job $job"
  else
    doctor_report FAIL merge "merging into $branch requires: $names, but not the result job $job, so a failing check does not stop a merge"
  fi
}

doctor_json_list() {
  local out="" n
  for n in "$@"; do out+="${out:+,}\"$n\""; done
  printf '[%s]' "$out"
}

cmd_doctor() {
  local remote=0 root result="OK"
  while [ $# -gt 0 ]; do
    case "$1" in
      --remote) remote=1; shift ;;
      *) die "doctor: unknown argument $1" ;;
    esac
  done
  root="$(repo_root)"
  doctor_engine "$root"
  doctor_pipeline "$root"
  doctor_checks "$root"
  doctor_run "$root"
  doctor_ci "$root"
  doctor_gates "$root"
  doctor_hooks "$root"
  [ "$remote" -eq 0 ] || doctor_merge "$root"
  [ "${#DOCTOR_WARNED[@]}" -eq 0 ] || result="WARN"
  [ "${#DOCTOR_FAILED[@]}" -eq 0 ] || result="FAIL"
  printf '{"result":"%s","failed":%s,"warnings":%s}\n' "$result" \
    "$(doctor_json_list ${DOCTOR_FAILED[@]+"${DOCTOR_FAILED[@]}"})" "$(doctor_json_list ${DOCTOR_WARNED[@]+"${DOCTOR_WARNED[@]}"})"
  [ "$result" != "FAIL" ]
}
