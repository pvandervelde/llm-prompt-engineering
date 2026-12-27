---
"llm-prompt-engineering": minor
---

Hooks now run the repository's own checks. `pre-commit` runs `workflow check --fast`, the new
`pre-push` runs the full check, and in Claude Code the Coder and Refactor agents run the quick
check before they finish. Tests are frozen in `GREEN` and `REFACTOR` for every tool, in commits as
well as edits, and the Tester can correct one while the gate is paused. `pre-commit` now really
stops conflict markers and new secrets; both checks used to pass always.

The text of the Copilot agents is generated from the Claude ones with
`scripts/sync-copilot-agents.sh`, and CI fails when they differ. The Conductor records defects that
got past the phase that should have caught them in `docs/escaped-defects.md`.
