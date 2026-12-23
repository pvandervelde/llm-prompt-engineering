---
"llm-prompt-engineering": minor
---

Decisions and controls that belong to the whole system now have an owner. A new
`tools/workflow/checklists.md` holds nine design questions (identity, retries, concurrency,
limits, schema changes, failure and so on) and fourteen required security controls. The
Architect answers every question in `docs/spec/cross-cutting.md`, and the Design and Spec
Reviewers block until it has. The Security Reviewer checks that each control exists in the whole
system and refuses bad input, not just that the diff looks right.

`workflow run` checks the control table in `docs/spec/security-controls.md`, and `workflow run
--release` fails if the table is missing or a control is still only planned. A plan that is
already under way needs the table before its release check can pass: ask the Security Reviewer to
create it.

The Tester and QA Engineer have rules against brittle tests. In Copilot, the Security Reviewer
and Design Reviewer now use a GPT model, so that reviews don't share the authors' blind spots;
change the `model:` line if your plan doesn't include it. Bootstrap also copies the workflow
README and checklists into the repo, because agents refer to them.
