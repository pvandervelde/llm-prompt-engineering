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
3. Try engine and bootstrap changes in a real repository: see
   [Trying an unreleased version](./tools/workflow/README.md#trying-an-unreleased-version)

## Submitting Changes

1. Create a meaningful commit message
2. Add a note for users of the workflow in `.changeset/<name>.md`, in the same form as the ones there
3. Push to your fork
4. Create a pull request with:
   - A title that follows [Conventional Commits](https://www.conventionalcommits.org/)
   - Clear description of what you changed
   - Why the change is needed
   - Any testing you performed

The title decides the next version and becomes the line in the release notes, so it must agree with
the bump in the changeset:

| Title | Changeset | For |
|---|---|---|
| `feat: ...` | `minor` | A new command, option or opt-in gate |
| `fix: ...` | `patch` | A bug fix |
| `feat!: ...` or `fix!: ...` | `major` | Anything that breaks a repository using the workflow. [Version numbers](./docs/design/engine-distribution.md#version-numbers) lists what counts |
| `docs: ...`, `chore: ...`, `ci: ...`, `test: ...` | `patch` | Everything else. Doesn't cause a release by itself |

The release app reads commit messages, so commits that reach `master` need the same form. It doesn't
read changesets yet ([release_regent#208](https://github.com/pvandervelde/release_regent/issues/208)).

## Making a Release

For maintainers. The release-regent app keeps a pull request open, titled `chore(release): <version>`,
with the next version and its changelog. Nothing is released until you merge it.

1. For a change to the engine or the bootstrap scripts,
   [try the commit in another repository](./tools/workflow/README.md#trying-an-unreleased-version).
2. Check that the version in the pull request fits the changes.
3. On the pull request's branch, move the notes under `[Unreleased]` in `CHANGELOG.md` into the new
   version's section. Do this last: the app rewrites the file whenever another pull request merges.
4. Merge it when `ci-result` passes. The app creates the tag and the GitHub release.
5. Check that the release is published and not a draft, because Renovate ignores drafts.

Other repositories don't change until they update their `.workflow-version`. Never move or delete a
release tag, because machines that already downloaded it keep the old copy. To fix a bad release,
make a new one.

## Questions?

If you have questions about contributing, please:

- Review existing agent, workflow, and prompt files for examples
- Open an issue for discussion

We appreciate your contributions!
