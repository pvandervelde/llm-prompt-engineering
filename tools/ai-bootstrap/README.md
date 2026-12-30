# AI-Assisted Development Bootstrap

This directory contains two distinct kinds of script, serving two distinct jobs:

- **`install.*`** — global, one-time: copies this repo's own agent/skill definitions onto
  your machine (`~/.claude`, `~/.copilot`), so your AI tools can see them. Run from inside
  this repo's checkout; where you run it from has no bearing on which repo gets configured.
- **`bootstrap-ai-repo.*`** — per-target-repo: sets up *whatever repo you're currently
  standing in* for the workflow, and updates it later.

## Install Agent/Skill Definitions (`install.sh` / `install.ps1`)

Installs this repo's agent and skill sources into the global locations your AI tools read
from:

- `agents/*.agent.md` -> `~/.copilot/agents/` (or `$COPILOT_HOME/agents/` if set)
- `claude-agents/*.md` -> `~/.claude/agents/`
- `skills/<name>/` (once any exist) -> both `~/.claude/skills/<name>/` and
  `~/.copilot/skills/<name>/`

```bash
# Linux / macOS / Git Bash
./tools/ai-bootstrap/install.sh
./tools/ai-bootstrap/install.sh --force   # overwrite existing destination files

# Windows PowerShell
.\tools\ai-bootstrap\install.ps1
.\tools\ai-bootstrap\install.ps1 -Force   # overwrite existing destination files
```

Without `--force`/`-Force`, a destination file that already exists is left alone and a
notice is printed instead of overwriting it. The repo root is always resolved via
`git rev-parse --show-toplevel` from the current working directory — never relative to the
script's own install path — so this works correctly whether you run it from a checkout or
from wherever it ends up installed. As a security measure, both scripts refuse to follow
any symlink found in the source tree (`agents/`, `claude-agents/`, or `skills/`); a symlinked
entry is rejected with an error rather than dereferenced, closing off a path by which a
planted symlink could cause an unrelated file to be copied into `~/.claude` or `~/.copilot`.

## Set Up a Repo (`bootstrap-ai-repo.sh` / `bootstrap-ai-repo.ps1`)

Run it from anywhere inside the repo you want to set up, new or existing:

```bash
# Linux / macOS / Git Bash
<framework checkout>/tools/ai-bootstrap/bootstrap-ai-repo.sh

# Windows PowerShell
<framework checkout>\tools\ai-bootstrap\bootstrap-ai-repo.ps1
```

`init` (the default) adds only what is missing and never overwrites a file:

- **`.tech-decisions.yml`**, filled in for the languages it finds anywhere in the repo
- **`AGENTS.md`**, `docs/adr/ADR_TEMPLATE.md` and an empty `.llm/tasks.md`
- **`.workflow-version`**, which names the newest release in your framework checkout, and three small
  scripts in `tools/workflow/` that download and run that release. The engine itself isn't copied; see
  [Engine version](../workflow/README.md#engine-version)
- **Git hooks** in `.githooks/`, unless the repo already has hooks (`core.hooksPath` or its own
  files in `.git/hooks`), which are left in charge. See [Hooks](../workflow/README.md#hooks)
- **Claude Code hooks** in `.claude/settings.json`. If that file exists it is left alone, and you
  are told what to copy into it

It ends with [`workflow doctor`](../workflow/README.md#doctor---remote), which lists what is left
for you to do. In most repos that is:

1. Set `run.smoke` in `.tech-decisions.yml` to a command that starts and exercises the application.
2. Add `bash tools/workflow/workflow.sh check` to CI, and require it to merge. This script never
   writes CI files: they belong to your repo or its template.

[files.md](../workflow/files.md) explains every file: what it is for, who writes it, and whether
you may change it.

## Update a Repo

To use a newer engine, change `.workflow-version`, by hand or with Renovate: see
[Upgrading](../workflow/README.md#upgrading). Update is only for the scripts and hooks, which rarely
change, and for converting a repo that still has a copy of the engine. Pull this framework with its
tags (`git pull --tags`), then run from the repo:

```bash
<framework checkout>/tools/ai-bootstrap/bootstrap-ai-repo.sh update
```

| Files | What update does |
|---|---|
| Scripts (`tools/workflow/`) | Replaces them. If one was edited in the repo, it stops without writing anything and names the file. `--discard-local` (`-DiscardLocal`) replaces it anyway |
| `.githooks/` | Replaces each hook while you haven't changed it. Otherwise it keeps yours and says so. One you removed stays removed |
| A copied engine, from before v0.10.0 | Removes it and writes `.workflow-version`, with the same rule for edited files. Removes `workflow/pipelines.yml` too, unless you changed it |
| `.workflow-version` | Leaves it alone once it exists |
| `.tech-decisions.yml`, `AGENTS.md`, `.claude/settings.json`, `.llm/` | Never touches them. It names any block the engine reads that `.tech-decisions.yml` lacks |

To set up or convert a repo with a version that isn't released yet, see
[Trying an unreleased version](../workflow/README.md#trying-an-unreleased-version).

Update refuses to run from a framework checkout older than the version the repo uses. Files are
recognised from the framework's git history, so use a full clone.

See [Rolling out in an existing repository](../workflow/README.md#rolling-out-in-an-existing-repository)
before turning on CI gates.

`--force` (`-Force`) used to overwrite everything, including your settings. It now means `update`.

## Templates

`templates/` holds the starter files, once, for both scripts. A repository template can copy
`templates/tech-decisions.yml` to `.tech-decisions.yml` as it is: it is valid without any
substitution, and the engine detects the toolchain from the files in the repo.

## `.tech-decisions.yml`

`.tech-decisions.yml` also carries several blocks read by the workflow engine
(`tools/workflow/`, see [tools/workflow/README.md](../workflow/README.md)) rather than by
a human or CI directly:

| Block | Read by | Purpose |
|---|---|---|
| `toolchains` | Conductor (`## Toolchain` context block) | Resolves abstract capabilities (test, mutation, fuzz, formal, ...) to concrete commands for the detected stack |
| `checks` | `workflow check`, `workflow run` | Which toolchain commands make up the `fast` and `full` checks. CI should call `workflow check` instead of repeating them |
| `gates` | `workflow check --only`, `workflow doctor` | The reports the CI gates read, and `required`: the gates CI must run |
| `modules` | `workflow check --only spec/assertion-coverage` | Optional: the paths that make up each assertion module |
| `ci` | `workflow doctor` | Optional: the workflow and result job that report CI |
| `run` | `workflow run` (the `RUN` phase) | `smoke`: the command that starts and exercises the application, or `not_runnable`: why there is nothing to run. **You must set one of them**; `RUN` pauses until you do |
| `mutation_targets` | QA Engineer | Per-mutation-engine minimum score, keyed by the same criticality classes as `criticality` below — not comparable across engines, hence one block per engine |
| `criticality` | `workflow gate` (AUDIT phase), QA Engineer | Glob-maps module paths to a criticality class (`safety_critical`, `parser`, `domain_logic`, `api_boundary`, `adapter`); first match wins, unmapped paths default to `domain_logic` |
| `classify` | `workflow classify` | Glob-maps task-referenced paths to `frontend`/`backend`/`infrastructure`, replacing the hand-written domain-detection prose `tech-lead.md` and `planner.md` used to carry |
| `risk_paths` | `workflow tier` | Any path matching this list forces the task's risk tier to `elevated` — a hard rule a human cannot override down, unlike the other blocks above |

Apart from `run`, they ship with the generic defaults (or, for `criticality`/`classify`/`risk_paths`,
empty/example globs) shown in the generated file's comments — customize the glob lists for
your own repo's directory layout; an empty or missing mapping is a valid, safe default
(`ambiguous`/`domain_logic`/no forced elevation), not an error.

## Integration with the Agent Pipeline

The bootstrap enables the agent pipeline to:

1. **Planner agent**: Create `.llm/tasks.md`
2. **Coder agent**: Read and execute the next task
3. **Infrastructure Engineer agent**: Execute infrastructure tasks
4. **Verifier agent**: Check tasks against the implementation

See [claude-agents/README.md](../../claude-agents/README.md) for the full agent roster and
pipeline graph.
