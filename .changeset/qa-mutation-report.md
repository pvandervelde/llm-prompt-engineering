---
"llm-prompt-engineering": patch
---

The QA Engineer now saves the report file that the mutation tool writes, instead of its console
output, which isn't JSON and couldn't be read by the Verifier. The template's cargo-mutants command
drops `--json`, which had no effect on a test run.
