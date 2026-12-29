---
"llm-prompt-engineering": minor
---

Two more gates for CI: `spec/traceability` fails when a test names an assertion that doesn't exist
or is deprecated, and `test/red-green-integrity` fails when a commit other than a `test:` commit
changes or deletes an existing test.
