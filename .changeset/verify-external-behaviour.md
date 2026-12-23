---
"llm-prompt-engineering": minor
---

Agents now check how external systems behave instead of trusting the spec. The Tester, Coder
and Verifier each read the source for every external call, including the defaults it relies on,
and stop when the source contradicts the spec. Claims are recorded as `EXT-NNNN` blocks in
`docs/spec/assumptions.md`; `workflow context` returns them, and `workflow run` fails on
contradicted, incomplete or missing ones and reports those nobody has verified, which the
Conductor lists in the PR. The Architect also lists the decisions it is leaving open, and the
Planner assigns each one to a task.

The Tester and Verifier can now use the web. Existing specs keep working without any claims, but
the Design Reviewer and the Verifier will ask for them where a design or change relies on
external behaviour. `context` output has a new `external` list, and `run` output a new `assumed`
list.
