#!/usr/bin/env bash
# Gates for CI, run by `workflow check --only <name>`. A gate reads committed
# files and git history, never an agent's report, and fails when its input is
# missing. Mirrors Gates.ps1. Sourced by workflow.sh after run.sh.

GATE_NAMES="spec/assertion-coverage spec/traceability test/red-green-integrity"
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
      echo "$id: no yaml block, so it can't be checked; run tools/workflow/migrate-assertions" >> "$log"; bad=1; continue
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

# step_gate <name> <tech file> <--base value or empty>
step_gate() {
  local name="$1" log="$STEP_LOG_DIR/${1//\//-}.log" rc=0
  : > "$log"
  case "$name" in
    spec/assertion-coverage) gate_assertion_coverage "$2" "$3" "$log" || rc=1 ;;
    spec/traceability) gate_traceability "$2" "$log" || rc=1 ;;
    test/red-green-integrity) gate_red_green "$2" "$3" "$log" || rc=1 ;;
  esac
  step_record "$name" "$rc"
}
