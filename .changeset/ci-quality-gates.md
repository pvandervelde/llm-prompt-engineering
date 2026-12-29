---
"llm-prompt-engineering": minor
---

Two more gates for CI, reading reports the CI job makes: `quality/coverage-ratchet` fails when line
coverage (Cobertura) is lower than at the merge base, and `quality/mutation` fails when the changed
source files score below `mutation_targets` in a cargo-mutants or Stryker report. A repository with
more than one language lists a report for each.
