---
"llm-prompt-engineering": minor
---

`workflow doctor` can now be told which workflow decides CI and which job reports it, with
`ci.workflow` and `ci.result_job` in `.tech-decisions.yml`. A repository that already runs the
checks as separate jobs collected by one result job no longer has to add a job that repeats them
to satisfy `doctor`. When both are set, `doctor` reads that one workflow: the result job must
exist, run even when another job fails (`if: always()`), and `needs` every other job in the
workflow, and with `--remote` it must itself be required to merge. Whether those jobs cover
`checks.full` is the repository's to keep true, and the `OK` says so. Without the settings,
`doctor` still looks for `workflow check` in the CI files, as before.
