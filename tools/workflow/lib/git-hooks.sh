#!/usr/bin/env bash
# What the pre-commit and commit-msg hooks check besides the repository's own
# checks. Sourced by hook.sh, and called before it clears the variables git sets
# for a hook, because these read the staged files. Readers that stop early
# (`grep -q`) take a here-string, never a pipe: see the top of pipeline.sh.

check_staged() {
  local failed=0 large_files file size
  echo "🔍 Running pre-commit checks..."

  echo "  • Checking for secrets..."
  if ! command -v detect-secrets-hook >/dev/null 2>&1; then
    echo "    ⚠ detect-secrets not installed (optional but recommended)"
  elif [ ! -f ".secrets.baseline" ]; then
    echo "    ⚠ No .secrets.baseline found. Run: detect-secrets scan > .secrets.baseline"
  elif ! git diff --cached --name-only -z --diff-filter=d | xargs -0 detect-secrets-hook --baseline .secrets.baseline; then
    echo "    ✗ Potential secrets detected, or .secrets.baseline changed and must be staged"
    failed=1
  fi

  echo "  • Checking for large files..."
  large_files=$(git -c core.quotePath=false diff --cached --name-only --diff-filter=d | while IFS= read -r file; do
    [ -f "$file" ] || continue
    size=$(stat -f%z "$file" 2>/dev/null || stat -c%s "$file" 2>/dev/null || echo "0")
    [ "$size" -le 5242880 ] || echo "      $file ($((size / 1048576))MB)"
  done)
  if [ -n "$large_files" ]; then
    echo "    ✗ Large files detected (>5MB):"
    echo "$large_files"
    echo "      Consider using Git LFS or excluding from repo"
    failed=1
  fi

  echo "  • Checking for merge conflict markers..."
  # Added lines start with "+". "=======" alone is also a Markdown heading underline.
  if git diff --cached --no-color --no-ext-diff | grep -E '^\+(<<<<<<<|>>>>>>>)( |$)' >/dev/null; then
    echo "    ✗ Merge conflict markers found"
    failed=1
  fi

  return "$failed"
}

# check_message <file with the commit message>
check_message() {
  local message first_line length failed=0
  message=$(cat "$1") || return 1
  if grep -qE '^(Merge|Revert)' <<< "$message"; then return 0; fi

  echo "🔍 Validating commit message..."
  length=${#message}
  if [ "$length" -lt 15 ]; then
    echo "  ✗ Commit message too short ($length chars, need 15+)"
    echo "    Provide context: what changed and why"
    failed=1
  fi

  first_line="${message%%$'\n'*}"
  if grep -qiE '^(fix|update|change|wip|refactor|stuff|things|misc)$' <<< "$first_line"; then
    echo "  ✗ Commit message too vague: '$first_line'"
    echo "    Be specific: 'fix login validation' not just 'fix'"
    failed=1
  fi

  # Only advice, never a failure.
  if grep -qE '(migration|schema|terraform|\.sql$|infrastructure/)' <<< "$(git diff --cached --name-only)" \
    && ! grep -qiE '(ADR-[0-9]+|adr[- ]|decision record|see docs/)' <<< "$message"; then
    echo "  ⚠ Infrastructure/schema change detected"
    echo "    Consider referencing relevant ADR: 'See ADR-XXXX' or 'See docs/adr/...'"
  fi
  if [ "$message" = "$first_line" ] && [ "$length" -lt 60 ]; then
    echo "  ℹ Single-line commit. Consider adding:"
    echo "    - Why this change is needed"
    echo "    - What alternatives were considered"
    echo "    Example:"
    echo "      Fix login validation"
    echo ""
    echo "      The previous regex allowed invalid emails. Switched to"
    echo "      email-validator library for RFC compliance."
  fi

  if [ "$failed" -eq 1 ]; then
    echo ""
    echo "❌ Commit message validation failed"
    echo "   Update your message or use --no-verify to bypass (not recommended)"
    return 1
  fi
  echo "✅ Commit message validated"
}
