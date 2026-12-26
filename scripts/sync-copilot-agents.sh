#!/usr/bin/env bash
# Generates the text of the Copilot agents from the Claude ones, so a change is
# made once. Dev-only: never distributed to other repos.
#
#   scripts/sync-copilot-agents.sh          rewrite agents/*.agent.md
#   scripts/sync-copilot-agents.sh --check  change nothing; fail if one is out of date
#
# Edit instructions in claude-agents/<name>.md. The frontmatter (model, tools,
# handoffs) of agents/<name>.agent.md is written by hand and kept as it is.
# Copilot agents without a Claude counterpart are not touched.
set -euo pipefail

CHECK=0
case "${1:-}" in
  "") ;;
  --check) CHECK=1 ;;
  *) echo "usage: sync-copilot-agents.sh [--check]" >&2; exit 2 ;;
esac

ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"
[ -d claude-agents ] && [ -d agents ] || { echo "run this inside the framework's own repository" >&2; exit 2; }

fail() { echo "error: $1" >&2; exit 1; }

frontmatter() { awk '{ sub(/\r$/, "") } { print } /^---$/ && ++n == 2 { exit }' "$1"; }
body() { awk '{ sub(/\r$/, "") } n >= 2 { print } /^---$/ && n < 2 { n++ }' "$1"; }

# swap <from> <to>: for text that only some agents have.
swap() { BODY="${BODY//"$1"/"$2"}"; }

# must_swap: for one agent's own difference. Fails when the text it replaces is
# gone, so a difference can't be lost silently when the Claude file changes.
must_swap() {
  [[ "$BODY" == *"$1"* ]] || fail "$NAME: text to replace not found, update scripts/sync-copilot-agents.sh: $1"
  swap "$1" "$2"
}

# Where the two tools really differ. Everything else must read the same.
translate() {
  local other
  for other in claude-agents/*.md; do
    other="$(basename "$other" .md)"
    [ "$other" = README ] || swap "\`$other.md\`" "\`$(copilot_name "$other").agent.md\`"
  done
  swap "via the Task tool" "via the agent tool"
  swap "the Task tool with a prompt" "the agent tool with a prompt"
  swap "Use \`WebFetch\`/\`WebSearch\`" "Use web search/fetch"
  swap "Use Read/Glob/Grep" "Use file reading and search"
  swap "*Note: the Conductor handles all inter-agent delegation. This agent does not invoke other agents directly.*" \
    "*Note: the Conductor handles delegation inside a pipeline. Outside one, use the handoffs declared above, if any.*"

  # Issue Tracker, Spec Tester and Code Reviewer exist only for Copilot.
  case "$NAME" in
    architect)
      must_swap "(\`BLOCKED\` findings routed back for the owning section)" \
        "(\`BLOCKED\` findings routed back for the owning section); optionally, Spec Tester (\`spec-feedback.md\`, on gaps found in the spec)" ;;
    coder)
      must_swap "Conductor (test suite, Standards block, catalog slice)" \
        "Conductor (test suite, Standards block, catalog slice); optionally, Issue Tracker (published issue, when tasks are tracked as GitHub Issues)" ;;
    infra-engineer)
      must_swap "Conductor (task, Standards block)" \
        "Conductor (task, Standards block); optionally, Issue Tracker (published issue, when tasks are tracked as GitHub Issues)" ;;
    interface-designer)
      must_swap "and Task Planner (\`docs/spec/interfaces/*.md\`, \`assertions.md\`)" \
        "Task Planner and, optionally, Spec Tester (both: \`docs/spec/interfaces/*.md\`, \`assertions.md\`)" ;;
    planner)
      must_swap "Codebase Surveyor (\`.llm/codebase-survey.md\`, both project types)" \
        "Codebase Surveyor (\`.llm/codebase-survey.md\`, both project types); optionally, Spec Tester (spec tests, when that path is used instead of Doc Writer DRAFT mode)"
      must_swap "no Spec Reviewer gate on this path)" \
        "no Spec Reviewer gate on this path); optionally, Issue Tracker (published GitHub issues)" ;;
    requirements-analyst)
      must_swap "Software Architect (\`docs/spec/requirements.md\`, seeded \`docs/spec/assumptions.md\`)" \
        "Software Architect (\`docs/spec/requirements.md\`, seeded \`docs/spec/assumptions.md\`); optionally Code Reviewer first, for a pre-architecture review of the requirements doc" ;;
    conductor)
      must_swap "means \`./tools/workflow/workflow.sh <command>\` run from" \
        "means \`./tools/workflow/workflow.sh <command>\` (or \`.\\tools\\workflow\\workflow.ps1 <command>\` on Windows) run from" ;;
  esac
}

copilot_name() { case "$1" in infra-engineer) echo infraengineer ;; *) echo "$1" ;; esac; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
stale=0; count=0
for source in claude-agents/*.md; do
  NAME="$(basename "$source" .md)"
  [ "$NAME" != README ] || continue
  target="agents/$(copilot_name "$NAME").agent.md"
  [ -f "$target" ] || fail "$target is missing; create it with the Copilot frontmatter, then run this again"
  [ "$(frontmatter "$target" | grep -c '^---$')" -eq 2 ] || fail "$target has no complete frontmatter"
  BODY="$(body "$source")"
  [ -n "$BODY" ] || fail "$source has no text below its frontmatter"
  translate
  {
    frontmatter "$target"
    printf '\n<!-- Generated from %s by scripts/sync-copilot-agents.sh. Edit that file, not this text. -->\n' "$source"
    printf '%s\n' "$BODY"
  } > "$TMP/out"
  count=$((count + 1))
  if tr -d '\r' < "$target" | cmp -s - "$TMP/out"; then continue; fi
  stale=1
  if [ "$CHECK" -eq 1 ]; then echo "out of date: $target"
  else cat "$TMP/out" > "$target"; echo "updated: $target"; fi
done

echo "$count agents compared"
if [ "$CHECK" -eq 1 ] && [ "$stale" -eq 1 ]; then
  echo "run: scripts/sync-copilot-agents.sh"
  exit 1
fi
