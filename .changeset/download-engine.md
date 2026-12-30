---
"llm-prompt-engineering": minor
---

Repositories no longer contain a copy of the workflow engine. A new file, `.workflow-version`, names
the release to use, and small scripts in `tools/workflow/` download it once per machine and run it.
The commands and paths that CI, hooks and agents call stay the same. Changing version is a one-line
edit, which Renovate can propose with the preset `renovate/workflow-engine`.

New commands: `workflow doc` prints the manual, the checklists or the list of files, and `workflow
migrate-assertions` replaces the separate script. Without its own `workflow/pipelines.yml`, a
repository uses the engine's. In `workflow doctor`, the check `files` is now called `engine`.

Upgrading: repositories with a copied engine keep working. Run `bootstrap-ai-repo update` to convert
one; it stops if you edited the engine, and keeps your settings, edited hooks and edited pipeline.
Run `install.sh --force` once per machine, because the agents now read the checklists through the
engine. CI and new clones need access to github.com the first time they run.
