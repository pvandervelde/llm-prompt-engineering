# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- The workflow now proves that the application runs. A new `RUN` phase before `VERIFY` executes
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

- Decisions and controls that belong to the whole system now have an owner. A new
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

- Agents now check how external systems behave instead of trusting the spec. The Tester, Coder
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

- Repositories with more than one stack are now supported. `workflow toolchain` resolves
  the toolchain for each task from the manifest nearest to its files (tasks declare them in a new
  `paths` field), and `workflow check`, `workflow run` and the hooks cover every stack, each in
  its own folder. Single-stack repositories behave as before.

  Upgrading: a repository with manifests for several toolchains now runs checks for all of them.
  Each needs its commands in `.tech-decisions.yml` and its tools in CI. List manifests that
  should not count in the new `toolchains.ignore`.

- `workflow doctor` can now be told which workflow decides CI and which job reports it, with
  `ci.workflow` and `ci.result_job` in `.tech-decisions.yml`. A repository that already runs the
  checks as separate jobs collected by one result job no longer has to add a job that repeats them
  to satisfy `doctor`. When both are set, `doctor` reads that one workflow: the result job must
  exist, run even when another job fails (`if: always()`), and `needs` every other job in the
  workflow, and with `--remote` it must itself be required to merge. Whether those jobs cover
  `checks.full` is the repository's to keep true, and the `OK` says so. Without the settings,
  `doctor` still looks for `workflow check` in the CI files, as before.

- `workflow check --only <name>` runs just the named checks, and adds the first gate for CI,
  `spec/assertion-coverage`: every active assertion must be named by a test. A repository lists the
  gates it uses under `gates.required` in `.tech-decisions.yml`, and `workflow doctor` then fails
  when CI doesn't run one. An optional `modules:` map limits the gate to the modules a branch
  changed. Nothing changes for a repository that doesn't use these.

- Two more gates for CI: `spec/traceability` fails when a test names an assertion that doesn't exist
  or is deprecated, and `test/red-green-integrity` fails when a commit other than a `test:` commit
  changes or deletes an existing test.

- Two more gates for CI, reading reports the CI job makes: `quality/coverage-ratchet` fails when line
  coverage (Cobertura) is lower than at the merge base, and `quality/mutation` fails when the changed
  source files score below `mutation_targets` in a cargo-mutants or Stryker report. A repository with
  more than one language lists a report for each.

- A `security/findings` gate for CI: it fails when a SARIF report made by a scanner in that job has
  an open Critical or High finding.

### Changed

- `workflow gate` now fails closed. A `FAIL` or `BLOCKED` verdict never advances the pipeline,
  even without a `--reason`; previously it could advance and open a PR. The command also rejects
  unknown verdicts, reasons the phase does not list, incomplete thresholds, and phases that are
  not current. The shell scripts are now executable, so `./tools/ai-bootstrap/install.sh` works
  as documented on Linux and macOS. Re-run the bootstrap script to update the engine in an
  already bootstrapped repo, but note that `--force` also overwrites `.tech-decisions.yml` and
  `workflow/pipelines.yml`: back up any customisations first.

- Setting up and updating a repository is now safe on repositories that already exist.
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

- Hooks now run the repository's own checks. `pre-commit` runs `workflow check --fast`, the new
  `pre-push` runs the full check, and in Claude Code the Coder and Refactor agents run the quick
  check before they finish. Tests are frozen in `GREEN` and `REFACTOR` for every tool, in commits as
  well as edits, and the Tester can correct one while the gate is paused. `pre-commit` now really
  stops conflict markers and new secrets; both checks used to pass always.

  The text of the Copilot agents is generated from the Claude ones with
  `scripts/sync-copilot-agents.sh`, and CI fails when they differ. The Conductor records defects that
  got past the phase that should have caught them in `docs/escaped-defects.md`.

### Fixed

- On a busy machine the Bash workflow engine sometimes stopped with exit code 141 and no
  message, although nothing was wrong.

- The Tester was told to use `cargo test` and `proptest` on every
  repository. It now takes its test commands and property library from the resolved toolchain,
  as the QA Engineer does, so .NET and TypeScript repositories get their own tools.

- The Coder and Verifier named tools for particular stacks. Both now take their test,
  lint and related commands from the resolved toolchain, so .NET repositories get a spec test
  command and TypeScript repositories are no longer told to run Jest.

- The QA Engineer now saves the report file that the mutation tool writes, instead of its console
  output, which isn't JSON and couldn't be read by the Verifier. The template's cargo-mutants command
  drops `--json`, which had no effect on a test run.

## [0.9.0] - 2026-10-19

### Added

- Added a one-time global install step (`tools/ai-bootstrap/install.sh` and `install.ps1`) for
  getting this repo's agent definitions onto your machine, distinct from bootstrapping a target
  repo. Running the installer copies `agents/*.agent.md` to `~/.copilot/agents/`,
  `claude-agents/*.md` to `~/.claude/agents/`, and (once any exist) `skills/<name>/` to both
  `~/.claude/skills/<name>/` and `~/.copilot/skills/<name>/`. Set `$COPILOT_HOME` to install
  Copilot agents somewhere other than `~/.copilot`. By default an existing destination file is
  left untouched with a notice rather than overwritten; pass `--force` (bash) or `-Force`
  (PowerShell) to overwrite. Both scripts also refuse to follow any symlink found in the source
  tree, rejecting it with an error instead of dereferencing it, to close off a path by which a
  planted symlink could copy an unrelated file into `~/.claude` or `~/.copilot`.

## [0.0.4] - 2025-06-29

### Added

- Initial public release
- Centralized LLM rules management system
- PowerShell script for generating LLM configuration files
- Custom AI assistant modes (Architect mode)
- Reusable prompt templates
- Comprehensive documentation and examples

### Changed

- Repository prepared for public release
- Updated README with proper project description
- Added contributing guidelines

### Fixed

- Documentation formatting and clarity
- Repository structure organization

## [1.0.0] - 2025-06-28

### Added

- Initial repository setup
- Apache 2.0 license
- Basic project structure
