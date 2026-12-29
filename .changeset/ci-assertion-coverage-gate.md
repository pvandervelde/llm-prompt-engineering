---
"llm-prompt-engineering": minor
---

`workflow check --only <name>` runs just the named checks, and adds the first gate for CI,
`spec/assertion-coverage`: every active assertion must be named by a test. A repository lists the
gates it uses under `gates.required` in `.tech-decisions.yml`, and `workflow doctor` then fails
when CI doesn't run one. An optional `modules:` map limits the gate to the modules a branch
changed. Nothing changes for a repository that doesn't use these.
