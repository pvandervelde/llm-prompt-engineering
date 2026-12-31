#!/usr/bin/env bash
# Gates for CI, run by `workflow check --only <name>`. A gate reads committed
# files and git history, never an agent's report, and fails when its input is
# missing. Mirrors Gates.ps1. Sourced by workflow.sh after run.sh.

GATE_NAMES="spec/assertion-coverage spec/traceability test/red-green-integrity quality/coverage-ratchet quality/mutation security/findings"
GATE_BASE=""

# gate_base <--base value or empty> <log>: sets GATE_BASE to the merge base, or
# writes why it can't to the log and returns 1.
gate_base() {
  local ref="$1" log="$2"
  if [ -z "$ref" ] && [ -n "${GITHUB_BASE_REF:-}" ]; then ref="origin/$GITHUB_BASE_REF"; fi
  [ -n "$ref" ] || ref=$(git -C "$ROOT_DIR" symbolic-ref -q --short refs/remotes/origin/HEAD) || ref=""
  if [ -z "$ref" ]; then
    echo "no base branch to compare with; pass --base <ref>" >> "$log"; return 1
  fi
  if ! git -C "$ROOT_DIR" rev-parse -q --verify --end-of-options "${ref}^{commit}" > /dev/null 2>&1 \
    || ! GATE_BASE=$(git -C "$ROOT_DIR" merge-base "$ref" HEAD 2>/dev/null); then
    echo "no common history with ${ref}; in CI, check out with fetch-depth: 0" >> "$log"; return 1
  fi
}

# Files that differ from the merge base, including ones not yet committed.
gate_changed_files() {
  git -C "$ROOT_DIR" -c core.quotePath=false diff --name-only --no-renames "$GATE_BASE" -- || return 1
  git -C "$ROOT_DIR" -c core.quotePath=false ls-files -o --exclude-standard
}

# One line per assertion: "<id>\x01<module>\x01<status>" for each yaml block,
# and "<id>\x01\x01no-block" for a heading without one.
gate_assertions() {
  awk '
    function value(s) {
      sub(/^[a-z]+:[ \t]*/, "", s); sub(/[ \t]+#.*$/, "", s); sub(/[ \t]+$/, "", s)
      gsub(/^["\047]|["\047]$/, "", s); return s
    }
    { sub(/\r$/, "") }
    /^### +ASSERT-[0-9]+/ { match($0, /ASSERT-[0-9]+/); heading[++n] = substr($0, RSTART, RLENGTH); next }
    /^```yaml$/ { inb = 1; id = ""; module = ""; status = ""; next }
    /^```$/ {
      if (inb && id ~ /^ASSERT-[0-9]+$/) { printf "%s\x01%s\x01%s\n", id, module, status; block[id] = 1 }
      inb = 0; next
    }
    inb && /^id:/ { id = value($0) }
    inb && /^module:/ { module = value($0) }
    inb && /^status:/ { status = value($0) }
    END { for (i = 1; i <= n; i++) if (!(heading[i] in block)) printf "%s\x01\x01no-block\n", heading[i] }
  ' "$1"
}

# The numbers of the assertions that test files name, padded with spaces. A line
# that is only a comment names nothing.
gate_tested_ids() {
  local tech="$1" path
  load_test_globs "$ROOT_DIR" "$tech"
  {
    echo ""
    while IFS= read -r path; do
      case "$path" in *.md) continue ;; esac
      if is_test "$path" && [ -f "$ROOT_DIR/$path" ]; then
        grep -avE '^[[:space:]]*(//|/[*]|[*]|<!--|#($|[^[!]))' "$ROOT_DIR/$path" || true
      fi
    done < <(git -C "$ROOT_DIR" -c core.quotePath=false ls-files -co --exclude-standard)
  } | { grep -aoiE 'assert[-_]?[0-9]+' || true; } | sed -E 's/^[^0-9]+//' | sort -u | tr '\n' ' '
}

# Every active assertion is named by a test, unless `modules:` maps its module to
# paths and none of them changed.
gate_assertion_coverage() {
  local tech="$1" base="$2" log="$3" spec="$ROOT_DIR/docs/spec/assertions.md"
  local records id module status globs changed="" path hit tested checked=0 bad=0 resolved=0
  if [ ! -f "$spec" ]; then echo "docs/spec/assertions.md is missing" >> "$log"; return 1; fi
  records=$(gate_assertions "$spec")
  if [ -z "$records" ]; then echo "docs/spec/assertions.md has no assertions" >> "$log"; return 1; fi
  if [ -n "$base" ]; then
    gate_base "$base" "$log" || return 1
    changed=$(gate_changed_files 2>> "$log") || return 1
    resolved=1
  fi
  tested=" $(gate_tested_ids "$tech")"
  while IFS=$'\x01' read -r id module status; do
    [ -n "$id" ] || continue
    if [ "$status" = "no-block" ]; then
      echo "$id: no yaml block, so it can't be checked; run workflow migrate-assertions" >> "$log"; bad=1; continue
    fi
    [ "$status" != "deprecated" ] || continue
    globs=""
    if [ -n "$module" ]; then globs=$(split_list "$(tech_raw "$tech" modules "$module")") || globs=""; fi
    if [ -n "$globs" ]; then
      if [ "$resolved" -eq 0 ]; then
        gate_base "" "$log" || return 1
        changed=$(gate_changed_files 2>> "$log") || return 1
        resolved=1
      fi
      hit=0
      while IFS= read -r path; do
        if [ -n "$path" ] && path_matches "$path" "$globs"; then hit=1; break; fi
      done <<< "$changed"
      [ "$hit" -eq 1 ] || continue
    fi
    checked=$((checked + 1))
    if [[ "$tested" != *" ${id#ASSERT-} "* ]]; then
      echo "$id (module: ${module:-none}): no test names it" >> "$log"; bad=1
    fi
  done <<< "$records"
  echo "$checked active assertion(s) checked" >> "$log"
  [ "$checked" -gt 0 ] || echo "NOTE  spec/assertion-coverage: no active assertion applies to what changed" >&2
  return "$bad"
}

# Every ASSERT-NNNN a test file names exists and is active. Only four digits or
# more count, so a helper such as assert_200() isn't read as an assertion.
gate_traceability() {
  local tech="$1" log="$2" spec="$ROOT_DIR/docs/spec/assertions.md" known=" " retired=" " records id module status number bad=0
  if [ ! -f "$spec" ]; then echo "docs/spec/assertions.md is missing" >> "$log"; return 1; fi
  records=$(gate_assertions "$spec")
  # With nothing to trace to, a pass would mean nothing.
  if [ -z "$records" ]; then echo "docs/spec/assertions.md has no assertions" >> "$log"; return 1; fi
  while IFS=$'\x01' read -r id module status; do
    [ -n "$id" ] || continue
    if [ "$status" = "deprecated" ]; then retired+="${id#ASSERT-} "; else known+="${id#ASSERT-} "; fi
  done <<< "$records"
  for number in $(gate_tested_ids "$tech"); do
    [ "${#number}" -ge 4 ] || continue
    if [[ "$retired" == *" $number "* ]]; then echo "ASSERT-$number: named by a test, but deprecated" >> "$log"; bad=1
    elif [[ "$known" != *" $number "* ]]; then echo "ASSERT-$number: named by a test, but not in docs/spec/assertions.md" >> "$log"; bad=1
    fi
  done
  return "$bad"
}

# Only a `test:` commit may change or delete a test that exists. Adding one is
# fine. Merge commits are not looked at.
gate_red_green() {
  local tech="$1" base="$2" log="$3" sha subject status path commits bad=0
  gate_base "$base" "$log" || return 1
  load_test_globs "$ROOT_DIR" "$tech"
  commits=$(git -C "$ROOT_DIR" log --no-merges --format='%H %s' "$GATE_BASE..HEAD" 2>> "$log") || return 1
  while read -r sha subject; do
    [ -n "$sha" ] || continue
    [[ ! "$subject" =~ ^test(\([^\)]*\))?!?: ]] || continue
    while IFS=$'\t' read -r status path; do
      case "$status" in A*|"") continue ;; esac
      case "$path" in *.md) continue ;; esac
      is_test "$path" || continue
      echo "${sha:0:10} \"$subject\" changes the test $path" >> "$log"; bad=1
    done < <(git -C "$ROOT_DIR" -c core.quotePath=false diff-tree -r --root --no-commit-id --no-renames --name-status "$sha")
  done <<< "$commits"
  [ "$bad" -eq 0 ] || echo "Change tests in a commit of their own, with a subject starting test:" >> "$log"
  return "$bad"
}

# gate_report <tech> <gate key> <setting> <log>: sets GATE_REPORT to the file
# that gates.<gate key>.<setting> names. CI must have just made it, so a report
# that is in git is refused.
gate_report() {
  local tech="$1" key="$2" setting="$3" log="$4" path
  path=$(tech_value "$tech" gates "$setting" "$key") || path=""
  if [ -z "$path" ]; then echo "set gates.${key}.${setting} in .tech-decisions.yml to the report CI makes" >> "$log"; return 1; fi
  case "$path" in /*|[A-Za-z]:*) GATE_REPORT="$path" ;; *) GATE_REPORT="$ROOT_DIR/$path" ;; esac
  gate_fresh "$GATE_REPORT" "$path" "$log"
}

# gate_fresh <file> <name in messages> <log>: the report exists and isn't in git.
gate_fresh() {
  if [ ! -f "$1" ]; then echo "$2 does not exist; CI must make it before this step" >> "$3"; return 1; fi
  if git -C "$ROOT_DIR" ls-files --error-unmatch -- "$1" > /dev/null 2>&1; then
    echo "$2 is committed, so it may be stale; CI must make it" >> "$3"; return 1
  fi
}

# The line-rate of a Cobertura report, or nothing.
gate_line_rate() {
  { tr '\r\n' '  ' < "$1" | grep -oE '<coverage([[:space:]][^>]*)?>' || true; } | sed -n 1p \
    | sed -nE "s/.*[[:space:]]line-rate=[\"']([0-9]+(\.[0-9]+)?([eE]-?[0-9]+)?)[\"'].*/\1/p"
}

gate_coverage() {
  local tech="$1" log="$2" head base now then_
  gate_report "$tech" coverage report "$log" || return 1
  head="$GATE_REPORT"
  gate_report "$tech" coverage base_report "$log" || return 1
  base="$GATE_REPORT"
  if [ "$head" -ef "$base" ]; then echo "report and base_report are the same file" >> "$log"; return 1; fi
  now=$(gate_line_rate "$head"); then_=$(gate_line_rate "$base")
  if [ -z "$now" ] || [ -z "$then_" ]; then echo "no line-rate found; both reports must be Cobertura XML" >> "$log"; return 1; fi
  echo "line-rate is $now, and $then_ at the merge base" >> "$log"
  awk -v a="$now" -v b="$then_" 'BEGIN { exit !(a + 0 >= b + 0) }' || { echo "coverage went down" >> "$log"; return 1; }
}

# One "<d|u|x|b><tab><file>" per mutant of a cargo-mutants or Stryker report:
# detected, undetected, not counted, or a result that means the report can't be
# trusted. "f" means cargo-mutants' unmutated test run failed.
gate_mutants() {
  jq -r '
    if (.outcomes | type) == "array" then
      .outcomes[]
      | if .scenario == "Baseline" then (select(.summary != "Success") | "f\t-")
        elif (.scenario | type) == "object" then
          ({CaughtMutant: "d", Timeout: "d", MissedMutant: "u", Unviable: "x"}[.summary] // "b")
            + "\t" + .scenario.Mutant.file
        else empty end
    elif (.files | type) == "object" then
      (.projectRoot // "") as $root
      | .files | to_entries[] | .key as $file | .value.mutants[]
      | ({Killed: "d", Timeout: "d", Survived: "u", NoCoverage: "u",
          CompileError: "x", RuntimeError: "x", Ignored: "x"}[.status] // "b")
        + "\t" + (if ($file | test("^([/\\\\]|[A-Za-z]:)")) or $root == "" then $file else $root + "/" + $file end)
    else error("neither an outcomes list nor a files map") end' "$1" | tr -d '\r' | tr '\\' '/'
}

# The file extensions an engine mutates, or nothing for an unknown engine.
gate_extensions() {
  case "$1" in
    cargo-mutants) printf '%s' '\.rs$' ;;
    stryker-net) printf '%s' '\.cs$' ;;
    stryker-js) printf '%s' '\.([cm]?js|jsx|ts|tsx)$' ;;
  esac
}

# The changed source file a report path means: the same path from the root, or
# else the only changed file that ends with it.
gate_match_file() {
  local path="$1" sources="$2" root="${ROOT_DIR%/}/" file found="" count=0
  shopt -s nocasematch
  [[ "$path" != "$root"* ]] || path="${path:${#root}}"
  shopt -u nocasematch
  path="${path#./}"
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    if [ "$file" = "$path" ]; then printf '%s' "$file"; return 0; fi
    if [[ "$file" == */"$path" ]]; then found="$file"; count=$((count + 1)); fi
  done <<< "$sources"
  [ "$count" -ne 1 ] || printf '%s' "$found"
}

# The class of a path: the first entry under criticality: with a matching glob.
gate_class() {
  local path="$1" tech="$2" class globs lines
  lines=$(tech_lines "$tech")
  while IFS= read -r class; do
    globs=$(split_list "$(tech_raw "$tech" criticality "$class")") || globs=""
    if [ -n "$globs" ] && path_matches "$path" "$globs"; then printf '%s' "$class"; return 0; fi
  done < <(awk '{ sub(/\r$/, "") } /^[^ #]/ { inb = /^criticality:/; next }
                inb && /^  [A-Za-z_]+:/ { k = $1; sub(/:.*/, "", k); print k }' <<< "$lines")
  printf 'domain_logic'
}

# The mutation score of the changed source files meets the target of each class,
# for every toolchain the repository uses.
gate_mutation() {
  local tech="$1" base="$2" log="$3" toolchain engine engines=" " extensions path full mutants kind file
  local sources all="" changed rows="" seen=$'\n' row class target detected undetected bad=0 name reports
  local -a by_engine=()
  while IFS=$'\t' read -r toolchain path; do
    [ -n "$toolchain" ] || continue
    engine=$(tech_value "$tech" toolchains mutation_engine "$toolchain") || engine=""
    [ -n "$engine" ] || continue
    if [ -z "$(gate_extensions "$engine")" ]; then
      echo "toolchains.${toolchain}.mutation_engine must be cargo-mutants, stryker-net or stryker-js" >> "$log"; return 1
    fi
    [[ "$engines" == *" $engine "* ]] || engines+="$engine "
  done <<< "$(repo_stacks "$ROOT_DIR" "$tech")"
  if [ "$engines" = " " ]; then
    echo "no toolchain has a mutation_engine; it must be cargo-mutants, stryker-net or stryker-js" >> "$log"; return 1
  fi
  for name in safety_critical parser domain_logic api_boundary adapter; do
    if [ "$(tech_raw "$tech" criticality "$name" || true)" = "<unreadable>" ]; then
      echo "criticality.${name} is not a list of globs" >> "$log"; return 1
    fi
  done
  gate_base "$base" "$log" || return 1
  changed=$(gate_changed_files 2>> "$log") || return 1
  load_test_globs "$ROOT_DIR" "$tech"
  for engine in $engines; do
    extensions=$(gate_extensions "$engine")
    sources=""
    while IFS= read -r path; do
      if [[ "$path" =~ $extensions ]] && [[ "$path" != *.d.ts ]] && [ -f "$ROOT_DIR/$path" ] && ! is_test "$path"; then
        sources+="$path"$'\n'
      fi
    done <<< "$changed"
    [ -n "$sources" ] || continue
    by_engine+=("$engine"$'\n'"$sources")
    all+="$sources"
  done
  if [ -z "$all" ]; then
    echo "NOTE  quality/mutation: no source file changed" >&2
    return 0
  fi
  if ! command -v jq > /dev/null 2>&1; then echo "quality/mutation needs jq" >> "$log"; return 1; fi
  reports=$(split_list "$(tech_raw "$tech" gates report mutation || true)")
  if [ -z "$reports" ] || [ "$reports" = "null" ]; then
    echo "set gates.mutation.report in .tech-decisions.yml to the report CI makes, or a list of them" >> "$log"; return 1
  fi
  while IFS= read -r path; do
    case "$path" in /*|[A-Za-z]:*) full="$path" ;; *) full="$ROOT_DIR/$path" ;; esac
    if ! gate_fresh "$full" "$path" "$log"; then
      # A language that didn't change needs no report; one that did fails below.
      [ ! -f "$full" ] || bad=1
      continue
    fi
    if ! mutants=$(gate_mutants "$full" 2>> "$log"); then
      echo "$path can't be read as a cargo-mutants or Stryker report" >> "$log"; bad=1; continue
    fi
    while IFS=$'\t' read -r kind file; do
      [ -n "$kind" ] || continue
      if [ "$kind" = "f" ]; then
        echo "$path: cargo-mutants' unmutated test run failed, so nothing was mutated" >> "$log"; bad=1; continue
      fi
      file=$(gate_match_file "$file" "$all")
      [ -n "$file" ] || continue
      seen+="$file"$'\n'
      if [ "$kind" = "b" ]; then echo "$file: a mutant has a result that isn't caught, missed or unviable" >> "$log"; bad=1; fi
      for row in "${by_engine[@]}"; do
        engine="${row%%$'\n'*}"
        [[ $'\n'"${row#*$'\n'}" != *$'\n'"$file"$'\n'* ]] || rows+="$engine $(gate_class "$file" "$tech") $kind"$'\n'
      done
    done <<< "$mutants"
  done <<< "$reports"
  for row in "${by_engine[@]}"; do
    engine="${row%%$'\n'*}"
    sources="${row#*$'\n'}"
    if ! grep -q "^$engine " <<< "$rows"; then
      echo "the $engine report has no mutant in any changed source file:" >> "$log"; printf '%s' "$sources" >> "$log"; bad=1
      continue
    fi
    while IFS= read -r file; do
      if [ -n "$file" ] && [[ "$seen" != *$'\n'"$file"$'\n'* ]]; then echo "note: no mutants in $file" >> "$log"; fi
    done <<< "$sources"
  done
  while read -r engine class; do
    [ -n "$engine" ] || continue
    detected=$(grep -cx "$engine $class d" <<< "$rows" || true)
    undetected=$(grep -cx "$engine $class u" <<< "$rows" || true)
    [ $((detected + undetected)) -gt 0 ] || continue
    target=$(tech_value "$tech" mutation_targets "$class" "$engine") || target=""
    if ! [[ "$target" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
      echo "set mutation_targets.${engine}.${class} to a number" >> "$log"; bad=1; continue
    fi
    echo "$class: $detected of $((detected + undetected)) mutants detected, target ${target}% ($engine)" >> "$log"
    awk -v d="$detected" -v u="$undetected" -v t="$target" 'BEGIN { exit !(100 * d / (d + u) >= t) }' \
      || { echo "$class is below its target ($engine)" >> "$log"; bad=1; }
  done <<< "$(printf '%s' "$rows" | awk '{ print $1, $2 }' | LC_ALL=C sort -u)"
  return "$bad"
}

# One line per open finding of one SARIF report that is Critical or High. A rule's
# security-severity of 7.0 or more is; without a score, level "error" is.
# Suppressed results are resolved.
gate_sarif() {
  jq -r '
    if .version != "2.1.0" or (.runs | type) != "array" or (.runs | length) == 0 then error("not a SARIF 2.1.0 report with a run") else . end
    | .runs[]
    | if [.invocations[]? | select(.executionSuccessful == false)] | length > 0 then error("the scan did not finish") else . end
    | if (.results | type) != "array" then error("a run has no results list") else . end
    | . as $run
    | ([$run.tool.driver.rules[]?, $run.tool.extensions[]?.rules[]?] | map({(.id): .}) | add // {}) as $rules
    | .results[]
    | select((.kind // "fail") == "fail")
    | select((.suppressions // []) | length == 0 or any(.[]; (.status // "accepted") != "accepted"))
    | (.ruleId // .rule.id // (if (.ruleIndex // -1) >= 0 then $run.tool.driver.rules[.ruleIndex].id else null end)) as $id
    | (if $id then ($rules[$id] // $rules[$id | split("/")[0]]) else null end) as $rule
    | ($rule.properties["security-severity"] // .properties["security-severity"]) as $score
    | (.level // $rule.defaultConfiguration.level // "warning") as $level
    | select(if $score != null then ($score | tonumber) >= 7 else $level == "error" end)
    | "\($id // "no rule") (\($score // $level)) at \(.locations[0].physicalLocation.artifactLocation.uri // "?"):\(.locations[0].physicalLocation.region.startLine // "?")"
  ' "$1"
}

# No open Critical or High finding in any report that gates.security.reports names.
gate_security() {
  local tech="$1" log="$2" raw path full found bad=0 reports
  raw=$(tech_raw "$tech" gates reports security) || raw=""
  reports=$(split_list "$raw")
  if [ -z "$reports" ] || [ "$reports" = "null" ]; then
    echo "set gates.security.reports in .tech-decisions.yml to the SARIF reports CI makes" >> "$log"; return 1
  fi
  if ! command -v jq > /dev/null 2>&1; then echo "security/findings needs jq" >> "$log"; return 1; fi
  while IFS= read -r path; do
    case "$path" in /*|[A-Za-z]:*) full="$path" ;; *) full="$ROOT_DIR/$path" ;; esac
    gate_fresh "$full" "$path" "$log" || { bad=1; continue; }
    if ! found=$(gate_sarif "$full" 2>> "$log"); then echo "$path can't be read as a SARIF report" >> "$log"; bad=1
    elif [ -n "$found" ]; then printf '%s\n' "$found" | tr -d '\r' >> "$log"; bad=1
    fi
  done <<< "$reports"
  return "$bad"
}

# step_gate <name> <tech file> <--base value or empty>
step_gate() {
  local name="$1" log="$STEP_LOG_DIR/${1//\//-}.log" rc=0
  : > "$log"
  case "$name" in
    spec/assertion-coverage) gate_assertion_coverage "$2" "$3" "$log" || rc=1 ;;
    spec/traceability) gate_traceability "$2" "$log" || rc=1 ;;
    test/red-green-integrity) gate_red_green "$2" "$3" "$log" || rc=1 ;;
    quality/coverage-ratchet) gate_coverage "$2" "$log" || rc=1 ;;
    quality/mutation) gate_mutation "$2" "$3" "$log" || rc=1 ;;
    security/findings) gate_security "$2" "$log" || rc=1 ;;
  esac
  step_record "$name" "$rc"
}
