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

Write a list in any of YAML's usual ways: `[a, b]` on one line or over several, or one `- item` per
line. The engine is not a full YAML parser, so keep anchors, aliases and nested lists out of this
file.

## Version: yours

| File | Purpose |
|---|---|
| `.workflow-version` | The engine release this repository runs, on one line. Change it by hand or let Renovate propose it. See `workflow doc readme`, "Engine version" |

## Shared: yours to change, updated while you haven't

| File | Purpose | If you change it |
|---|---|---|
| `.githooks/pre-commit`, `commit-msg`, `pre-push` | Call the engine's checks before a commit and a push. Not added if the repository already has hooks | Update keeps yours, and says that it differs |
| `workflow/pipelines.yml` | Optional. Phase order, agents and gate conditions, instead of the engine's own | It is always yours; the engine's changes no longer reach you |

Each clone turns the hooks on for itself: `git config core.hooksPath .githooks`.

## Scripts: don't edit

| File | Purpose |
|---|---|
| `tools/workflow/workflow.sh`, `workflow.ps1` | Download the engine named in `.workflow-version` once per machine, and run it |
| `tools/workflow/hook.sh` | What the git and Claude Code hooks run |

Commit them. The engine and its documentation aren't in the repository: read the documents with
`bash tools/workflow/workflow.sh doc readme`, `doc checklists` and `doc files`. If a script was
edited, `workflow doctor` warns and update stops without writing anything. Make the change in the
framework instead, or drop it with `update --discard-local` (`-DiscardLocal`).

A repository that still has `tools/workflow/framework.lock` contains a copy of the engine from
before v0.10.0. Update converts it.

## Specification: written during design and delivery

All committed.

| File | Purpose | Written by | Checked by the engine |
|---|---|---|---|
| `docs/spec/requirements.md` | What the product must do | Requirements Analyst | |
| `docs/spec/architecture.md`, `responsibilities.md`, `vocabulary.md`, `constraints.md` | The design | Architect | |
| `docs/spec/interfaces/`, `implementation-constraints.md`, `shared-registry.md` | Types, contracts and code rules | Interface Designer | |
| `docs/spec/edge-cases.md`, `security.md` | Edge cases and the threat model | Architect | |
| `docs/spec/cross-cutting.md` | Answers to the design questions in `workflow doc checklists` | Architect | |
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
