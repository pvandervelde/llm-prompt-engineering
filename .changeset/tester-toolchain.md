---
"llm-prompt-engineering": patch
---

Fixed: the Tester was told to use `cargo test` and `proptest` on every
repository. It now takes its test commands and property library from the resolved toolchain,
as the QA Engineer does, so .NET and TypeScript repositories get their own tools.
