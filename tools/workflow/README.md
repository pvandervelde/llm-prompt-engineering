# Workflow Engine CLI

Two implementations of the same contract — `workflow.ps1` (requires the `powershell-yaml`
module: `Install-Module powershell-yaml`) and `workflow.sh` (bash, with a hand-rolled
extractor in `lib/pipeline.sh` scoped to exactly what `workflow/pipelines.yml` needs — not
a general YAML parser). Pick whichever matches your shell; both read the same
`workflow/pipelines.yml` and write the same state-file format, so a task started with one
can be resumed with the other.

A repository doesn't contain this engine. It has three small scripts in `tools/workflow/` that run
the release named in its `.workflow-version`; see [Engine version](#engine-version). Without a
`workflow/pipelines.yml` of its own, a repository uses the engine's.

All commands print one JSON object to stdout. Errors print `{"error": "..."}` and exit
non-zero. `check` and `run` also print progress to stderr.

## How It Fits Together

See also [claude-agents/README.md](../../claude-agents/README.md) for the agent roster
and handoff graph, and [workflow/README.md](../../workflow/README.md) for the phase graph
`pipelines.yml` encodes — this diagram is one level lower: the files and processes that
make the engine itself run.

```mermaid
flowchart LR
    subgraph Inputs
        PY["workflow/pipelines.yml<br/>(phase graph, gates, dispatch names)"]
        TD[".tech-decisions.yml<br/>(toolchains, checks, run, mutation_targets,<br/>criticality, classify, risk_paths)"]
        AS["docs/spec/assertions.md<br/>(YAML blocks, #59)"]
        TK[".llm/tasks.md<br/>(YAML blocks, #60)"]
    end

    subgraph Engine["Workflow Engine (either, same contract)"]
        SH["workflow.sh<br/>+ lib/*.sh"]
        PS["workflow.ps1<br/>+ lib/*.ps1"]
    end

    WS[(".llm/workflow-state.md<br/>or .llm/infra-workflow-state.md")]

    PY --> SH
    PY --> PS
    TD --> SH
    TD --> PS
    AS -.->|context| SH
    AS -.->|context| PS
    TK -.->|"tasks next"| SH
    TK -.->|"tasks next"| PS

    SH <--> WS
    PS <--> WS

    Cond["Conductor<br/>(claude-agents/conductor.md,<br/>agents/conductor.agent.md)"]
    Sub["Subagents<br/>(Tester, Coder, QA Engineer, ...)"]

    Cond -->|"init / next / gate /<br/>tier / complete / ..."| SH
    Cond -->|"same CLI calls"| PS
    Cond -->|"dispatch, with pre-extracted context"| Sub
    Sub -->|"verdict + findings"| Cond
```

A task started with one engine can be resumed with the other mid-pipeline — both read and
write the identical state-file format, and neither cares which one wrote what's already
there. Nothing here talks to GitHub or any other external system directly: `onPass:
open-pr` is a value the engine returns, not an action it performs — the Conductor is the
one that opens the PR.

## Task Lifecycle

One task, start to finish, from the Conductor's point of view:

```mermaid
sequenceDiagram
    participant H as Human
    participant C as Conductor
    participant W as workflow CLI
    participant S as State file
    participant A as Subagent

    H->>C: "implement task #42"
    C->>W: init --task 42 --pipeline software
    W->>S: write skeleton, resolve branch
    W-->>C: "{phase, agent, branch, stateFile}"
    C->>S: write Standards / Toolchain / Context (once, skipped on resume)
    C->>W: tier --files-changed N [--path ...] [--untested-module ...]
    W->>S: write Tier, Tier Reason
    W-->>C: "{tier, reason, overridden, rejectedOverride}"

    loop until status is complete
        C->>W: next
        W->>S: read Current Phase, Phases Done, Tier
        W-->>C: "{phases: [{phase, agent}, ...]}"
        par for each phase returned (more than one only in a parallel stage)
            C->>A: dispatch with pre-extracted context
            A-->>C: verdict + findings
            Note over C,W: if agent is "engine" (RUN), call run instead of dispatching and gating
            C->>W: gate --phase X --verdict V [--reason ...] [--actual N --target N]
            W->>S: record result; advance past the phase, or pause
            W-->>C: "{result: ADVANCE | PAUSE | FAIL, nextPhase, onPass}"
        end
        alt result is PAUSE or FAIL
            C->>H: relay the finding and the blocking reason
            H->>C: resolve, then resume
        end
    end

    C->>W: complete --task 42
    W->>S: set Status: complete; flip the task's checkbox/status
    W-->>C: "{status: complete, taskMarked}"
    C->>H: summary, and the PR link if the last onPass was open-pr
```

`tier` is optional and can run again later if the task's scope turns out to have grown —
see `tier`'s own section below for the override rules. Every other call in the loop is
mandatory: the Conductor never advances `Current Phase` itself, and never dispatches a
phase `next` didn't just return.

## Commands

### `init --task <id> --pipeline <software|infrastructure> [--slug <slug>]`

Resolves the working branch (create / use / ask, per the branch decision table that used to live in `tech-lead.md` Step 2b (now conductor.md) — see
`workflow/README.md`), writes the state-file skeleton, and returns the first phase:

```json
{"phase": "SPEC_REVIEW_GATE", "agent": "Spec Reviewer", "branch": "task/42-foo", "stateFile": "..."}
```

If the current branch doesn't resolve deterministically (wrong task's branch, or an
unrecognized branch that isn't an integration branch), it instead returns an `ask` payload
and exits `2` — the conductor must resolve this with the human before retrying:

```json
{"action": "ask", "reason": "wrong-task-branch", "currentBranch": "task/41-bar"}
```

`--slug` overrides the branch slug derived from `--task` when creating a new branch.

### `next [--pipeline <name>]`

Returns the phase(s) to run next. Normally one; two when the current stage has parallel
phases (e.g. `AUDIT` + `SECURITY`) and not all of them have gated clean yet:

```json
{"phases": [{"phase": "RED", "agent": "Tester"}], "contextRefs": ["<stateFile path>"]}
```

A `SPEC_REVIEW_GATE`-style conditional phase is skipped automatically (and `next` returns
the phase after it) when its `skipWhen` condition in `pipelines.yml` already holds — see
`workflow/README.md`. Once the pipeline is finished: `{"phases": [], "status": "complete", ...}`.

`--pipeline` is required only when both the software and infrastructure pipelines have an
in-progress state file at once; otherwise the engine infers it.

### `gate --phase <id> --verdict <value> [--reason <value> ...] [--actual <n> --target <n>] [--pipeline <name>]`

Applies the deterministic gate logic and returns one of `ADVANCE | PAUSE | FAIL`:

```json
{"result": "ADVANCE", "nextPhase": "GREEN", "onPass": null}
```

- `--verdict` (case-insensitive): `done`, `CLEAR`, `CLEAN`, or `PASS` for success; `BLOCKED`
  (always at least a `PAUSE`) or `FAIL` (never an `ADVANCE`) otherwise, with or without a
  `--reason`. Any other value is rejected.
- `--phase` must be a phase `next` would currently return. Gating a later phase, a phase that
  has already passed, or a finished pipeline is rejected and leaves the state file unchanged.
- `--actual`/`--target`: must be given together, as numbers. If `actual < target`, the result
  is always `FAIL` — **regardless of `--verdict`**. A threshold check cannot be talked past by
  a verdict string.
- `--reason`: each value must be one of the fixed set documented in `workflow/README.md`
  (`spec-gap`, `blocked`, `safety-critical-survivor`, `formal-counterexample`,
  `critical-finding`, `fail`) and listed in the phase's own `pauseWhen`; anything else is
  rejected outright. A listed reason gives `PAUSE` and is recorded under `## Blocking Issues`
  in the state file.
- On `ADVANCE` past a parallel stage (every phase in the group has now gated clean), the
  group's `## Blocking Issues` entries are cleared and `Status` returns to `in-progress`.
- `onPass` surfaces a declared side effect (currently only `open-pr`) for the conductor to
  perform — the engine itself never touches GitHub.

### `check [--fast] [--only <name>[,<name>] [--base <ref>]]`

Runs this repo's own checks and reports the outcome. It needs no active task, so developers
and CI can use the same command:

```bash
./tools/workflow/workflow.sh check          # checks.full
./tools/workflow/workflow.sh check --fast   # checks.fast
./tools/workflow/workflow.sh check --only lint,stubs   # just these (see Gates)
```

```json
{"result": "FAIL", "mode": "full", "toolchain": "dotnet", "steps": 5, "failed": ["lint"], "logs": ".llm/check"}
```

- `checks.fast` and `checks.full` in `.tech-decisions.yml` list keys from the resolved
  toolchain's block. Add your own check by adding a key there and naming it in the list.
  Without a `checks` block the defaults are `[format_check, build]` and
  `[format_check, lint, build, test, stubs]`.
- To use a script of your own, point a check at it (see below).
- Every check runs even if an earlier one failed. Output goes to `.llm/check/<name>.log`, and
  the end of each failing log is printed. Exits `1` if anything failed.
- A listed check with no command **fails**. Remove the name from the list if you don't want it.
- A repository with one toolchain is checked from its root. The toolchain is the first
  `toolchains.detect` entry matching a file anywhere in the repo, else `toolchains.default`.
  With more than one, see "Several stacks" below.
- Commands run through `bash` in `workflow.sh`, and in `workflow.ps1` on Linux/macOS. On
  Windows, `workflow.ps1` uses `cmd`.
- `stubs` is built in, see below.

**Several stacks.** When the manifests in a repository belong to different toolchains, `check`,
`run` and the hooks cover all of them. Each listed check runs once per stack, from the topmost
folder holding that toolchain's manifest: with `App.sln` at the root and `web/package.json`,
the .NET commands run at the root and the TypeScript commands in `web/`. Steps and logs are
named for the stack (`build-typescript-web`), and `toolchain` in the result lists them all
(`dotnet,typescript`).

- A folder with manifests for two toolchains counts for the one listed first in `detect`.
- A manifest inside a folder already covered by the same toolchain adds nothing, so a workspace
  or solution runs once.
- Every stack needs a command for every listed check, and CI needs every stack's tools.
- To leave a manifest out, such as a test fixture or a `package.json` that only holds tooling,
  list it in `toolchains.ignore`, as globs from the root:

  ```yaml
  toolchains:
    ignore: ["package.json", "tests/fixtures/**"]
  ```

**Toolchain per task.** `workflow toolchain --task <id>` (or `--path <path>`, repeatable) says
which toolchains a task needs, so that a frontend task in a .NET repository gets the frontend's
commands:

```json
{"toolchains":[{"toolchain":"typescript","directories":["web"],"paths":["web/src/app.ts"]}]}
```

It reads the task's `paths` in `.llm/tasks.md`. For each path, the `toolchains.detect` match in
the nearest folder at or above it wins; two matches in one folder go by their order in `detect`.
With no match up to the root, the repository's toolchain is used. A task that spans stacks gets
one entry for each. With no paths at all the answer carries `"reason":"no-paths"`.

**Your own script.** What the checks are is up to your repository. If it already has a script
that runs them, add it to your toolchain's block and list it:

```yaml
toolchains:
  dotnet:
    # ...keep the other commands: agents use `test`, `mutation` and so on by name
    all:   "./scripts/check.sh"
    quick: "./scripts/check.sh --fast"
checks:
  fast: [quick]
  full: [all, stubs]
```

The script must exit non-zero when anything fails. It counts as one check, with one result and one
log. List the commands separately if you want a result for each.

**Stubs.** Unfinished code (`NotImplementedException`, `todo!()`, `new Error("TODO")`, ...) must
name the issue that will finish it, on the same line or the line above. Mark fakes and hardcoded
results the same way:

```csharp
throw new NotImplementedException(); // STUB(#123): secrets come from AWS
```

The marker holds the id from your issue tracker (`#123`, `PROJ-45`), not a task id:
`.llm/tasks.md` isn't in Git, so nobody else could look that up. Each task record links the two
with its `issue` field.

The check fails when a stub has no owner, when every task for its issue is finished, or when no
task in `.llm/tasks.md` has that issue. If
`.llm/tasks.md` isn't there (usual in CI), only a missing owner is reported. Override the
search with `patterns` (one extended regex) and `exclude` (a list of globs, which replaces the
default list of tests and docs) under `stubs:` in `.tech-decisions.yml`.

#### `--only` and gates

`--only` runs just the named checks, and reports `"mode": "only"`. A name is a key from your
toolchain, `stubs`, or a **gate**. It can't be combined with `--fast`.

A gate is a check for CI that doesn't rely on what an agent reported: it reads committed files and
git history. A plain `check` and the hooks never run one. A gate whose input is missing **fails**.

| Gate | Fails when |
|---|---|
| `spec/assertion-coverage` | An active assertion in `docs/spec/assertions.md` is named by no test |
| `spec/traceability` | A test names an assertion that doesn't exist or is deprecated, or there are no assertions to check against |
| `test/red-green-integrity` | A commit other than a `test:` commit changes or deletes an existing test |
| `quality/coverage-ratchet` | Line coverage is lower than at the merge base |
| `quality/mutation` | The mutation score of the changed source files is below a target |
| `security/findings` | A scanner report has an open Critical or High finding |

Before turning one on in a repository that already has code, read
[Rolling out in an existing repository](#rolling-out-in-an-existing-repository).

**`spec/assertion-coverage`**

- Active means the assertion's YAML block has no `status: deprecated`. A `### ASSERT-` heading
  without a YAML block fails: run `migrate-assertions` once.
- A test names `ASSERT-0071` with `assert_0071`, `ASSERT-0071` or `Assert0071`, in any case, in a
  file with a usual test name or folder, or one matching the toolchain's `test_paths`. Comment
  lines don't count. It doesn't parse the language, so a string or a trailing comment does count.
  Rust tests inside source files are only seen if `test_paths` includes those files.
- **Which assertions.** All of them, unless `modules:` says which paths make up a module; then
  that module's assertions are skipped when none of those paths differ from the base. Without
  `modules:`, a pull request that adds assertions before their tests fails.

  ```yaml
  modules:
    auth: ["src/auth/**"]
  ```

- **The base** is `--base`, else the pull request's target branch (`GITHUB_BASE_REF`), else
  `origin/HEAD`. It is only needed when a module is mapped. In CI, check out the full history:

  ```yaml
  - uses: actions/checkout@v4
    with:
      fetch-depth: 0
  - run: bash tools/workflow/workflow.sh check --only spec/assertion-coverage
  ```

**`spec/traceability`** reads the same test files and names as above, but only numbers of four
digits or more, so a helper such as `assert_200()` isn't taken for an assertion. It doesn't read
`.llm/tasks.md`, which isn't committed. Assertions written in another format (`RCA-001`, say) aren't
read, so a file with only those has nothing to trace to, and fails.

**`test/red-green-integrity`** looks at each commit from the base to `HEAD`. A commit whose subject
doesn't start with `test:` or `test(scope):` may add test files, but not change or delete one. It
always needs a base and full history. Its limits:

- Squashing the branch before CI runs hides what happened in each commit. Squashing at merge is fine.
- A weakened test committed as `test:` passes. It is then a commit of its own that a reviewer can see.
- Merge commits are not looked at, so a change made while resolving a conflict passes.
- Any file in a test folder counts, so a bot that updates one there needs a `test:` subject.
- Rust tests inside source files are not protected unless `test_paths` includes those files.

**Quality gates** read reports that your CI job makes; the engine doesn't run the tools. A missing
report fails, and so does one that is committed, because it may be stale.

```yaml
gates:
  coverage:
    report: coverage/head.xml
    base_report: coverage/base.xml
  mutation:
    report: mutants.out/outcomes.json
```

**`quality/coverage-ratchet`** compares the `line-rate` of two Cobertura reports: `cargo llvm-cov
--cobertura`, `dotnet test --collect:'XPlat Code Coverage'` and Vitest's `cobertura` reporter all
write one. CI makes the base report by checking out the merge base (`git merge-base origin/main
HEAD`) and running coverage there. Copy each report to a fixed path if the tool picks its own.

**`quality/mutation`** reads `outcomes.json` from cargo-mutants, or the JSON report of Stryker.NET
or StrykerJS (`reports/mutation/mutation.json` by default).

- It covers every toolchain the repository uses that has a `mutation_engine`. With more than one
  language, list the reports:
  `report: [mutants.out/outcomes.json, web/reports/mutation/mutation.json]`. A language with no
  changed source file needs no report; a changed one does.
- It scores the source files that differ from the base, leaving out tests, and groups them by
  `criticality` (first match wins, else `domain_logic`). Each group must reach
  `mutation_targets.<engine>.<class>`. Timeouts count as detected; unviable and ignored mutants
  don't count.
- It fails when a changed language has no mutant in any of its changed files, when a mutant's result
  is unknown, or when cargo-mutants' unmutated test run failed.
  A changed file without mutants is only noted when others have some, so check that CI mutates
  everything that changed.
- When no source file changed, it passes without a report.
- Give it the report **file**, not the tool's console output, which isn't the report:
  `mutants.out/outcomes.json` (cargo-mutants), `reports/mutation/mutation.json` (StrykerJS), or
  `reports/mutation-report.json` below the `--output` folder (Stryker.NET).
- Stryker reports hold absolute paths. Run Stryker and the gate on the same checkout path; if
  Stryker runs in a container, mount the repository at that path, or no file matches.
- The Bash version needs `jq`.

**`security/findings`** reads SARIF 2.1.0 reports that your scanners make in the CI job (Semgrep,
Trivy, CodeQL and others write it). It never reads the Security Reviewer's report.

```yaml
gates:
  security:
    reports: [results/semgrep.sarif, results/trivy.sarif]
```

- A finding counts when its rule's `security-severity` is 7.0 or more (High or Critical, as GitHub
  grades it). A finding without a score counts when its level is `error`.
- A finding the report marks as suppressed, and not rejected or under review, is resolved. That
  includes in-source suppressions such as `nosemgrep`, so review those.
- It looks at every finding in the report, not only those in changed files.
- A missing, committed or unreadable report fails, and so does a scan that says it didn't finish.
- The Bash version needs `jq`.

If GitHub code scanning is on, its merge protection covers the same ground without this gate.

**Requiring gates.** List the ones you use, and `doctor` fails when CI doesn't run
them:

```yaml
gates:
  required: [spec/assertion-coverage]
```

A failing job only stops a merge when it is required: a repository admin adds it to the branch's
required status checks (or your result job's `needs`). `doctor --remote` reports what is required.

### `run [--release] [--pipeline <name>]`

Executes the `RUN` phase. Its exit codes are the verdict: `gate` refuses any phase whose
`agent` is `engine`. In order it runs:

1. every check in `checks.full`, plus the stub scan, which also rejects stubs owned by the
   current task
2. the external-claims check, if there are any claims (see [External claims](#external-claims))
3. the security-controls check, if `docs/spec/security-controls.md` has `CTRL-` rows (see
   [checklists.md](checklists.md))
4. `run.smoke`, which must start the application with production-like configuration, exercise
   it, stop it, and exit non-zero on any failure
5. the `demo:` command of every finished task in `.llm/tasks.md`, and of the current one

```json
{"result": "ADVANCE", "nextPhase": "VERIFY", "onPass": null, "steps": 9, "failed": [], "assumed": ["EXT-0002"], "logs": ".llm/run"}
```

- Any failure gives `FAIL` and exit `1`, and leaves `RUN` as the current phase.
- With neither `run.smoke` nor `run.not_runnable` set, the result is `PAUSE` with
  `"reason": "run-not-configured"`. `not_runnable` (a reason, for a library for example) skips
  only the smoke command, and the skip is recorded in the state file.
- A structured task without a `demo:` fails when it is the current task. Finished tasks without
  one are only noted, so plans made before this field existed can continue.
- Smoke and demo commands are stopped, and fail, after `run.timeout_seconds` (default 300).
- `--release` needs no active task. It runs all of the above for the whole plan, and also fails
  if any task isn't `done`, any non-infrastructure task has no demo, any stub remains, or any
  security control is missing or still `planned`.

### `doctor [--remote]`

Reports what is missing or wrong in this repository's workflow setup. It only reads, and needs no
active task. Each finding is a line on stderr; stdout has the summary:

```json
{"result": "FAIL", "failed": ["ci"], "warnings": ["run"]}
```

| Check | `FAIL` (exit `1`) | `WARN` (exit `0`) |
|---|---|---|
| `engine` | `.workflow-version` is missing or names no release, or a script in `tools/workflow/` is missing | A script in `tools/workflow/` isn't the one that belongs to this engine: run `bootstrap-ai-repo update` |
| `pipeline` | | The software pipeline has no `RUN` phase |
| `checks` | No toolchain, an empty check list, or a listed check without a command | |
| `run` | | Neither `run.smoke` nor `run.not_runnable` is set |
| `ci` | No CI file calls `workflow check`, or its result is ignored with `\|\|`. With a named result job: the workflow or the job is missing, the job has no `if: always()`, or its `needs` leaves another job in that workflow out | Only `check --fast` is called, or the CI file lets a step fail |
| `gates` | A gate in `gates.required` is unknown, no CI file runs it with `check --only` (only `ci.workflow`, when set), or its result is ignored with `\|\|` | The CI file that runs it lets a step fail |
| `hooks` | | The hooks in `.githooks` are off in this clone |
| `merge` | With `--remote`: no check is required to merge into the default branch, or a named result job isn't one of them | The rules couldn't be read |

A `check --only` line doesn't count as running `workflow check`. `gates` is only reported when
`gates.required` lists something, and only sees a command written on one line, with the gate's
name in it (not from a matrix variable).

`ci` looks for the command in the CI files themselves. If your CI calls it through another script,
`doctor` can't see that. It never changes CI: that belongs to your repository or its template.
`--remote` asks GitHub through your signed-in `gh`; nothing else in the engine uses the network.
`doctor` also says when the repository has its own pipeline file. It doesn't report a newer release.

If CI runs the checks as separate jobs collected by one result job, name that job in
`.tech-decisions.yml` instead of adding a job that repeats them:

```yaml
ci:
  workflow: ".github/workflows/pr.yml"
  result_job: "ci-result"
```

`doctor` then reads that one workflow rather than searching for `workflow check`: the job must
exist, run even when another job fails (`if: always()` or `if: !cancelled()`), and `needs` every
other job in the workflow, so no failure can bypass it. With `--remote` the result job itself must
be required to merge. Whether those jobs cover `checks.full` is yours to keep true -- `doctor`
cannot see inside them, and says so. Set both keys or neither; one alone is a `FAIL`.

### `complete --task <id> [--pipeline <name>]`

Only succeeds once the pipeline has reached its last phase (state file's `Current Phase` is
the sentinel `DONE`); otherwise it refuses with an error naming the phase still outstanding.
It also refuses while the task has unticked `- [ ]` items beneath it, and names them.
Marks the task's checkbox in `.llm/tasks.md` (`- [ ] <id> ...` → `- [x] <id> ...`) and, if
that id has a structured task record (#60), flips its `status:` field to `done` too — then
sets the state file's `Status` to `complete`.

### `classify [--task <id>] [--path <p> ...]`

Replaces the hand-written Frontend/Backend/Infrastructure prose tables that used to live in
`tech-lead.md` Step 2 and `planner.md`'s old Project Type Detection section (both now
`conductor.md`). Returns:

```json
{"domain": "backend", "paths": [{"path": "docs/spec/interfaces/auth-operations.md", "domain": "backend"}]}
```

`domain` is `frontend`, `backend`, `infrastructure`, or `ambiguous`. Resolution is glob-based
against the `classify:` block in `.tech-decisions.yml` (`frontend:`, `backend:`,
`infrastructure:` — each an inline list of path globs; see the block
`tools/ai-bootstrap/bootstrap-ai-repo.ps1`/`.sh` generate). `--path` can be given directly
(repeatable); `--task <id>` instead scans that task's block in `.llm/tasks.md` for
`docs/spec/...`-looking references and classifies those — a best-effort text scan today,
exact once structured `specRefs` fields exist.

`ambiguous` is returned — never an error — when: no path resolves at all, a path matches
more than one domain's globs, two resolved paths disagree, or `.tech-decisions.yml` doesn't
exist yet. This is deliberate: `ambiguous` is the one case the old prose got right (ask the
human once) and the only case that should still reach one.

### `context --module <name> [--agent <name>] [--task <id>]`

Queries the fenced ```yaml blocks in `docs/spec/assertions.md` (see #59) instead of asking
an LLM to read and filter the file fresh on every task — this is what used to be tech-
lead.md's "extract only the assertions that reference the module(s) this task touches, and
tag each as `[security]` if..." step. Returns:

```json
{"module": "auth", "assertions": [{"id": "ASSERT-0001", "module": "auth", "tags": "[security]", "given": "...", "when": "...", "then": "...", "and": "", "requirementRef": "REQ-0001"}], "external": []}
```

- `--module` (required): exact match against each assertion's `module:` field.
- `--agent security-reviewer` (or `"Security Reviewer"`): additionally filters to only
  assertions whose `tags` contains `security` — the subset Security Reviewer gets.
- `--task` is accepted for logging/audit purposes only; module resolution is always via
  `--module`, not derived from the task. Structured task records (#60) carry `domain`, not
  a module name matching `assertions.md`'s `module:` field, so this still isn't automatic.
- `external` lists the module's external claims (see [External claims](#external-claims)),
  each with `id`, `claim`, `status`, `source`, `version` and `checked`.
- Both lists are empty, never an error, when their file doesn't exist or nothing matches
  `--module`.

### `tasks next`

Queries the fenced ```yaml task blocks in `.llm/tasks.md` (see #60) instead of hand-
sequencing the task list — this is what used to be planner.md's "Core/shared types →
Domain types → Port interfaces → ..." prose. Returns the first task (in file order) that
isn't `done`/`blocked` and whose every `deps` entry is `done`:

```json
{"task": {"id": "1.1", "title": "Domain types", "deps": "1.0", "criticality": "domain_logic", "specRefs": "...", "status": "ready", "domain": "backend", "demo": "./scripts/demo/sign-in.sh", "externalRefs": "EXT-0001", "issue": "#123"}}
```

- `{"task": null, "reason": "all-done"}` when every task is done: time for `run --release`.
- `{"task": null, "reason": "none-ready"}` when tasks remain but each is blocked, or waiting on
  something not yet done.
- `{"task": null, "reason": "cycle-detected", "cycle": "1.0 -> 1.1 -> 1.0"}` if `deps` forms
  a cycle anywhere in the file — checked across the whole graph before picking a task, not
  just the one that happened to be selected, so a cycle elsewhere can't hide behind an
  unrelated ready task.
- `{"task": null, "reason": "no-tasks-file"}` / `"no-structured-tasks"` when `.llm/tasks.md`
  doesn't exist, or exists but has no yaml blocks yet (pre-#60 prose-only file).

`workflow complete` (above) also flips a matching task record's `status` to `done`
alongside the prose checkbox it already updated.

If `docs/spec/assertions.md` predates this schema (prose only, no yaml blocks), run
`workflow migrate-assertions` once to back-fill them — idempotent, safe to
run again on a partially-migrated file.

### `tier --files-changed <n> [--path <p> ...] [--untested-module <m> ...] [--override <tier>] [--pipeline <name>]`

Computes the task's risk tier deterministically (see #61 — three fixed tiers, not AWS's
weighted composite) and records it on the active pipeline's state file for every later
`gate`/`next` call to read. Returns:

```json
{"tier": "elevated", "reason": "touches a risk_paths-tagged path", "overridden": false, "rejectedOverride": null}
```

- **minimal**: `--files-changed` is `<=3`, no `--path` matches `.tech-decisions.yml`'s
  `risk_paths:` glob list, and no `--untested-module` was given.
- **elevated**: any `--path` matches `risk_paths:`, OR `--files-changed` is `>15`, OR any
  `--untested-module` was given — checked in that order, so the reason reported is always
  the first one that applies.
- **standard**: everything else.
- `risk_paths:` can be written as any YAML list of globs. A value that can't be read as one stops
  `tier` with an error rather than counting as an empty list.
- `--override <tier>`: a human can move the tier up at any time — `overridden` becomes
  `true` and `reason` records the natural tier it moved from. Moving it *down* out of an
  **elevated** tier triggered by a `risk_paths` match is refused outright (not just
  discouraged): `tier` stays `elevated`, `overridden` stays `false`, and
  `rejectedOverride` carries the refusal message. This is a hard rule, not a default —
  there is no flag that bypasses it.
- Requires an active, unfinished pipeline (same resolution as `gate`/`next`/`complete`) —
  the tier is written into *that* task's state file as `**Tier:**` / `**Tier Reason:**`.
- A phase's `skipOnTier` list in `pipelines.yml` (see `workflow/README.md`) is checked
  lazily by `next`, not by `tier` or `gate` — `gate` always advances to the next phase in
  sequence regardless of tier; it's the *next* `next` call that marks a `skipOnTier`-listed
  phase done without dispatching its agent, before returning what's still pending. Run
  `tier` any time before the phase it should affect is first requested via `next`.

### `doc <readme|checklists|files>`

Prints this manual, the [design and security checklists](checklists.md), or the
[list of files](files.md) the workflow uses, in the version the repository runs.

### `migrate-assertions [<file>]`

Adds YAML blocks to an assertions file written before they existed (default
`docs/spec/assertions.md`). Prints text, not JSON.

### `hook <mode>`

What the hooks call, through `tools/workflow/hook.sh`. See [Hooks](#hooks). Bash only.

## External claims

The spec says what we want. It is not evidence of how an API, library or cloud service behaves,
so anything the design relies on there is recorded as a claim in `docs/spec/assumptions.md`,
under `## External Claims`:

````markdown
### EXT-0001: Audit log order

```yaml
id: EXT-0001
module: audit-poller
claim: "Entries come back newest first unless order=asc is sent"
status: verified
source: https://example.com/docs/audit-log#order
version: "v3"
checked: 2026-01-15
evidence: tests/fixtures/audit-log-page1.json
```
````

| Field | Meaning |
|---|---|
| `id` | `EXT-NNNN`, never reused |
| `module` | same name as in `responsibilities.md`; `context --module` filters on it |
| `claim` | one checkable statement, on one line |
| `status` | `assumed` (nobody has checked), `verified`, or `contradicted` (the source says otherwise, so the spec needs correcting) |
| `source`, `version`, `checked` | where it was read, for which version, and when (`YYYY-MM-DD`). Required for `verified` |
| `evidence` | optional: a recorded response or test that shows it |

As with task records, never put a comment on a field's own line. A task names the claims it
relies on: `externalRefs: ["EXT-0001"]`.

`run` fails on a `contradicted` claim, an incomplete `verified` one, an unknown status, a
duplicate id, or a task that references a claim that doesn't exist. `assumed` claims don't fail:
they are returned in `assumed` and noted in the state file, and the Conductor lists them in the
PR for a human to judge.

The engine checks that the record is complete, **not that the claim is true**. That is the job
of the Tester, the Coder and the Verifier, who each read the source themselves.

A commit that only touches `assumptions.md` or `security-controls.md` doesn't make the spec
review stale, because agents update both while a task is running.

## Hooks

`hook.sh` is what the hooks call, so they run your checks from `.tech-decisions.yml` and nothing
else. They give early warning; CI is what enforces the checks.

| When | Hook | What it does |
|---|---|---|
| An agent edits a file | Claude Code `PreToolUse` | Refuses changes to tests in `GREEN` and `REFACTOR` |
| The Coder or Refactor agent finishes | Claude Code `SubagentStop` | Runs `check --fast` if there are uncommitted changes, and sends the agent back once if it fails |
| Commit | `.githooks/pre-commit` | Looks for secrets, large files and conflict markers. Refuses changes to tests in `GREEN` and `REFACTOR`, whichever tool made them, then runs `check --fast` |
| Commit | `.githooks/commit-msg` | Refuses a message that says too little |
| Push | `.githooks/pre-push` | Runs the full `check`, or `check --fast` in `RED` and `GREEN`, where failing tests are expected |

**Frozen tests.** A file counts as a test if it has a usual test name or folder, or matches
`test_paths` of the toolchain in `.tech-decisions.yml`. To correct a wrong test, gate the phase as
`BLOCKED`: while the task is paused the Tester may edit tests and they can be committed.

The checks look at the files in your working folder, including changes you haven't staged. Without
a toolchain nothing is checked, and the hook says so. If your repository has its own hooks, call
`bash tools/workflow/hook.sh commit` and `bash tools/workflow/hook.sh push` from them.

If the engine can't be downloaded, a commit or push stops. The Claude Code hooks only warn.

## State file

Both engines read/write a fixed machine-managed header (`**Task:**`, `**Pipeline:**`,
`**Branch:**`, `**Current Phase:**`, `**Phases Done:**`, `**Status:**`, plus `**Tier:**` /
`**Tier Reason:**` once `tier` has been run — see above) plus `## Existing Work` and
`## Blocking Issues` sections they append to. Everything else in the
file — `## Standards`, `## Toolchain`, `## Context`, etc. — is written by the Conductor,
never by this engine; `init` writes those sections as empty placeholders and leaves them
alone afterward. `## Context`'s internal shape is deliberately not the engine's concern —
it differs by pipeline (software vs. infrastructure need different slices); see
`claude-agents/conductor.md` Step 2 for what the Conductor writes there.

## Rolling out in an existing repository

Installing the workflow blocks nothing by itself: a gate runs only when your CI calls it. Turn them
on one at a time.

1. **Install.** Run the framework's `tools/ai-bootstrap/bootstrap-ai-repo.sh` (or `.ps1`) from the
   repository. It never overwrites a file, so an existing `.tech-decisions.yml` stays as it is: copy
   the `toolchains`, `checks`, `run`, `gates`, `criticality` and `mutation_targets` blocks you lack
   from `templates/tech-decisions.yml`. Review any hooks it added.
2. **Run `doctor`**, then `check`, and fix what they report. If CI already runs the same checks in
   several jobs, set `ci.workflow` and `ci.result_job` rather than adding a job that repeats them.
3. **Trial a gate** in a job that isn't required to merge. With `ci.result_job` set, put it in a
   separate workflow file, because the result job must need every job in its own workflow.
4. **Require it** once it passes on a few pull requests: add it to `gates.required`, and have a
   repository admin make the job a required check. With `ci.workflow` set, first move the step into
   that workflow, in a job the result job needs; `doctor` looks for required gates only there.

Some gates judge what was already there, so prepare for that. Suggested order:

| Gate | On existing code | Before you turn it on |
|---|---|---|
| `quality/coverage-ratchet` | Compares with the merge base, so old gaps don't fail it | Make CI produce both reports |
| `security/findings` | Fails on every open finding, old ones too | Fix or suppress them, or scan only for new ones: Semgrep's `--baseline-commit <merge base>` does that; Trivy reads `.trivyignore` |
| `spec/traceability` | Fails until there are `ASSERT-NNNN` assertions | Convert your assertions; `migrate-assertions` only adds YAML blocks to `ASSERT-` headings |
| `spec/assertion-coverage` | Every active assertion without a test fails it | Write the tests, or map `modules:` so only changed modules are checked |
| `quality/mutation` | Scores whole changed files, so a small edit to a large, weakly tested file can fail, and take long | Check the scores and run time of your large files first |
| `test/red-green-integrity` | Reads only the pull request's commits, but every branch's | Run it on task branches only, as below |

People and dependency bots don't usually commit test changes separately, so limit red-green to the
pipeline's `task/*` branches with a condition on the step:

```yaml
- if: startsWith(github.head_ref, 'task/')
  run: bash tools/workflow/workflow.sh check --only test/red-green-integrity
```

Renaming a branch skips it. [Issue #104](https://github.com/pvandervelde/llm-prompt-engineering/issues/104)
tracks building this into the gate, and making mutation and assertion coverage judge only the change.

## Engine version

`.workflow-version` holds one line: a release such as `v0.10.0`, or a full commit id to try an
unreleased change. The scripts in `tools/workflow/` download that version once per machine, from
github.com, and run it. There is no `latest`: the same commit of a repository always runs the same
engine. `check`, `run` and `doctor` print the version they used on stderr.

| Variable | Effect |
|---|---|
| `WORKFLOW_ENGINE_DIR` | Run the engine in this framework checkout, and ignore `.workflow-version`. For working on the framework, and for machines without network access |
| `WORKFLOW_SOURCE` | Download from this git URL, such as a fork or mirror |
| `WORKFLOW_CACHE` | Keep engines here. Default: `~/.cache/agent-workflow`, or `%LOCALAPPDATA%\agent-workflow` on Windows. CI can cache this folder; it is safe to delete |

## Upgrading

Change `.workflow-version` in a pull request, so your CI tries the new engine before you merge.
Revert it to go back.

- **Renovate** opens that pull request when it extends this preset:

  ```json
  {
    "extends": ["github>pvandervelde/llm-prompt-engineering//renovate/workflow-engine"]
  }
  ```

  Don't let it merge by itself: a new engine runs on your developers' machines.
- **By hand**: edit the line. Dependabot can't update this file.

Read the release notes for new settings, and copy the ones you want from
`tools/ai-bootstrap/templates/tech-decisions.yml`.

When `doctor` says that a script in `tools/workflow/` doesn't belong to the engine, pull the
framework (with `--tags`) and run `bootstrap-ai-repo.sh update` (or `.ps1`) from your repository.

### Trying an unreleased version

To test a change to the framework in your repository before it is released, use its commit id. The
commit must be pushed to GitHub, but its branch doesn't need to be merged.

1. In a full clone of the framework, run `git pull --tags` and check out that commit. Check with
   `git log -1` that you have the right one: an older clone runs an older bootstrap script. Before
   v0.10.0 that script copies the engine instead of removing it, and only reports `0 updated`.
2. On a new branch in your repository, write the commit id to `.workflow-version`:

   ```bash
   git -C <framework checkout> rev-parse HEAD > .workflow-version
   ```

   In Windows PowerShell 5.1, replace `> .workflow-version` with
   `| Set-Content -Encoding ascii .workflow-version`: `>` writes UTF-16, which Bash can't read.
3. If the scripts aren't in your repository yet, or it has a copied engine, run
   `bootstrap-ai-repo.sh` or `bootstrap-ai-repo.sh update` (or `.ps1`). It keeps the version you wrote.
   Without step 2 it would use the newest release.
4. Run `doctor` and `check`, then push the branch so that your CI downloads the engine too.

Once the change is released, replace the commit id with the release. Renovate doesn't update a commit
id, so a repository left on one stays there.

### From a copied engine

Repositories set up before v0.10.0 contain a copy of the engine, listed in
`tools/workflow/framework.lock`. They keep working. To convert one:

1. Pull the framework: a full clone, not a shallow one, with its tags (`git pull --tags`).
2. From your repository, run `bootstrap-ai-repo.sh update` (or `.ps1`). It writes
   `.workflow-version`, replaces the scripts and removes the copy. It stops, changing nothing, if you
   edited the engine. An edited `workflow/pipelines.yml` or hook is kept, and your settings
   are never changed.
3. Update the agents on each machine: `install.sh --force`.
4. Run `check`, review the diff and commit it.

Changes to watch for when upgrading:

- **More than one toolchain.** `check`, `run` and the hooks now cover each stack the repository has,
  not only the first one detected, so checks that never ran before may fail. Use `toolchains.ignore`
  to leave a manifest out.
- **CI gates** are new and off until CI calls them.

## Testing

`test/test-workflow.sh` and `test/test-workflow.ps1` are self-contained, dependency-free
(no Pester, no bats) — they actually run the engine against disposable scratch git repos,
mirroring the convention in `tools/ai-bootstrap/test/`. Run them directly:

```bash
bash tools/workflow/test/test-workflow.sh
pwsh tools/workflow/test/test-workflow.ps1
```

`test/test-hooks.sh` does the same for `hook.sh` and the git hooks. The scripts that download the
engine are tested by `tools/ai-bootstrap/test/test-shim.sh` and `.ps1`.

All must report 0 failures before any change to `workflow.ps1`, `workflow.sh`, or either
`lib/` file is considered done — they're kept in strict scenario-for-scenario parity.
