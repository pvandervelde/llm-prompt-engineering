#!/usr/bin/env bash
# `workflow check` and `workflow run`: executes the repo's own commands and
# decides pass/fail from their exit codes, never from an agent's claim.
# Mirrors Run.ps1. Sourced by workflow.sh, which provides die, repo_root,
# json_escape, tasks_records, resolve_* and cmd_gate.

DEFAULT_FULL_CHECKS="format_check, lint, build, test, stubs"
DEFAULT_FAST_CHECKS="format_check, build"
DEFAULT_STUB_PATTERNS='NotImplementedException|NotImplementedError|todo![(]|unimplemented![(]|new Error[(].(TODO|[Nn]ot [Ii]mplemented)'
DEFAULT_STUB_EXCLUDE='**/*.md, docs/**, .llm/**, tools/workflow/**, **/test/**, **/tests/**, **/*.Tests/**, **/*Tests.cs, **/*_test.*, **/*.test.*, **/*.spec.*'

# ---- .tech-decisions.yml / task-record values ------------------------------

# Unquotes one YAML scalar and drops a trailing comment. null -> empty.
yaml_scalar() {
  local v="$1"
  if [[ "$v" =~ ^\"(.*)\"[[:space:]]*(#.*)?$ ]]; then
    v="${BASH_REMATCH[1]}"
    v="${v//\\\"/\"}"
    printf '%s' "${v//\\\\/\\}"
  elif [[ "$v" =~ ^\'(.*)\'[[:space:]]*(#.*)?$ ]]; then
    printf '%s' "${BASH_REMATCH[1]//\'\'/\'}"
  else
    v=$(printf '%s' "$v" | sed -E 's/(^|[[:space:]]+)#.*$//; s/[[:space:]]+$//')
    case "$v" in null|"~") ;; *) printf '%s' "$v" ;; esac
  fi
}

# The file with every list on one line, so that the readers, which work line by
# line, see "key: [a, b]" however the list was written: on one line, as brackets
# over several lines, or as "- item" lines. A list that can't be read that way
# becomes "key: <unreadable>", which is not the same as an empty one.
tech_lines() {
  awk '
    # A line without its comment. A quote only opens a string where a value can
    # start, so an apostrophe inside a word does not.
    function code(s,    i, c, q, prev, out) {
      prev = " "
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (q != "") { if (c == q) q = "" }
        else if ((c == "\"" || c == "\047") && index(" [,{", prev)) q = c
        else if (c == "#" && (prev == " " || prev == "\t")) break
        out = out c; prev = c
      }
      sub(/[ \t]+$/, "", out)
      return out
    }
    function trim(s) { sub(/^[ \t]+/, "", s); return s }
    function indent(s) { match(s, /^ */); return RLENGTH }
    # 1: one complete flat list; 0: not closed yet; -1: anything else.
    function closed(v,    i, c, q, prev, depth) {
      prev = " "
      for (i = 1; i <= length(v); i++) {
        c = substr(v, i, 1)
        if (q != "") { if (c == q) q = "" }
        else if ((c == "\"" || c == "\047") && index(" [,", prev)) q = c
        else if (c == "[") { if (++depth > 1) return -1 }
        else if (c == "]") { if (--depth == 0) return (i == length(v) ? 1 : -1) }
        prev = c
      }
      return 0
    }
    function after(i) { for (i++; i <= NR && trim(code(line[i])) == ""; i++); return i }
    # Joins the bracket list that starts with v on line i. Sets last.
    function flow(v, i) {
      while (closed(v) == 0 && i < NR) { i++; if (trim(code(line[i])) != "") v = v " " trim(code(line[i])) }
      last = i
      return closed(v) == 1 ? v : ""
    }
    # Joins the "- item" lines from line i on. Sets last.
    function block(i,    at, item, items) {
      at = indent(line[i])
      while (i <= NR && indent(line[i]) == at && trim(code(line[i])) ~ /^-([ \t]|$)/) {
        item = trim(substr(trim(code(line[i])), 2))
        if (item == "" || item ~ /^[\[{&|>]/ || item ~ /^("[^"]*"|\047[^\047]*\047|[^"\047]*):([ \t]|$)/) return ""
        items = items (items == "" ? "" : ", ") item
        last = i
        i = after(i)
      }
      # Something indented further belongs to the last item.
      if (i <= NR && indent(line[i]) > at) return ""
      return "[" items "]"
    }
    { sub(/\r$/, ""); line[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        c = code(line[i])
        if (c !~ /^ *[A-Za-z0-9_.-]+:([ \t]+\[.*)?$/) { print line[i]; continue }
        head = substr(c, 1, index(c, ":"))
        rest = trim(substr(c, index(c, ":") + 1))
        value = ""; last = i
        if (rest != "") {
          if (closed(rest) == 1) { print line[i]; continue }
          value = flow(rest, i)
        } else {
          j = after(i)
          next_ = j <= NR ? trim(code(line[j])) : ""
          if (next_ ~ /^-([ \t]|$)/ && indent(line[j]) >= indent(c)) value = block(j)
          else if (next_ ~ /^\[/ && indent(line[j]) > indent(c)) value = flow(next_, j)
          else if (head == "risk_paths:" && next_ != "" && indent(line[j]) > 0) value = ""
          else { print line[i]; continue }
        }
        if (value == "") print head " <unreadable>"
        else { print head " " value; i = last }
      }
    }
  ' "$1"
}

# Raw text of <block>.<key>, or of <block>.<sub>.<key> when $4 is given.
# Returns 1 when the key is absent, so "unset" and "null" stay distinct.
tech_raw() {
  local file="$1" block="$2" key="$3" sub="${4:-}" lines
  [ -f "$file" ] || return 1
  lines=$(tech_lines "$file")
  awk -v block="${block}:" -v key="$key" -v sub_="$sub" '
    { sub(/\r$/, "") }
    /^[^ #]/ { inb = (index($0, block) == 1); insub = 0; next }
    !inb { next }
    sub_ != "" && /^  [^ #]/ { insub = (index($0, "  " sub_ ":") == 1); next }
    {
      prefix = (sub_ == "" ? "  " : "    ") key ":"
      if ((sub_ == "" || insub) && index($0, prefix) == 1) {
        v = substr($0, length(prefix) + 1); sub(/^[ \t]+/, "", v)
        print v; found = 1; exit
      }
    }
    END { exit !found }
  ' <<< "$lines"
}

tech_value() {
  local raw
  raw=$(tech_raw "$@") || return 1
  yaml_scalar "$raw"
}

# Splits "[a, 'b']" or "a, b" into one unquoted item per line. A list that
# tech_lines could not read has no items.
split_list() {
  local raw item
  [ "$1" != "<unreadable>" ] || return 0
  raw=$(printf '%s' "$1" | sed -E 's/\][[:space:]]*#.*$/]/; s/^\[//; s/\][[:space:]]*$//')
  while IFS= read -r item; do
    item=$(yaml_scalar "$(printf '%s' "$item" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')")
    [ -z "$item" ] || printf '%s\n' "$item"
  done < <(printf '%s\n' "$raw" | tr ',' '\n')
}

# toolchains.detect as "<globs><tab><toolchain>" lines, in order.
detect_entries() {
  local lines
  lines=$(tech_lines "$1")
  awk '
      { sub(/\r$/, "") }
      /^[^ #]/ { inb = /^toolchains:/; ind = 0; next }
      inb && /^  [^ #]/ { ind = /^  detect:/; next }
      inb && ind && /- if_exists:/ { g = $0; sub(/^.*if_exists: */, "", g); gsub(/"/, "", g) }
      inb && ind && /^ +toolchain:/ { t = $2; gsub(/"/, "", t); print g "\t" t }
    ' <<< "$lines"
}

# repo_files <root> <config> <pattern>: files matching a glob, without those
# toolchains.ignore leaves out of toolchain detection.
repo_files() {
  local root="$1" file="$2" raw glob specs=()
  specs=(":(glob)$3")
  if raw=$(tech_raw "$file" toolchains ignore); then
    while IFS= read -r glob; do
      [ -z "$glob" ] || specs+=(":(exclude,glob)$glob")
    done < <(split_list "$raw")
  fi
  git -C "$root" -c core.quotePath=false ls-files -co --exclude-standard -- "${specs[@]}"
}

# First toolchains.detect entry with a matching file anywhere in the repo,
# else toolchains.default. Empty if neither resolves.
resolve_toolchain() {
  local root="$1" file="$2" globs name glob
  if [ -f "$file" ]; then
    while IFS=$'\t' read -r globs name; do
      while IFS= read -r glob; do
        [ -n "$glob" ] || continue
        if [ -n "$(repo_files "$root" "$file" "**/${glob}" | sed -n 1p)" ]; then
          printf '%s' "$name"
          return 0
        fi
      done < <(printf '%s\n' "$globs" | tr '|' '\n')
    done < <(detect_entries "$file")
  fi
  tech_value "$file" toolchains default || true
}

# A folder such as "[id]" must not be read as a pattern. Each special character
# becomes a class of its own: Git for Windows reads a backslash as a slash.
glob_escape() { printf '%s' "$1" | sed 's/[[*?]/[&]/g'; }

# The toolchain whose manifest sits directly in <dir> ("" for the root).
directory_toolchain() {
  local root="$1" file="$2" dir="$3" globs name glob prefix=""
  [ -z "$dir" ] || prefix="$(glob_escape "$dir")/"
  while IFS=$'\t' read -r globs name; do
    while IFS= read -r glob; do
      [ -n "$glob" ] || continue
      if [ -n "$(repo_files "$root" "$file" "${prefix}${glob}" | sed -n 1p)" ]; then
        printf '%s' "$name"
        return 0
      fi
    done < <(printf '%s\n' "$globs" | tr '|' '\n')
  done < <(detect_entries "$file")
  return 1
}

# "<toolchain><tab><directory>" for one path from the root: the manifest in the
# nearest folder at or above it wins, so each part of a mixed repository gets its
# own stack. Without one, the repository's toolchain. The path need not exist yet.
path_toolchain() {
  local root="$1" file="$2" path="${3%/}" dir name
  dir="$path"
  [ -d "$root/$path" ] || { dir="${path%/*}"; [ "$dir" != "$path" ] || dir=""; }
  [ "$dir" != "." ] || dir=""
  if [ -f "$file" ]; then
    while :; do
      if name=$(directory_toolchain "$root" "$file" "$dir"); then
        printf '%s\t%s\n' "$name" "${dir:-.}"
        return 0
      fi
      [ -n "$dir" ] || break
      case "$dir" in */*) dir="${dir%/*}" ;; *) dir="" ;; esac
    done
  fi
  printf '%s\t.\n' "$(resolve_toolchain "$root" "$file")"
}

# What check, run and the hooks cover, as "<toolchain><tab><folder>" lines. A
# repository with one toolchain is checked from its root. With several, each is
# checked in the topmost folders that hold its manifest. Empty if none resolves.
repo_stacks() {
  local root="$1" file="$2" globs name glob dir found="" stacks="" kept kept_dir covered
  if [ -f "$file" ]; then
    # "<folder><tab><toolchain>". The first detect entry wins a folder, and C
    # order puts "." and every parent before the folders inside it.
    found=$(while IFS=$'\t' read -r globs name; do
      while IFS= read -r glob; do
        [ -z "$glob" ] || repo_files "$root" "$file" "**/${glob}" \
          | sed -e '/\//!s/.*/./' -e 's#/[^/]*$##' -e "s/\$/"$'\t'"${name}/"
      done < <(printf '%s\n' "$globs" | tr '|' '\n')
    done < <(detect_entries "$file") | awk -F'\t' '!seen[$1]++' | LC_ALL=C sort -t $'\t' -k1,1)
  fi
  while IFS=$'\t' read -r dir name; do
    [ -n "$dir" ] && [ -d "$root/$dir" ] || continue
    covered=0
    while IFS=$'\t' read -r kept kept_dir; do
      [ "$kept" != "$name" ] || { [ "$kept_dir" != "." ] && [[ "$dir" != "$kept_dir"/* ]]; } || covered=1
    done <<< "$stacks"
    [ "$covered" -eq 1 ] || stacks+="${stacks:+$'\n'}${name}"$'\t'"${dir}"
  done <<< "$found"

  if [ -n "$stacks" ] && [ "$(cut -f1 <<< "$stacks" | sort -u | grep -c .)" -gt 1 ]; then
    printf '%s\n' "$stacks"
    return 0
  fi
  name=$(resolve_toolchain "$root" "$file")
  [ -z "$name" ] || printf '%s\t.\n' "$name"
}

# The toolchains in repo_stacks output, comma separated.
stack_toolchains() {
  [ -z "$1" ] || cut -f1 <<< "$1" | awk '!seen[$0]++' | paste -sd, -
}

# ---- test files ------------------------------------------------------------
# Shared with hook.sh (frozen tests) and the gates.

COMMON_TESTS='(^|/)tests?/|\.(test|spec)\.[jt]sx?$|Tests?\.cs$|_test\.go$|(^|/)test_[^/]*\.py$'
TEST_GLOBS=""
load_test_globs() {
  local root="$1" file="$2" toolchain dir raw glob prefix
  TEST_GLOBS=""
  while IFS=$'\t' read -r toolchain dir; do
    [ -n "$toolchain" ] || continue
    raw="$(tech_raw "$file" toolchains test_paths "$toolchain")" || continue
    # test_paths are relative to the stack's folder.
    prefix=""; [ "$dir" = "." ] || prefix="$(glob_escape "$dir")/"
    while IFS= read -r glob; do
      [ -z "$glob" ] || TEST_GLOBS+="$prefix$glob"$'\n'
    done < <(split_list "$raw")
  done < <(repo_stacks "$root" "$file")
}

# path_matches <path from the root> <glob, one per line>. A trailing "/" means
# everything below it.
path_matches() {
  local glob
  while IFS= read -r glob; do
    [ -n "$glob" ] || continue
    case "$glob" in */) glob="$glob*" ;; esac
    glob="/$glob"
    # "**/" also matches no folder at all; a "*" in case crosses slashes.
    # shellcheck disable=SC2254
    case "/$1" in ${glob//"/**/"//}|${glob//"/**/"//*/}) return 0 ;; esac
  done <<< "$2"
  return 1
}

# is_test <path from the root>: a usual test location, or one in test_paths.
is_test() {
  [[ "$1" =~ $COMMON_TESTS ]] || path_matches "$1" "$TEST_GLOBS"
}

# ---- step execution --------------------------------------------------------

STEP_TOTAL=0
STEP_FAILED=()
STEP_LOG_DIR=""

step_record() {
  local name="$1" rc="$2" log="$STEP_LOG_DIR/${1//\//-}.log"  # gate names have a slash
  STEP_TOTAL=$((STEP_TOTAL + 1))
  if [ "$rc" -eq 0 ]; then
    echo "PASS  ${name}" >&2
  else
    STEP_FAILED+=("$name")
    echo "FAIL  ${name} (exit ${rc}); last lines of ${log}:" >&2
    tail -n 20 "$log" | sed 's/^/      /' >&2
  fi
}

# step_command <name> <command> <timeout seconds, 0 for none> [folder]
step_command() {
  local name="$1" cmd="$2" limit="$3" dir="${4:-.}" rc=0 log="$STEP_LOG_DIR/$1.log"
  local wrap=()
  if [ "$limit" -gt 0 ]; then
    if command -v timeout >/dev/null 2>&1; then
      wrap=(timeout -k 10 "$limit")
    elif command -v perl >/dev/null 2>&1; then
      wrap=(perl -e 'alarm shift; exec @ARGV' "$limit")  # stock macOS has no timeout
    fi
  fi
  printf '$ %s\n' "$cmd" > "$log"
  [ "$dir" = "." ] || echo "(in $dir)" >> "$log"
  (cd "$ROOT_DIR/$dir" && ${wrap[@]+"${wrap[@]}"} bash -c "$cmd") < /dev/null >> "$log" 2>&1 || rc=$?
  case "$rc" in 124|137|142) echo "stopped: exceeded ${limit}s, or was killed" >> "$log" ;; esac
  step_record "$name" "$rc"
}

step_fail() {
  printf '%s\n' "$2" > "$STEP_LOG_DIR/$1.log"
  step_record "$1" 1
}

steps_begin() {
  ROOT_DIR="$1"
  STEP_LOG_DIR="$1/.llm/$2"
  mkdir -p "$STEP_LOG_DIR" || die "cannot create ${STEP_LOG_DIR}"
  rm -f "${STEP_LOG_DIR:?}"/*.log
  echo '*' > "$STEP_LOG_DIR/.gitignore"
}

failed_json() {
  local out="" n
  for n in ${STEP_FAILED[@]+"${STEP_FAILED[@]}"}; do out+="${out:+,}\"$(json_escape "$n")\""; done
  printf '[%s]' "$out"
}

# ---- stub scan -------------------------------------------------------------

# Files in git name work by its issue, never by its task id: .llm/tasks.md isn't
# in git, so nobody else could look the task up. Sets ISSUES_KNOWN and
# ISSUES_FINISHED, padded with spaces. An issue is finished when its last task
# is; <current task> counts as finished.
load_issues() {
  local current="$1" id status issue open=" "
  ISSUES_KNOWN=" "; ISSUES_FINISHED=" "
  [ -f "$ROOT_DIR/.llm/tasks.md" ] || return 0
  while IFS=$'\x01' read -r id _ _ _ _ status _ _ _ issue; do
    [ -n "$issue" ] || continue
    ISSUES_KNOWN+="$issue "
    [ "$status" = "done" ] || [ "$id" = "$current" ] || open+="$issue "
  done < <(tasks_records "$ROOT_DIR/.llm/tasks.md")
  for issue in $ISSUES_KNOWN; do [[ "$open" == *" $issue "* ]] || ISSUES_FINISHED+="$issue "; done
}

# step_stubs <tech file> <current task or empty> <release 0|1>
# Every stub must carry STUB(<issue id>) on its own line or the line above, and
# a task for that issue must still be open. With release=1 no stub may remain.
step_stubs() {
  local file="$1" current="$2" release="$3"
  local log="$STEP_LOG_DIR/stubs.log" patterns excludes specs=() item hits rc=0 bad=0
  patterns=$(tech_value "$file" stubs patterns) || patterns=""
  [ -n "$patterns" ] || patterns="$DEFAULT_STUB_PATTERNS"
  excludes=$(tech_raw "$file" stubs exclude) || excludes="$DEFAULT_STUB_EXCLUDE"
  while IFS= read -r item; do
    [ -n "$item" ] && specs+=(":(exclude,glob)${item}")
  done < <(split_list "$excludes")

  : > "$log"
  hits=$(git -C "$ROOT_DIR" -c core.quotePath=false grep -nIE --no-color --untracked -e "(${patterns}|STUB[(])" -- . \
    ":(exclude).tech-decisions.yml" ${specs[@]+"${specs[@]}"} 2>> "$log") || rc=$?
  if [ "$rc" -gt 1 ]; then
    echo "stub scan could not run; check stubs.patterns and stubs.exclude" >> "$log"
    step_record stubs "$rc"
    return 0
  fi

  local records="" rest hit path line owner why
  [ ! -f "$ROOT_DIR/.llm/tasks.md" ] || records=$(tasks_records "$ROOT_DIR/.llm/tasks.md")
  load_issues "$current"

  while IFS= read -r hit; do
    [ -n "$hit" ] || continue
    path="${hit%%:*}"; rest="${hit#*:}"; line="${rest%%:*}"; rest="${rest#*:}"
    owner=$(printf '%s\n' "$rest" | sed -nE 's/.*STUB[(]([^)]*)[)].*/\1/p')
    if [ -z "$owner" ] && [ "$line" -gt 1 ]; then
      owner=$(sed -n "$((line - 1))p" "$ROOT_DIR/$path" | sed -nE 's/.*STUB[(]([^)]*)[)].*/\1/p')
    fi
    why=""
    if [ "$release" -eq 1 ]; then why="stub remains at release"
    elif [ -z "$owner" ] || [ "$owner" = "unassigned" ]; then why="no owner; mark it STUB(<issue id>)"
    elif [[ "$ISSUES_FINISHED" == *" $owner "* ]]; then why="the work for issue ${owner} is finished"
    elif [ -n "$records" ] && [[ "$ISSUES_KNOWN" != *" $owner "* ]]; then why="no task in .llm/tasks.md has issue ${owner}"
    fi
    if [ -n "$why" ]; then
      bad=1
      printf '%s:%s: %s\n' "$path" "$line" "$why" >> "$log"
    fi
  done <<< "$hits"
  step_record stubs "$bad"
}

# ---- external claims -------------------------------------------------------

# One record per EXT-* yaml block in docs/spec/assumptions.md, joined by \x01:
# id, module, claim, status, source, version, checked.
claims_records() {
  local file="$1"
  [ -f "$file" ] || return 0
  awk '
    { sub(/\r$/, "") }
    /^```yaml$/ { inb = 1; split("", f); next }
    /^```$/ {
      if (inb && f["id"] ~ /^EXT-/)
        printf "%s\x01%s\x01%s\x01%s\x01%s\x01%s\x01%s\n", f["id"], f["module"], f["claim"], f["status"], f["source"], f["version"], f["checked"]
      inb = 0; next
    }
    inb && /^[a-z]+: */ {
      k = $0; sub(/:.*/, "", k); v = $0; sub(/^[a-z]+: */, "", v); sub(/[ \t]+$/, "", v)
      if (v ~ /^".*"$/) v = substr(v, 2, length(v) - 2)
      f[k] = v
    }
  ' "$file"
}

# Claims for one module as comma-separated JSON objects, for `context`.
claims_json() {
  local file="$1" want="$2" out="" id module claim status source version checked
  while IFS=$'\x01' read -r id module claim status source version checked; do
    [ -n "$id" ] && [ "$module" = "$want" ] || continue
    out+="${out:+,}$(printf '{"id":"%s","claim":"%s","status":"%s","source":"%s","version":"%s","checked":"%s"}' \
      "$(json_escape "$id")" "$(json_escape "$claim")" "$(json_escape "$status")" "$(json_escape "$source")" "$(json_escape "$version")" "$(json_escape "$checked")")"
  done < <(claims_records "$file")
  printf '%s' "$out"
}

CLAIMS_ASSUMED=()

# step_claims <current task or empty>
# Checks the record, not the truth of a claim: a verified claim must say where
# and when it was checked, a contradicted one blocks, and a task may only
# reference claims that exist. Assumed claims pass but are reported.
step_claims() {
  local current="$1" file="$ROOT_DIR/docs/spec/assumptions.md" log="$STEP_LOG_DIR/external-claims.log"
  local records refs="" ids=" " bad=0 id module claim status source version checked why ref
  records=$(claims_records "$file")
  if [ -f "$ROOT_DIR/.llm/tasks.md" ]; then
    while IFS=$'\x01' read -r id _ _ _ _ _ _ _ ref _; do
      [ -n "$id" ] || continue
      [ -n "$current" ] && [ "$id" != "$current" ] || refs+="$(split_list "$ref")"$'\n'
    done < <(tasks_records "$ROOT_DIR/.llm/tasks.md")
  fi
  [ -n "$records" ] || [ -n "${refs//$'\n'/}" ] || return 0

  : > "$log"
  while IFS=$'\x01' read -r id module claim status source version checked; do
    [ -n "$id" ] || continue
    why=""
    if [[ "$ids" == *" $id "* ]]; then why="duplicate id"
    elif [ -z "$module" ] || [ -z "$claim" ]; then why="module and claim are required"
    else
      case "$status" in
        assumed) CLAIMS_ASSUMED+=("$id") ;;
        contradicted) why="the source contradicts this claim; correct the spec" ;;
        verified)
          if [ -z "$source" ] || [ -z "$version" ] || ! [[ "$checked" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
            why="verified needs source, version and checked (YYYY-MM-DD)"
          fi ;;
        *) why="status must be assumed, verified or contradicted" ;;
      esac
    fi
    ids+="$id "
    [ -z "$why" ] || { bad=1; printf '%s: %s\n' "$id" "$why" >> "$log"; }
  done <<< "$records"
  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    [[ "$ids" == *" $ref "* ]] || { bad=1; printf '%s: referenced by a task but not in docs/spec/assumptions.md\n' "$ref" >> "$log"; }
  done <<< "$refs"
  step_record external-claims "$bad"
}

# step_controls <current task or empty> <release 0|1>
# Checks the CTRL-* rows of docs/spec/security-controls.md; the statuses are
# defined in tools/workflow/checklists.md.
step_controls() {
  local current="$1" release="$2" file="$ROOT_DIR/docs/spec/security-controls.md"
  local log="$STEP_LOG_DIR/security-controls.log" rows="" ids=" " records="" bad=0 id status evidence why owner
  [ ! -f "$file" ] || rows=$(awk -F'|' '
    { sub(/\r$/, "") }
    /^\| *CTRL-/ { for (i = 2; i <= 5; i++) gsub(/^[ \t]+|[ \t]+$/, "", $i); printf "%s\x01%s\x01%s\n", $2, $4, $5 }
  ' "$file")
  if [ -z "$rows" ]; then
    [ "$release" -eq 0 ] || step_fail security-controls "no CTRL- rows in docs/spec/security-controls.md; see workflow doc checklists"
    return 0
  fi
  [ ! -f "$ROOT_DIR/.llm/tasks.md" ] || records=$(tasks_records "$ROOT_DIR/.llm/tasks.md")
  load_issues "$current"

  : > "$log"
  while IFS=$'\x01' read -r id status evidence; do
    why=""
    if [[ "$ids" == *" $id "* ]]; then why="duplicate id"
    else
      case "$status" in
        implemented|"not applicable"|accepted) [ -n "$evidence" ] || why="'${status}' needs evidence or a reason" ;;
        "planned ("*")")
          owner="${status#planned (}"; owner="${owner%)}"
          if [ "$release" -eq 1 ]; then why="still planned at release"
          elif [[ "$ISSUES_FINISHED" == *" $owner "* ]]; then why="still planned, but the work for issue ${owner} is finished"
          elif [ -n "$records" ] && [[ "$ISSUES_KNOWN" != *" $owner "* ]]; then why="planned, but no task in .llm/tasks.md has issue ${owner}"
          fi ;;
        *) why="status '${status}' is not implemented, planned (<issue id>), not applicable or accepted" ;;
      esac
    fi
    ids+="$id "
    [ -z "$why" ] || { bad=1; printf '%s: %s\n' "$id" "$why" >> "$log"; }
  done <<< "$rows"
  step_record security-controls "$bad"
}

assumed_json() {
  local out="" n
  for n in ${CLAIMS_ASSUMED[@]+"${CLAIMS_ASSUMED[@]}"}; do out+="${out:+,}\"$(json_escape "$n")\""; done
  printf '[%s]' "$out"
}

# ---- commands --------------------------------------------------------------

# Runs each named check except `stubs`, which the callers handle, once for every
# stack in <stacks> (repo_stacks output).
run_checks() {
  local file="$1" stacks="$2" names="$3" name cmd toolchain dir step many=0
  if [ -z "$stacks" ]; then
    while IFS= read -r name; do
      [ "$name" = "stubs" ] || step_fail "$name" "no toolchain resolved; set toolchains.detect or toolchains.default in .tech-decisions.yml"
    done <<< "$names"
    return 0
  fi
  [[ "$stacks" != *$'\n'* ]] || many=1
  while IFS=$'\t' read -r toolchain dir; do
    while IFS= read -r name; do
      [ "$name" != "stubs" ] || continue
      step="$name"
      if [ "$many" -eq 1 ]; then
        step="$name-$toolchain"
        [ "$dir" = "." ] || step+="-${dir//[^A-Za-z0-9._-]/-}"
      fi
      cmd=$(tech_value "$file" toolchains "$name" "$toolchain") || cmd=""
      if [ -z "$cmd" ]; then
        step_fail "$step" "toolchains.${toolchain}.${name} has no command; set one, or remove ${name} from the checks list"
      else
        step_command "$step" "$cmd" 0 "$dir"
      fi
    done <<< "$names"
  done <<< "$stacks"
}

# Prints the check names for fast|full, one per line.
check_names() {
  local file="$1" mode="$2" raw
  if ! raw=$(tech_raw "$file" checks "$mode"); then
    raw="$DEFAULT_FULL_CHECKS"
    [ "$mode" != "fast" ] || raw="$DEFAULT_FAST_CHECKS"
  fi
  split_list "$raw" | awk '!seen[$0]++'
}

# Names become log file names, so anything but a plain key is refused.
require_check_names() {
  local names="$1" mode="$2"
  [ -n "$names" ] || die "checks.${mode} is empty in .tech-decisions.yml"
  if grep -qvE '^[A-Za-z0-9_-]+$' <<< "$names"; then
    die "checks.${mode} has an invalid check name in .tech-decisions.yml"
  fi
}

cmd_check() {
  local mode="full" only="" have_only=0 base="" name
  while [ $# -gt 0 ]; do
    case "$1" in
      --fast) mode="fast"; shift ;;
      --only) [ $# -gt 1 ] || die "check: --only needs a name"; only+=",$2"; have_only=1; shift 2 ;;
      --base) [ $# -gt 1 ] || die "check: --base needs a ref"; base="$2"; shift 2 ;;
      *) die "check: unknown argument $1" ;;
    esac
  done
  [ "$have_only" -eq 0 ] || [ "$mode" = "full" ] || die "check: use --only or --fast, not both"
  [ "$have_only" -eq 1 ] || [ -z "$base" ] || die "check: --base only applies to --only"
  local root file names stacks="" plain="" gates=""
  root="$(repo_root)"
  file="$root/.tech-decisions.yml"
  if [ "$have_only" -eq 1 ]; then
    mode="only"
    names=$(printf '%s' "$only" | tr ', \t' '\n' | awk 'NF && !seen[$0]++')
    [ -n "$names" ] || die "check: --only needs a name"
    while IFS= read -r name; do
      if [[ " $GATE_NAMES " == *" $name "* ]]; then gates+="$name"$'\n'
      elif [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]]; then plain+="$name"$'\n'
      else die "check: unknown check or gate $(json_escape "$name")"
      fi
    done <<< "$names"
    plain="${plain%$'\n'}"
  else
    names=$(check_names "$file" "$mode")
    require_check_names "$names" "$mode"
    plain="$names"
  fi
  # A gate on its own needs no toolchain.
  [ -z "$plain" ] || stacks=$(repo_stacks "$root" "$file")
  steps_begin "$root" check
  [ -z "$plain" ] || run_checks "$file" "$stacks" "$plain"
  if grep -qx stubs <<< "$plain"; then step_stubs "$file" "" 0; fi
  while IFS= read -r name; do
    [ -z "$name" ] || step_gate "$name" "$file" "$base"
  done <<< "$gates"

  local result="PASS"
  [ "${#STEP_FAILED[@]}" -eq 0 ] || result="FAIL"
  printf '{"result":"%s","mode":"%s","toolchain":"%s","steps":%s,"failed":%s,"logs":".llm/check"}\n' \
    "$result" "$mode" "$(json_escape "$(stack_toolchains "$stacks")")" "$STEP_TOTAL" "$(failed_json)"
  [ "$result" = "PASS" ]
}

# Runs the demo of every finished slice plus the current one (all, at release).
run_demos() {
  local current="$1" release="$2" limit="$3" smoke="$4"
  local records="" id status domain demo name seen=$'\n'"$4"$'\n'
  [ ! -f "$ROOT_DIR/.llm/tasks.md" ] || records=$(tasks_records "$ROOT_DIR/.llm/tasks.md")
  if [ "$release" -eq 1 ] && [ -z "$records" ]; then
    step_fail tasks "no structured tasks in .llm/tasks.md; nothing to release"
    return 0
  fi
  while IFS=$'\x01' read -r id _ _ _ _ status domain demo _; do
    [ -n "$id" ] || continue
    if [ "$release" -eq 1 ] && [ "$status" != "done" ]; then
      step_fail "task-${id//[^A-Za-z0-9._-]/-}" "task ${id} is not done (status: ${status})"
      continue
    fi
    [ "$status" = "done" ] || [ "$id" = "$current" ] || continue
    [ "$domain" != "infrastructure" ] || continue  # infra tasks have no RUN phase
    demo=$(yaml_scalar "$demo")
    name="demo-${id//[^A-Za-z0-9._-]/-}"
    if [ -z "$demo" ]; then
      if [ "$release" -eq 1 ] || [ "$id" = "$current" ]; then
        step_fail "$name" "task ${id} has no demo: command in .llm/tasks.md"
      else
        echo "NOTE  finished task ${id} has no demo: command" >&2
      fi
      continue
    fi
    case "$seen" in *$'\n'"$demo"$'\n'*) continue ;; esac
    seen+="$demo"$'\n'
    step_command "$name" "$demo" "$limit"
  done <<< "$records"
}

cmd_run() {
  local release=0 pipeline=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --release) release=1; shift ;;
      --pipeline) pipeline="$2"; shift 2 ;;
      *) die "run: unknown argument $1" ;;
    esac
  done
  local root file resolved name="" state_file="" block current_phase="" task=""
  root="$(repo_root)"
  file="$root/.tech-decisions.yml"

  if [ "$release" -eq 0 ]; then
    if [ -n "$pipeline" ]; then
      resolved=$(resolve_named_pipeline "$pipeline")
    else
      resolved=$(resolve_active_pipeline)
    fi
    name="${resolved%% *}"; state_file="${resolved#* }"
    [ -f "$state_file" ] || die "no state file for ${name}; run 'init' first"
    block=$(pl_pipeline_block "$(pipelines_file)" "$name")
    current_phase=$(state_get_field "$state_file" "Current Phase")
    [ "$(pl_phase_scalar "$(pl_phase_block "$block" "$current_phase")" agent)" = "engine" ] \
      || die "run: ${current_phase} is not an engine phase; run 'next' to see what is due"
    task=$(state_get_field "$state_file" "Task")
  fi

  local smoke not_runnable limit gate_json
  smoke=$(tech_value "$file" run smoke) || smoke=""
  not_runnable=$(tech_value "$file" run not_runnable) || not_runnable=""
  limit=$(tech_value "$file" run timeout_seconds) || limit=""
  [ -n "$limit" ] || limit=300
  [[ "$limit" =~ ^[1-9][0-9]*$ ]] || die "run: run.timeout_seconds must be a whole number of seconds"
  [ -z "$smoke" ] || [ -z "$not_runnable" ] || die "run: set run.smoke or run.not_runnable in .tech-decisions.yml, not both"
  if [ -z "$smoke" ] && [ -z "$not_runnable" ]; then
    [ "$release" -eq 0 ] || die "run: set run.smoke, or run.not_runnable with a reason, in .tech-decisions.yml"
    ENGINE_GATE=1
    gate_json=$(cmd_gate --pipeline "$name" --phase "$current_phase" --verdict BLOCKED)
    printf '%s,"reason":"run-not-configured","steps":0,"failed":[]}\n' "${gate_json%\}}"
    return 1
  fi

  local names
  names=$(check_names "$file" full)
  require_check_names "$names" full
  steps_begin "$root" run
  run_checks "$file" "$(repo_stacks "$root" "$file")" "$names"
  step_stubs "$file" "$task" "$release"
  step_claims "$task"
  step_controls "$task" "$release"
  if [ -n "$smoke" ]; then
    step_command smoke "$smoke" "$limit"
  else
    echo "NOTE  smoke not run: ${not_runnable}" >&2
  fi
  run_demos "$task" "$release" "$limit" "$smoke"

  local verdict="PASS"
  [ "${#STEP_FAILED[@]}" -eq 0 ] || verdict="FAIL"
  if [ "$release" -eq 1 ]; then
    printf '{"result":"%s","mode":"release","steps":%s,"failed":%s,"assumed":%s,"logs":".llm/run"}\n' \
      "$verdict" "$STEP_TOTAL" "$(failed_json)" "$(assumed_json)"
  else
    ENGINE_GATE=1
    gate_json=$(cmd_gate --pipeline "$name" --phase "$current_phase" --verdict "$verdict")
    local summary="${STEP_TOTAL} steps, ${#STEP_FAILED[@]} failed"
    [ "$verdict" = "PASS" ] || summary+=" (${STEP_FAILED[*]})"
    [ -n "$smoke" ] || summary+=", smoke skipped (run.not_runnable)"
    [ "${#CLAIMS_ASSUMED[@]}" -eq 0 ] || summary+=", unverified claims: ${CLAIMS_ASSUMED[*]}"
    summary+=", at $(git -C "$root" rev-parse --short HEAD 2>/dev/null || echo unborn)"
    state_append_existing_work "$state_file" "${current_phase}: ${summary}; logs in .llm/run"
    printf '%s,"steps":%s,"failed":%s,"assumed":%s,"logs":".llm/run"}\n' "${gate_json%\}}" "$STEP_TOTAL" "$(failed_json)" "$(assumed_json)"
  fi
  [ "$verdict" = "PASS" ]
}
