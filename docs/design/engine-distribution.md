# Design: fetch the workflow engine instead of copying it

Status: implemented in this repository, except the release setup (step 2 of [Order of work](#order-of-work)).
No repository has been migrated yet.

## Problem

`bootstrap-ai-repo` copies the workflow engine, its documentation, the pipeline definition and
the git hooks into every target repository. These files are the same everywhere, so each new
framework release means running `update`, reviewing and committing in every repository.

## Goals

- Each repository decides when to change engine version, in a commit that can be reviewed,
  tested by its own CI and reverted.
- Changing version is a one-line edit that Renovate can propose, not a copy of the engine's files.
- CI, git hooks, Claude Code hooks and agents keep calling the same paths.
- The same commit of a repository always runs the same engine.
- Bash and PowerShell behave the same.

Not in scope: how agent and skill definitions are installed (`install.sh` / `install.ps1`).

## Summary

Each repository commits three small forwarding scripts (the *shim*) and a one-line version
file. The version file names one release of this repository. The shim downloads that release into
a per-user cache and runs it there.

```text
target repository                      per-user cache
  .workflow-version    "v0.10.0"
  tools/workflow/
    workflow.sh   ──── resolve, run ──>  engines/v0.10.0/tools/workflow/...
    workflow.ps1                         engines/v0.10.0/workflow/pipelines.yml
    hook.sh  (calls workflow.sh)
```

## What a repository contains

| File | After this change |
|---|---|
| `tools/workflow/workflow.sh`, `workflow.ps1`, `hook.sh` | Shim. Committed, expected to change very rarely |
| `.workflow-version` | New. Committed, one line |
| `.githooks/*` | Committed, one call each into `hook.sh` |
| `workflow/pipelines.yml` | Only if the repository overrides the engine's default |
| `tools/workflow/lib/`, `migrate-assertions.*`, `README.md`, `checklists.md`, `files.md`, `framework.lock` | Removed |
| `.tech-decisions.yml`, `AGENTS.md`, `.claude/settings.json`, `docs/` | Unchanged |

`hook.sh` stays at its current path because `.claude/settings.json` calls it, and `update`
never edits that file.

## The shim

### Version file

`.workflow-version` holds one of:

| Value | Meaning |
|---|---|
| `v0.10.0` | This release. The normal form, and what `init` writes |
| A full commit id | This commit. For trying an unreleased change; Renovate doesn't update it |

A missing or malformed file is an error. The shim accepts only these two
forms: there is no `latest`, branch name or version range.

### Resolving and fetching

1. If `WORKFLOW_ENGINE_DIR` is set, run the engine in that directory and stop. This is for
   developing the framework, for tests and for machines without network access.
2. If `engines/<version>/` is in the cache, run it. This needs no network, and a cached version
   is never checked again because releases don't change.
3. Otherwise fetch that tag or commit with `git fetch --depth 1` into a temporary directory,
   record its commit id, and rename the directory to `engines/<version>/`. The rename keeps
   parallel runs from seeing a partial download.
4. Run `engines/<version>/tools/workflow/workflow.sh` with the original arguments, from the
   original directory. The engine already finds the target repository through
   `git rev-parse --show-toplevel`.

The source is this repository, which is public, so no token is needed. `WORKFLOW_SOURCE`
overrides the URL for forks and tests; its engines are cached in a separate folder per URL, because a
fork can have a different `v0.10.0`. The cache is `WORKFLOW_CACHE` if set, otherwise
`$XDG_CACHE_HOME/agent-workflow` or `~/.cache/agent-workflow`, and
`%LOCALAPPDATA%\agent-workflow` on Windows.

Git sets variables such as `GIT_DIR` and `GIT_INDEX_FILE` while a hook runs. The shim must
clear them for its own `git` commands, or they act on the target repository. It must leave
them in place for the engine, which reads the staged files before clearing them.

### When the engine can't be fetched

The shim never runs a different version from the one requested, even if another is cached.

| Command | Behaviour |
|---|---|
| `check`, `run`, pipeline commands, `commit` and `push` hooks | Fail, naming the version and the URL |
| `edit` and `agent-stop` hooks | Warn and let the agent continue (exit 1). Commit and CI still stop bad work |

### Knowing what ran

`check`, `run` and `doctor` print the version name and commit on standard error. Commands with
JSON output keep standard output unchanged.

## Releases

A release is a GitHub release with a `vX.Y.Z` tag on `master`. Publishing one changes nothing in
any other repository.

### Making a release

Nothing makes releases at the moment. A workflow, `release-on-merge.yml`, created the tags up to
v0.9.0 on each merge to `master`, and was removed straight after that release. The release-regent
app takes over, as it does for `repo_roller` and `queue-runtime`:

1. When a pull request merges, the app works out the next version from the commit messages since
   the last tag, and opens or updates a release pull request with the changelog.
2. The maintainer merges that pull request when they want to release.
3. The app creates the tag and the GitHub release on the merge commit.

This repository needs the app installed and a `.release-regent.toml`:

```toml
[core]
version_prefix = "v"

[core.branches]
main = "master"

[versioning]
strategy = "conventional"
allow_override = true

[release_pr]
auto_detect_manifests = false   # there is no manifest; the tag is the version

[releases]
draft = false                   # Renovate doesn't see drafts
```

Two things here differ from what release-regent expects:

- **Commit messages.** Only `feat:`, `fix:`, `revert:` and breaking changes raise the version.
  Several merged pull requests since v0.9.0 have plain titles, such as "Make setting up and
  updating a repository safe, and add doctor", and wouldn't count. Pull request titles need to
  follow Conventional Commits; the Merge Warden check used in the other repositories can
  enforce this.
- **Changesets.** Each change keeps adding a note in `.changeset/`. The app ignores these until
  [release_regent#208](https://github.com/pvandervelde/release_regent/issues/208) is done, so for
  now the pull request title decides both the version and the line in the release notes. The
  changeset's bump and the title must agree: `feat:` for minor, `fix:` for patch, `!` for major.

The changesets written so far are copied into `CHANGELOG.md`, under `[Unreleased]`. The app adds its
version section above that heading and leaves the notes below it. Just before merging the first
release pull request, move them into the new section on its branch. Earlier edits are lost, because
the app rewrites the file each time another pull request merges.

### Version numbers

| Change | Version |
|---|---|
| Removes or renames a command, option or JSON output field; stops accepting an existing `.tech-decisions.yml`, `pipelines.yml` or `.llm/` state file; requires a new setting or a new shim | Major |
| New command, option or opt-in gate | Minor |
| Bug fix, including one that makes a gate fail where it wrongly passed (named in the release notes) | Patch |

A task in progress can change engine version halfway, when its branch picks up a version change.
That is why state files count as part of the interface.

The app doesn't treat `0.x` specially: the first breaking change after v0.9.0 becomes v1.0.0.

### Moving a repository to a new version

The change is always a commit to `.workflow-version`. The pull request's CI runs the new engine,
so a problem shows up before merging. Reverting the commit goes back.

- **Renovate** is the recommended way. It needs a custom regex manager, which this repository
  publishes once as a preset, `renovate/workflow-engine.json`:

  ```json
  {
    "$schema": "https://docs.renovatebot.com/renovate-schema.json",
    "customManagers": [
      {
        "customType": "regex",
        "managerFilePatterns": ["/(^|/)\\.workflow-version$/"],
        "matchStrings": ["^(?<currentValue>v\\d+\\.\\d+\\.\\d+)\\s*$"],
        "depNameTemplate": "pvandervelde/llm-prompt-engineering",
        "datasourceTemplate": "github-releases"
      }
    ]
  }
  ```

  A repository opts in by adding
  `"github>pvandervelde/llm-prompt-engineering//renovate/workflow-engine"` to `extends`.
- **By hand**, edit the file.
- **Dependabot can't do this.** It only updates the package ecosystems it knows and has no
  equivalent of a custom manager. Repositories that use it update by hand or add Renovate.

## Security

The engine runs on developer machines and in CI. New engine code reaches a repository only when
someone merges a version change there, so the risks left are a published release being changed
afterwards, and a bad release being accepted.

Set up before the first release that repositories depend on:

| Setting | Why |
|---|---|
| Tag ruleset on all tags: restrict creation, with the release-regent app as the only bypass | Only the app can release. Same as `protect-tags` in the other repositories |
| Second tag ruleset on all tags: restrict updates and deletions, with no bypass | The existing `protect-tags` rulesets restrict creation only, so anyone with write access can still move or delete a tag. It is separate because a bypass applies to a whole ruleset |
| Immutable releases (currently off) | GitHub locks the tag to its commit, even if a ruleset is later turned off |
| Required status check `ci-result` on `master` | A release pull request can currently merge with failing CI: `ci.yml` refers to a `require-ci` ruleset, but the repository only has `protect-master` |

Nobody can push a release tag by hand under these rules. If the app is down, the maintainer has to
disable the creation ruleset for the duration.

Don't let Renovate merge engine updates automatically: that gives up the review this design
depends on.

## Engine changes

| Change | Why |
|---|---|
| `hook.sh` loads `lib/` and calls `workflow.sh` from its own directory | It now loads from the target repository and exits 0 when the file is missing, which would silently turn the hooks off |
| New `workflow hook <mode>` command | Gives the shim one entry point |
| Hook logic in `.githooks/pre-commit` and `commit-msg` moves into the engine | Lets it change without touching repositories |
| Pipeline file: use the repository's `workflow/pipelines.yml` if present, else the engine's | Default updates arrive; overrides still work |
| New `workflow doc <name>` command (`readme`, `checklists`, `files`) | Agents can no longer read these by path |
| New `workflow migrate-assertions` command | The script leaves the repository |
| `doctor`: drop the `framework.lock` hash check and the "pipeline is missing" failure; report the engine version, an outdated shim and an invalid version file. Being behind the latest release is not a problem to report | Matches the new layout |

Agent definitions in `agents/` and `claude-agents/` that name `tools/workflow/README.md` or
`checklists.md` change to `workflow doc`. Because agents are installed per machine, rerun
`install.sh --force` once. An updated agent used with an old, unmigrated repository has no
`workflow doc`, so the instructions should fall back to the file path.

An overridden `pipelines.yml` no longer gets an "the framework's version changed" notice from
`update`. `doctor` reports that an override is in use.

## Migrating repositories

`init` writes the shim, `.workflow-version` and the hooks. The version is the newest release tag
in the framework checkout that `init` runs from. `update` converts a repository that
has a vendored engine, once:

1. Stop, writing nothing, if an engine file has local changes (the existing check, using
   `framework.lock` or git history). `--discard-local` still overrides.
2. Replace the three entry points with the shim and write `.workflow-version`.
3. Delete the other engine files and `framework.lock`.
4. Delete `workflow/pipelines.yml` and replace `.githooks/*` only where they are unchanged.
   Keep edited ones and say so.
5. Run `doctor`.

After that, `update` is only needed when the shim or the hooks change, not for engine versions.

CI needs no change: the command is the same. It does need to reach github.com. Old commits
still contain their vendored engine and keep working.

## Testing

- Shim, both shells, against a local bare repository as `WORKFLOW_SOURCE`: each version form,
  rejected values, cache hit without network, unreachable source with nothing cached and with only
  another version cached, parallel first runs, two sources with the same tag, and invocation from
  inside a git hook in a linked worktree.
- `update` on a vendored repository: clean, edited engine file, edited pipeline, edited hook.
- The Renovate preset, with a dry run against a repository on an older version.
- The existing engine tests run with the engine outside the target repository.

## Order of work

1. Make the engine location-independent: the hook fix, pipeline fallback and new commands.
   Vendored repositories keep working.
2. Set up releases: the rulesets, immutable releases, the required check, the app and
   `.release-regent.toml`.
3. Add the shim and its tests, and the Renovate preset.
4. Change `init`, `update`, `doctor`, the agents and the documentation. Release.
5. Migrate one repository. Make another release and take it through Renovate to prove the update
   path, then migrate the rest.

## Alternatives considered

| Alternative | Why not |
|---|---|
| Install on the machine only | CI, other clones and cloud sessions lack the engine |
| Language package (npm, NuGet, ...) | Target repositories don't share a package manager |
| Git submodule | Every clone, worktree and CI checkout must initialise it, or the hooks and checks have no engine. Its one advantage is that Dependabot can update it |
| Release channel (a `stable-N` tag that moves) | Repositories would change engine without deciding to, the same commit could behave differently from one day to the next, and whoever moves the tag runs code everywhere |
| Claude Code plugin | Doesn't cover git hooks, CI or Copilot |

## Open questions

1. Do any target repositories run CI or agents without access to github.com?
