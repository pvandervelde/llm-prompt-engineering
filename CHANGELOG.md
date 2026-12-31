# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.10.0] - 2026-12-31

### Features
- add a Renovate preset that updates .workflow-version [eac116968a91a76056cfb5cd80e258850081f455]
- add check --only and the assertion-coverage gate for CI [fcf86239d6fcca163a892750aa5e90bf0cf499ce]
- add check --only and the assertion-coverage gate for CI (#98) [91c257c6232990df6afb19c874c75d158cc20a14]
- add scripts that download and run a named engine release [26182c20f8f6684a81edf5b3b3c9aa63d81e1ad1]
- add the coverage ratchet and mutation gates [11655e618f54c7d0c01e9357af79c33498df2b7b]
- add the coverage ratchet and mutation gates (#100) [9b72e72173462a98cf41bfee907a21465b1eaf13]
- add the security findings gate [1ce3b8b5d892bafc3e8d60b60ea819c32dd0cdc3]
- add the security findings gate (#101) [9551c228e1dfa77b692c688283b6ad849d2c7581]
- add the traceability and red-green integrity gates [d3f6c0ec2447914048ccfd22cb9f293de30bb52d]
- add the traceability and red-green integrity gates (#99) [71a69077dd62b288f7a60660efbb37aa8dec3063]
- download the workflow engine instead of copying it (#107) [b230e3f2dfe58c35c44638630d8c3716469dff71]
- let doctor check a named CI workflow and result job [66bfea422a4ab1416484b914f250f966d4401cc8]
- let doctor check a named CI workflow and result job (#88) [00ceb70f98de6621ff7dfc977eb26ca1d7fa951b]
- let the engine run from outside the repository [32c9119032a00abd02c2f565a8846e23b693ffc3]
- make bootstrap install the download scripts and convert copied engines [707c33b21695d9ad6f16461d80a1c66f882f07dd]
- make the agents read the engine's documents with workflow doc [27325a7d439095c4a96b1ba11186bc510d1987e5]
- run the Task Planner on Sonnet and Refactor on Haiku [146142a548feac823e814c432acac63c4352ddb3]
- set a model for each Claude Code agent [73e13cdbb5a01e7ca83b6a0e8494a7b24a0a6e95]
- set a model for each Claude Code agent (#111) [80e11f02c1c0af84c322435b09f6bf8c6b7ce56e]
- support repositories with more than one toolchain [3d4b28655e60c31bf7cd6c3b0ccd06e83b052df0]
- support repositories with more than one toolchain (#94) [05ea2c0e4946b988e331eb229cf8488249968953]
### Bug Fixes
- fail traceability when no assertion can be read [3e231c947a94051f0a6788ac931e1273e65c327a]
- keep grep quiet about binary files among the tests [983ac0d23a15feba2ec885a9c861e538176382d9]
- make the Coder and Verifier use the resolved toolchain [96766abb5500dda2346bef28b45e61eaeeff8d65]
- make the Coder and Verifier use the resolved toolchain (#93) [9ef201b58e556e97b9753b1425cacdb5ac3f9087]
- make the Tester use the resolved toolchain [aeca113f40330c2e340b094342111f04a9f768b8]
- make the Tester use the resolved toolchain (#90) [902ad19061d3f26cb6ffbc71dc115262a0b6e1ac]
- match folders with brackets in their name on Windows [5f54194b2d694c256b7e5f718cc59328c72cf80a]
- read lists that span several lines in .tech-decisions.yml [c2034b07f92133567f4c5334598ac192e2f6b9e4]
- read lists that span several lines in .tech-decisions.yml (#113) [ba8e0a3098822cad27602970cc99a1a14e5fa4f1]
- save the mutation tool's report file, not its console output [3c0f05b73a78457184de1618630a1b7084b4ecec]
- save the mutation tool's report file, not its console output (#105) [e53acf76812f51d7417aa89e5a2031f106ad9c23]
- score every language's mutants, and name a failed baseline [1b6c846f539caf3d75484a930c200656823403f3]
### Documentation
- **ai-bootstrap**: fix task-selection description per Copilot review [dbd9e546643673d69b3072db1a9972ce6ea8e164]
- add rollout and upgrade guidance for the CI gates [5b7a213d9a6b4a7da51f1e4970acfc09719d030e]
- copy the unreleased changesets into the changelog [97b794a8dc661d9c43d7bfebc18fd4d95f7dd275]
- design downloading the workflow engine instead of copying it [c990bd60d2ff6e0596b14f12a855180c0ad8de5e]
- explain engine versions, upgrading and converting a repository [52c84f636f54e67752e3459fd166c91f5d73f3ab]
- explain making releases and trying an unreleased engine [ace97ef3622cc75fd6dd812953e7d32ab410805f]
- explain making releases and trying an unreleased engine (#109) [36f48623061e193e9d8cdc819329aa624d7c899e]
- record that immutable releases are on [44abbdd5dcf312e61f84e3f555bfd2b74081db0d]
- record that immutable releases are on (#114) [b941cb3dcf3ce1975601b6d173eff432c24e588e]
- say to update the framework before trying a commit [223bea04312f705c1e3f5abdacf1e7735f16c59c]
- say where a required gate must run when ci.workflow is set [f398bce0f7eec3998303314cd8962011aa855899]
### Tests
- cover the scripts that download the engine [0bba7367c0aaddca5d04ecf00bed542515347531]
### Continuous Integration
- add ci-result aggregate job [41c377e52d564c15435236a7325fa915a642987d]
- add ci-result aggregate job (#84) [6156fd5a73eb779a992416b70d30e03fd7998963]
### Chores
- Add dev container [954e37e735f792ad4bd369719f01eea83aad8e79]
- Add dev container (#74) [6972de2f26d8d2ee35c7c61538794de48526663a]
- Check external behaviour at its source, not in the spec [631455c5e66eac502b70b58d8eea411865b6a706]
- Check external behaviour at its source, not in the spec (#78) [028f765210c95ed3979c15cb9938b286b1e08c81]
- Explain in the README how to use the agents [355f6d834cfe6e8c6d29ba8da7c14b421d2092f7]
- Explain in the README how to use the agents (#86) [ad81f2ad413eb840a57008fceff20b63b25d3f6a]
- Give system-wide decisions and security controls an owner [2b1035c032930b45894bf667c1dcf5325e07b4bd]
- Give system-wide decisions and security controls an owner (#79) [b9cab78f1662e2e5b18c7e20ce90c6aa22b0bd92]
- Keep this repository's own scripts out of tools/ [485b024885e18bc10f42853b8bbc48fa6ece7b2b]
- Make setting up and updating a repository safe, and add doctor [8dac33554eeab7d3d12d7c1e93efb41a523ce6cb]
- Make setting up and updating a repository safe, and add doctor (#80) [2a003f49b090b164628296fcae511d0838fb8c51]
- Make the workflow gate fail closed and add CI [ea6bb979eaa94a3385f38dad9e329403829da35b]
- Make the workflow gate fail closed and add CI (#76) [ef7b2d29485d3594d27d8ea798235e1f6149412a]
- Move Copilot's Verifier and Task Planner to Sonnet 5 [38424a3bb4e909ae9e8cc0c07e9d6e18ba109f96]
- Normalise line endings to LF and add .gitattributes [ac90fc7b5ff5999b91d85036c38e7ee4391801e7]
- Normalise line endings to LF and add .gitattributes (#73) [250e16a2ae198a6ff1546365e622a9a7b767d993]
- Prove the application runs before VERIFY [1cf28acb8a1d1ee813d088c516bd0345ebbae7b7]
- Prove the application runs before VERIFY (#77) [75d987fa616884926459d92d7117c321c17b6377]
- Refer to issues instead of task ids in committed files [5464c735cacc7f120a4a56d256a511973f77db92]
- Remove old Copilot/Roo rule-generator system (#71) [9d81b990c243dfd38cd0259dce6c2bf097b533c8]
- Remove the old Copilot/Roo rule-generator system and its dead references [9119108bf6be4c7b5da01cc5c0dbb98e031537c3]
- Run the repository's own checks from hooks and generate Copilot agents [6e64c4a45d3b25e699abca3ddd2f480e1769dbf2]
- Run the repository's own checks from hooks and generate Copilot agents (#81) [cbcf5ef40505335d6b1cbc5bc06b54435aaf31e3]
- Stop the Bash engine failing at random on a busy machine [8837c9a0bd98e9500b41865927bd41c9f0ce2e2b]
- Update dependency python to v3.15.3 [9bdb6d14eb280e42a2edd8211d35069b05103c34]
- Update dependency python to v3.15.3 (#87) [e3262771a143723ee64c7e1f16d245db5bb7d66c]
- configure release-regent [ae0fb725d3bcabf76ad909a91f45456037ddc050]
- configure release-regent (#106) [6e0a113d7584c752bde2542e1050731b95fe958e]
- merge master into the CI gates branch [e4cfc698a1d187051f975575f57d050352df59bd]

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

