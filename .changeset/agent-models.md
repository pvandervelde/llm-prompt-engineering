---
"llm-prompt-engineering": minor
---

The Claude Code agents now set their own model instead of using the session's, which lowers the cost
of a pipeline run: Opus for requirements and design, Sonnet for planning, building, security
review and QA, and Haiku for Refactor, the Spec Reviewer, the Design Reviewer and the Verifier. When a result is weak, the Conductor runs
that phase again one model higher. Run `install.sh --force` once per machine to get this. To choose
another model, change the `model:` line in the agent's file.
