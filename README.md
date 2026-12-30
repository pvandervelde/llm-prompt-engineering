# LLM Prompt Engineering

A meta/tooling repository for AI-assisted development: it defines a full roster of
specialized agents, a deterministic workflow engine that drives them through a TDD
pipeline, and the scripts that distribute both to your machine and bootstrap target repos
to use them.

## What You Get

### Multi-Agent Development Pipeline

- A full roster of specialized Claude Code (`claude-agents/`) and GitHub Copilot
  (`agents/`) agents covering both a software TDD pipeline (Architect → Interface
  Designer → Design Reviewer → Planner → Tester → Coder → Refactor → QA Engineer /
  Security Reviewer → Doc Writer → Verifier) and an infrastructure pipeline
  (Infrastructure Architect → Designer → Engineer → Security Reviewer → Verifier)
- A deterministic CLI engine (`tools/workflow/`, PowerShell and Bash) that drives phase
  sequencing, branch resolution, and gate thresholds from a declarative
  `workflow/pipelines.yml` — not prose an agent has to re-derive on every run
- Risk-tiered gating (`workflow tier`): skips the heaviest review phases on small, safe
  changes and makes elevated-risk changes impossible to downgrade past review
- One orchestrator agent, the **Conductor**, drives the whole pipeline end to end — see
  [claude-agents/README.md](./claude-agents/README.md) for the full agent graph

### Repository Analysis & Advanced Prompting (`prompts/`)

- Prompts that help AI assistants understand your codebase architecture, tech stack, and
  coding patterns
- GitHub Actions workflow generation for automated environment setup
- A multi-persona review system for evaluating ideas from different expert perspectives
- Conversation templates for maintaining context across AI sessions

## Install the Framework

This repository defines agent files for AI coding assistants — Copilot agents in
`agents/*.agent.md` and Claude Code agents in `claude-agents/*.md` — plus, in the future,
shared `skills/`. These need to land in your tool's global config directory before your
assistant can see them; the repo's own workspace is never the place they run from. This is
a **one-time, global** step, separate from bootstrapping a target repo (see below): run it
once from inside this repo's checkout to install the agent definitions onto your machine.

```bash
# Linux / macOS / Git Bash
./tools/ai-bootstrap/install.sh

# Windows PowerShell
.\tools\ai-bootstrap\install.ps1
```

This copies `agents/*.agent.md` to `~/.copilot/agents/`, `claude-agents/*.md` to
`~/.claude/agents/`, and (once any exist) `skills/<name>/` to both `~/.claude/skills/<name>/`
and `~/.copilot/skills/<name>/`. Existing destination files are left untouched unless you
pass `--force` (bash) or `-Force` (PowerShell). Set `$COPILOT_HOME` to install Copilot agents
somewhere other than `~/.copilot`. See [tools/ai-bootstrap/README.md](./tools/ai-bootstrap/README.md)
for details.

## Set Up a Repo

Separately, run `tools/ai-bootstrap/bootstrap-ai-repo.sh` (`.ps1` on Windows) from inside the repo
you want to work on. It adds what is missing, overwrites nothing, and lists what is left to do.
The repo then runs the engine release named in its `.workflow-version`. See
[tools/ai-bootstrap/README.md](./tools/ai-bootstrap/README.md), and
[tools/workflow/files.md](./tools/workflow/files.md) for what each file is for.

In a repository that already has code, turn on the CI gates one at a time: see
[Rolling out](tools/workflow/README.md#rolling-out-in-an-existing-repository). To move a repository to a
newer version of the engine, by hand or with Renovate, see [Upgrading](tools/workflow/README.md#upgrading).

## Use the Agents

Work in the repo you set up, not in this one. You plan with a few agents, then the **Conductor**
builds the plan.

### Before the first task

- Set `run.smoke` in `.tech-decisions.yml` to a command that starts and exercises the application,
  or `run.not_runnable` to the reason there is none. Until then every software task pauses at `RUN`.
- Name your issue tracker in `AGENTS.md`. Every task is linked to an issue.
- Run `bash tools/workflow/workflow.sh doctor` to see what else is missing.

### 1. Plan

Ask for these agents in order, and review each result before you go on. For example: "Use the Task
Planner agent to plan the sign-in feature from docs/spec."

| Agent | Gives you |
|---|---|
| Requirements Analyst | What the product must do, and what is out of scope |
| Software Architect | The design, and the behaviour the tests must prove |
| Interface Designer | Types and contracts |
| Design Reviewer | Problems in the design, before there is any code |
| Doc Writer, in DRAFT mode | Draft user documentation, which exposes gaps in the spec |
| Task Planner | The task plan, `.llm/tasks.md` |

Start at the first step you don't have yet. With a finished spec, that is the Task Planner.
For infrastructure, use the Infrastructure Architect, Infrastructure Designer and Task Planner.

### 2. Build

Give the Conductor a task from the plan, or let it suggest the next one. In Claude Code, either:

- run `claude --agent Conductor`, then say "implement the next task". The whole session is the
  Conductor, so you answer its questions directly; or
- in any session, say "Use the Conductor agent to implement the next task", or type `@` and pick it.

In Copilot, choose the Conductor from the list of agents.

The Conductor creates the branch and calls the other agents itself: tests, code, refactoring, audit
and security review, documentation and verification, then a pull request. The workflow engine
decides when each phase is finished. The Conductor stops to ask you when a gate pauses or a
decision is yours.

### Learn more

- [claude-agents/README.md](./claude-agents/README.md): every agent, and how they hand over work
- [workflow/README.md](./workflow/README.md): the phases, and how to change them
- [tools/workflow/README.md](./tools/workflow/README.md): the engine's commands

## Project Structure

```text
├── claude-agents/          # Claude Code agent definitions (full TDD + infra pipeline)
├── agents/                 # GitHub Copilot agent definitions (text generated from claude-agents/)
├── workflow/                # pipelines.yml - the workflow engine's pipeline schema
├── prompts/                 # Reusable prompt templates
│   ├── conversation-continuation.prompt.md       # Context preservation templates
│   ├── copilot-setup-workflow.prompt.md          # GitHub Actions workflow generation
│   ├── group-personas.md                         # Multi-persona review system
│   ├── repository-description-instructions.prompt.md # Repository analysis
│   └── review-problem-with-group.prompt.md       # Group review templates
├── catalog/                 # Codebase catalog generator (symbol index for agents)
├── scripts/                 # Checks and maintenance for this repository only
└── tools/                   # Distributed scripts
    ├── ai-bootstrap/                   # Global installer + per-repo bootstrap scripts
    └── workflow/                       # The workflow CLI engine (workflow.sh / .ps1)
```

## Documentation

### Getting Started

- [Contributing Guidelines](./CONTRIBUTING.md) - How to add new agents, prompts, and tools

### Agent Pipeline

- [claude-agents/README.md](./claude-agents/README.md) - Full agent roster and pipeline graph (software + infrastructure)
- [workflow/README.md](./workflow/README.md) - Pipeline schema (`pipelines.yml`) reference
- [tools/workflow/README.md](./tools/workflow/README.md) - `workflow` CLI command reference
- [tools/workflow/files.md](./tools/workflow/files.md) - Every file the workflow uses: purpose, owner, and whether update changes it
- [tools/ai-bootstrap/README.md](./tools/ai-bootstrap/README.md) - Global install + per-repo bootstrap scripts, including the `.tech-decisions.yml` blocks the engine reads

### Prompt Templates

- [Repository Analysis](./prompts/repository-description-instructions.prompt.md) - Analyze any codebase to generate instruction files
- [Workflow Generation](./prompts/copilot-setup-workflow.prompt.md) - Create GitHub Actions workflows for environment setup
- [Group Review](./prompts/review-problem-with-group.prompt.md) - Get feedback from multiple expert perspectives
- [Conversation Continuation](./prompts/conversation-continuation.prompt.md) - Maintain context across AI sessions

## Contributing

Contributions are welcome! See [CONTRIBUTING.md](./CONTRIBUTING.md) for how this repository
is organized and how to add new agents, prompts, or tooling.

## License

This project is licensed under the Apache License 2.0 - see the [LICENSE](LICENSE) file for details.
