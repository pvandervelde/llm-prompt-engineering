---
"llm-prompt-engineering": minor
---

The Claude Code agents now set their own model instead of using the session's, which lowers the cost
of a pipeline run: Opus for design and planning, Sonnet for building, security review and QA, and
Haiku for the Spec Reviewer, Design Reviewer and Verifier. When a result is weak, the Conductor runs
that phase again one model higher. Run `install.sh --force` once per machine to get this. To choose
another model, change the `model:` line in the agent's file.
