---
"llm-prompt-engineering": patch
---

Fixed: the Coder and Verifier named tools for particular stacks. Both now take their test,
lint and related commands from the resolved toolchain, so .NET repositories get a spec test
command and TypeScript repositories are no longer told to run Jest.
