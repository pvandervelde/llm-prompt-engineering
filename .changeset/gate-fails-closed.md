---
"llm-prompt-engineering": minor
---

`workflow gate` now fails closed. A `FAIL` or `BLOCKED` verdict never advances the pipeline,
even without a `--reason`; previously it could advance and open a PR. The command also rejects
unknown verdicts, reasons the phase does not list, incomplete thresholds, and phases that are
not current. The shell scripts are now executable, so `./tools/ai-bootstrap/install.sh` works
as documented on Linux and macOS. Re-run the bootstrap script to update the engine in an
already bootstrapped repo, but note that `--force` also overwrites `.tech-decisions.yml` and
`workflow/pipelines.yml`: back up any customisations first.
