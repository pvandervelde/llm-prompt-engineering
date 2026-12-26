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

# Engine files must match what bootstrap installed. Git does the hashing, so
# line endings don't matter.
doctor_files() {
  local root="$1" lock="$1/tools/workflow/framework.lock" hash path bad=0
  if [ ! -f "$lock" ]; then
    doctor_report WARN files "no tools/workflow/framework.lock, so changes to the engine can't be detected; run bootstrap-ai-repo update"
    return 0
  fi
  while read -r hash path; do
    path="${path%$'\r'}"
    case "$path" in tools/workflow/*) ;; *) continue ;; esac
    if [ ! -f "$root/$path" ]; then
      doctor_report FAIL files "$path is missing"; bad=1
    elif [ "$(git -C "$root" hash-object -- "$path")" != "$hash" ]; then
      doctor_report FAIL files "$path was changed in this repository"; bad=1
    fi
  done < "$lock"
  [ "$bad" -eq 1 ] || doctor_report OK files "the engine is as installed"
}

doctor_pipeline() {
  local file="$1/workflow/pipelines.yml" block phase
  if [ ! -f "$file" ]; then doctor_report FAIL pipeline "workflow/pipelines.yml is missing"; return 0; fi
  block=$(pl_pipeline_block "$file" software)
  phase=$(pl_phase_block "$block" RUN)
  if [ "$(pl_phase_scalar "$phase" agent)" != "engine" ]; then
    doctor_report WARN pipeline "the software pipeline has no RUN phase, so nothing proves the application starts"
  else
    doctor_report OK pipeline "the software pipeline runs the application"
  fi
}

doctor_checks() {
  local file="$1/.tech-decisions.yml" toolchain mode names name cmd bad=0
  if [ ! -f "$file" ]; then doctor_report FAIL checks ".tech-decisions.yml is missing; run bootstrap-ai-repo init"; return 0; fi
  toolchain=$(resolve_toolchain "$1" "$file")
  for mode in fast full; do
    names=$(check_names "$file" "$mode")
    [ -n "$names" ] || { doctor_report FAIL checks "checks.$mode is empty"; bad=1; }
    while IFS= read -r name; do
      if [ -z "$name" ] || [ "$name" = "stubs" ]; then continue; fi
      if [ -z "$toolchain" ]; then
        doctor_report FAIL checks "no toolchain found; set toolchains.detect or toolchains.default in .tech-decisions.yml"
        return 0
      fi
      cmd=$(tech_value "$file" toolchains "$name" "$toolchain") || cmd=""
      [ -n "$cmd" ] || { doctor_report FAIL checks "checks.$mode lists $name, but toolchains.$toolchain.$name has no command"; bad=1; }
    done <<< "$names"
  done
  [ "$bad" -eq 1 ] || doctor_report OK checks "every check has a command (toolchain: $toolchain)"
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

# CI should call `workflow check`, so that a local pass and a CI pass mean the
# same thing. Only looks at the CI files themselves, not at scripts they call.
doctor_ci() {
  local root="$1" path hits count=0 full=0 calls=0
  while IFS= read -r path; do
    [ -f "$root/$path" ] || continue
    count=$((count + 1))
    hits=$(grep -vE '^[[:space:]]*(#|//)' "$root/$path" | grep -E "workflow\.(sh|ps1)[\"']?[[:space:]]+check([^A-Za-z_-]|$)" || true)
    [ -n "$hits" ] || continue
    calls=1
    if printf '%s\n' "$hits" | grep -qvE -- '--fast'; then full=1; fi
    if printf '%s\n' "$hits" | grep -qE '\|\|[[:space:]]*(true|:|echo|exit 0)'; then
      doctor_report FAIL ci "$path ignores the result of workflow check"
    fi
    if grep -vE '^[[:space:]]*(#|//)' "$root/$path" | grep -qE "(continue-on-error|continueOnError|allow_failure):[[:space:]]*[\"']?(true|[$])"; then
      doctor_report WARN ci "$path lets a step or job fail without failing the build; make sure it is not the one that runs workflow check"
    fi
  done < <(git -C "$root" -c core.quotePath=false ls-files -co --exclude-standard -- \
    '.github/workflows/*.yml' '.github/workflows/*.yaml' '.gitea/workflows/*' '.forgejo/workflows/*' \
    '.gitlab-ci.yml' 'azure-pipelines*.yml' '.azure-pipelines/*' '.circleci/config.yml' \
    'bitbucket-pipelines.yml' '.buildkite/*' '.woodpecker*' 'Jenkinsfile')
  if [ "$count" -eq 0 ]; then doctor_report FAIL ci "no CI configuration found; it should run: bash tools/workflow/workflow.sh check"
  elif [ "$calls" -eq 0 ]; then doctor_report FAIL ci "CI does not run the workflow's checks; add this step: bash tools/workflow/workflow.sh check"
  elif [ "$full" -eq 0 ]; then doctor_report WARN ci "CI only runs check --fast; run the full check before merging"
  else doctor_report OK ci "CI runs workflow check"
  fi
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

# Only with --remote: asks GitHub, as the signed-in gh user, which checks a
# merge requires. Rulesets and classic branch protection are separate APIs.
doctor_merge() {
  local target repo branch rules classic unread=0 names
  if ! command -v gh >/dev/null 2>&1; then doctor_report WARN merge "needs the GitHub CLI (gh)"; return 0; fi
  target=$(cd "$1" && gh repo view --json nameWithOwner,defaultBranchRef --jq '.nameWithOwner + " " + .defaultBranchRef.name' 2>/dev/null) || target=""
  repo="${target%% *}"; branch="${target#* }"
  if [ -z "$repo" ] || [ -z "$branch" ]; then doctor_report WARN merge "could not read the repository from GitHub"; return 0; fi
  rules=$(gh api "repos/$repo/rules/branches/$branch" --jq '[.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | join(", ")' 2>/dev/null) || { rules=""; unread=1; }
  classic=$(gh api "repos/$repo/branches/$branch" --jq '(.protection.required_status_checks.contexts // []) | join(", ")' 2>/dev/null) || { classic=""; unread=1; }
  names="$rules${rules:+${classic:+, }}$classic"
  if [ -n "$names" ]; then doctor_report OK merge "merging into $branch requires: $names. Make sure one of them runs workflow check"
  elif [ "$unread" -eq 1 ]; then doctor_report WARN merge "could not read which checks $branch requires"
  else doctor_report FAIL merge "no check is required to merge into $branch, so a failing check does not stop a merge"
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
  doctor_files "$root"
  doctor_pipeline "$root"
  doctor_checks "$root"
  doctor_run "$root"
  doctor_ci "$root"
  doctor_hooks "$root"
  [ "$remote" -eq 0 ] || doctor_merge "$root"
  [ "${#DOCTOR_WARNED[@]}" -eq 0 ] || result="WARN"
  [ "${#DOCTOR_FAILED[@]}" -eq 0 ] || result="FAIL"
  printf '{"result":"%s","failed":%s,"warnings":%s}\n' "$result" \
    "$(doctor_json_list ${DOCTOR_FAILED[@]+"${DOCTOR_FAILED[@]}"})" "$(doctor_json_list ${DOCTOR_WARNED[@]+"${DOCTOR_WARNED[@]}"})"
  [ "$result" != "FAIL" ]
}
