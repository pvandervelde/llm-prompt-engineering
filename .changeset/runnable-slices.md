---
"llm-prompt-engineering": minor
---

The workflow now proves that the application runs. A new `RUN` phase before `VERIFY` executes
the repo's checks, a smoke command, and the demo of every finished slice; the exit codes decide
the result, and no agent can pass the phase by claiming success. `workflow check` runs the same
checks for developers and CI, and `workflow run --release` checks the whole plan at the end.
Every stub must now name the issue that will finish it (`STUB(<issue id>)`), and `workflow
complete` refuses a task with unticked items. The Task Planner plans thin, runnable slices, each
with a `demo` command, starting with a walking skeleton.

To adopt this in an already bootstrapped repo: copy the new `tools/workflow/` files, add the
`RUN` phase to `workflow/pipelines.yml`, add the `checks` and `run` blocks to
`.tech-decisions.yml`, and add an `issue:` to each task and a `demo:` to each unfinished software
task. `issue:` is the id in your tracker (GitHub, Jira, Azure DevOps, Linear, ...). Committed files
refer to it instead of the task id, because `.llm/tasks.md` isn't in Git. `workflow tasks next`
now reports `all-done` instead of `none-ready` once every task is done.
