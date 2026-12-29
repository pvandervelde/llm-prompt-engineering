# Workflow Files

Every file the workflow adds to or keeps in a repository. **Update** means
`bootstrap-ai-repo update`, which is run from a checkout of the framework.

## Settings: yours

Created once by `bootstrap-ai-repo init` (or by your repository template). Update never changes
them; it only tells you when `.tech-decisions.yml` lacks a block the engine reads.

| File | Purpose | Written by | Read by |
|---|---|---|---|
| `.tech-decisions.yml` | The commands for this repository (build, test, lint), how to run the application, which CI job reports the result, risk settings and coding standards | You, Architect | Engine, all agents |
| `AGENTS.md` | What an agent should know about the project | You | All agents |
| `.claude/settings.json` | Runs the workflow's hooks in Claude Code | You | Claude Code |
| `docs/adr/ADR_TEMPLATE.md` | Starting point for a decision record | You | Architect |

The Architect records *why* a technology was chosen in `docs/adr/`. `.tech-decisions.yml` holds
the outcome in a form the engine can execute.

## Shared: yours to change, updated while you haven't

| File | Purpose | If you change it |
|---|---|---|
| `workflow/pipelines.yml` | Phase order, agents and gate conditions | Update keeps yours, and says when the framework's version changed so you can merge it |
| `.githooks/pre-commit`, `commit-msg`, `pre-push` | Quick checks before a commit, full checks before a push. Not added if the repository already has hooks | Same |

Each clone turns the hooks on for itself: `git config core.hooksPath .githooks`.

## Engine: don't edit

| File | Purpose |
|---|---|
| `tools/workflow/workflow.sh`, `workflow.ps1`, `lib/` | The workflow engine, in Bash and PowerShell |
| `tools/workflow/hook.sh` | What the git and Claude Code hooks run |
| `tools/workflow/migrate-assertions.*` | One-off conversion of old assertion files |
| `tools/workflow/README.md`, `checklists.md`, `files.md` | Documentation that agents and developers read |
| `tools/workflow/framework.lock` | The framework version and the hash of each file installed from it |

Commit all of them, so CI and every developer use the same version. If an engine file was edited,
`workflow doctor` fails and update stops without writing anything. Make the change in the
framework instead, or drop it with `update --discard-local` (`-DiscardLocal`).

## Specification: written during design and delivery

All committed.

| File | Purpose | Written by | Checked by the engine |
|---|---|---|---|
| `docs/spec/requirements.md` | What the product must do | Requirements Analyst | |
| `docs/spec/architecture.md`, `responsibilities.md`, `vocabulary.md`, `constraints.md` | The design | Architect | |
| `docs/spec/interfaces/`, `implementation-constraints.md`, `shared-registry.md` | Types, contracts and code rules | Interface Designer | |
| `docs/spec/edge-cases.md`, `security.md` | Edge cases and the threat model | Architect | |
| `docs/spec/cross-cutting.md` | Answers to the design questions in `checklists.md` | Architect | |
| `docs/spec/assertions.md` | Behaviour the tests must prove | Architect | `workflow context` |
| `docs/spec/assumptions.md` | Claims about external systems, with the source each was checked against | Architect, Tester, Coder, Verifier | `workflow run` |
| `docs/spec/security-controls.md` | State of each required security control | Architect, Security Reviewer | `workflow run` |
| `docs/escaped-defects.md` | Defects that got past the phase that should have caught them | Conductor | |
| `docs/catalog.md` | Existing code to reuse. Optional | Coder, Refactor | |

## Working files: `.llm/`

State of the work in progress, usually ignored by git. CI doesn't need it.

| File | Purpose | Written by |
|---|---|---|
| `.llm/tasks.md` | The task plan. Links each task to its issue; committed files name the issue, never the task | Planner |
| `.llm/workflow-state.md`, `infra-workflow-state.md` | Which phase the current task is in | Engine |
| `.llm/spec-review/` | Spec Reviewer reports | Spec Reviewer |
| `.llm/check/`, `.llm/run/` | Logs of the last `workflow check` and `workflow run`. Always ignored | Engine |

## CI: yours

The framework never writes CI files. Your repository template or you own them. They need one
step, which runs the same checks as the workflow:

```bash
bash tools/workflow/workflow.sh check
```

`workflow doctor` reports whether CI has that step.

**Gates** are extra checks for CI, such as `spec/assertion-coverage` and
`quality/mutation`. They read committed files, git history and reports the CI job has just made,
never `.llm/`. List the ones you use under `gates.required` in `.tech-decisions.yml`,
and give CI a step for each, on a checkout with full history (`fetch-depth: 0`):

```bash
bash tools/workflow/workflow.sh check --only spec/assertion-coverage
```

`doctor` reports a required gate that CI doesn't run. To stop a merge, a repository admin must make
the job a required status check. See [README.md](README.md#--only-and-gates).

If CI instead runs the checks as separate jobs and collects them in one result job, name that
workflow and job in `.tech-decisions.yml` rather than adding a job that repeats the others:

```yaml
ci:
  workflow: ".github/workflows/pr.yml"
  result_job: "ci-result"
```

`doctor` then checks that job instead: it exists, it runs even when another job fails
(`if: always()`), and it `needs` every other job in that workflow. Whether those jobs run
everything in `checks.full` is yours to keep true — `doctor` cannot see inside them. Set both
keys or neither.
