# Contributing to LLM Prompt Engineering

Thank you for your interest in contributing to this project! This guide will help you get started.

## Getting Started

1. Fork the repository
2. Clone your fork locally

## Project Structure

- **`claude-agents/`**: Claude Code agent definitions (full TDD + infrastructure pipeline)
- **`agents/`**: GitHub Copilot agent definitions (`*.agent.md`, mostly generated from `claude-agents/`)
- **`workflow/`**: `pipelines.yml` — the declarative pipeline schema the workflow engine reads
- **`tools/workflow/`**: The `workflow` CLI engine (PowerShell and Bash) that drives phase sequencing and gating
- **`tools/ai-bootstrap/`**: Global installer (`install.sh`/`.ps1`) and per-repo bootstrap scripts (`bootstrap-ai-repo.*`)
- **`renovate/`**: Preset that lets Renovate update `.workflow-version` in other repositories
- **`scripts/`**: This repository's own scripts, such as `check.sh`. Never distributed, unlike `tools/`
- **`prompts/`**: Reusable prompt templates for repository analysis and group review
- **`catalog/`**: Codebase catalog generator (symbol index for agents)

## Making Changes

### Adding or Changing an Agent

1. Change the instructions in `claude-agents/<name>.md`, then run
   `./scripts/sync-copilot-agents.sh`. It rewrites the text of `agents/<name>.agent.md`; CI fails
   if you forget. The frontmatter of the Copilot file (model, tools, handoffs) is written by
   hand and kept. Where Copilot really needs other text, add it to `translate` in the script.
2. The agents that exist only for Copilot (such as `reviewer` and `tracker`) are edited in
   `agents/` directly.
3. Update [claude-agents/README.md](./claude-agents/README.md) if you add a new agent or
   change the pipeline graph.

### Modifying the Workflow Engine

1. `tools/workflow/workflow.sh` and `workflow.ps1` must stay behaviorally identical —
   same commands, same JSON output.
2. `tools/workflow/hook.sh` is Bash only, because git runs hooks with Bash on every system.
3. Run the test harness under `tools/workflow/test/` before submitting.
4. Update `workflow/pipelines.yml` and [workflow/README.md](./workflow/README.md) if you
   change phase sequencing or gate thresholds.

### Modifying Bootstrap / Installer Scripts

1. Any script under `tools/ai-bootstrap/` may be installed globally and then invoked
   against an arbitrary target repo — **always resolve the repo root via
   `git rev-parse --show-toplevel` from the current working directory**, never relative to
   the script's own path. See [AGENTS.md](./AGENTS.md) for the full rationale.
2. Keep the `.sh` and `.ps1` variants behaviorally equivalent.
3. Test changes end-to-end against a scratch repo, not just by reading the generated
   output — see `tools/ai-bootstrap/test/` for the existing harness pattern.

### Adding New Prompts

1. Create a new markdown file in the `prompts/` directory
2. Use descriptive filenames that indicate the prompt's purpose
3. Include examples where helpful

## Testing

Before submitting changes:

1. Run `./scripts/check.sh` (Git Bash on Windows). It runs the same checks as CI, prints a
   pass/fail summary, and writes one log per check to `.llm/check/`. A check whose tool is
   missing is reported as skipped; CI uses `--strict`, which treats a skip as a failure
2. Test any new prompts with your preferred LLM tool

## Submitting Changes

1. Create a meaningful commit message
2. Push to your fork
3. Create a pull request with:
   - Clear description of what you changed
   - Why the change is needed
   - Any testing you performed

## Questions?

If you have questions about contributing, please:

- Review existing agent, workflow, and prompt files for examples
- Open an issue for discussion

We appreciate your contributions!
