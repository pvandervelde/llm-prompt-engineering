---
"llm-prompt-engineering": patch
---

Fixed: a list in `.tech-decisions.yml` written over several lines, as brackets or as `- item` lines,
was read as empty without a warning. A change to a `risk_paths` path could then get the tier
`minimal` or `standard`, which skips phases and can be overridden, and a `criticality` path could
be held to a lower mutation target. All these forms are now read, as are single-quoted globs in
`risk_paths` and `classify`. A `risk_paths` or `criticality` value that can't be read as a list
stops the command with an error.
