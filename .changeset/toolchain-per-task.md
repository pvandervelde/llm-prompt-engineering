---
"llm-prompt-engineering": minor
---

Added: repositories with more than one stack are now supported. `workflow toolchain` resolves
the toolchain for each task from the manifest nearest to its files (tasks declare them in a new
`paths` field), and `workflow check`, `workflow run` and the hooks cover every stack, each in
its own folder. Single-stack repositories behave as before.

Upgrading: a repository with manifests for several toolchains now runs checks for all of them.
Each needs its commands in `.tech-decisions.yml` and its tools in CI. List manifests that
should not count in the new `toolchains.ignore`.
