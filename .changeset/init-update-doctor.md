---
"llm-prompt-engineering": minor
---

Setting up and updating a repository is now safe on repositories that already exist.
`bootstrap-ai-repo` adds only what is missing, finds the toolchain anywhere in the repo
(including `.slnx`), and leaves existing git hooks in charge. The new `update` replaces the
framework's own files, keeps your settings, and stops without writing anything if an engine file
was edited locally. `--force` used to overwrite your settings; it now means `update`.

The new `workflow doctor` reports what is missing or wrong: changed engine files, checks without a
command, no smoke test, and CI that doesn't run `workflow check` or ignores its result. With
`--remote` it also checks that GitHub requires a check to merge.

`tools/workflow/files.md` explains every file the workflow uses. The starter files live once in
`tools/ai-bootstrap/templates/`, and `tech-decisions.yml` can be copied as it is into a repository
template. The default C# lint no longer needs Roslynator. Bootstrap no longer sets up Beads, which
no agent used.
