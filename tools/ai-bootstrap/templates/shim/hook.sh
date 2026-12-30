#!/usr/bin/env bash
# What the git and Claude Code hooks call. Installed by bootstrap-ai-repo, so
# don't edit it here: the engine named in .workflow-version does the work.
#
#   hook.sh pre-commit | commit-msg <file> | push    the hooks in .githooks
#   hook.sh commit                                   for a pre-commit hook of your own
#   hook.sh edit | agent-stop                        Claude Code
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
exec bash "$ROOT/tools/workflow/workflow.sh" hook "$@"
