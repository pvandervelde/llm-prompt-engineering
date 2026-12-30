# AI Agent Guidelines

This file provides guidance and context for AI coding assistants working on this project.

## Project Overview

> Update this section with your project's purpose and goals

## Issue Tracker

> Name the tracker (GitHub Issues, Jira, Azure DevOps, Linear, ...), where it is, and what its ids
> look like, such as `#123` or `PROJ-45`

Code, documents, commits and pull requests refer to work by its issue id. Never use a task id from
`.llm/tasks.md` in them: that file isn't in Git.

## Production Software Standards

**This is production-grade software.** All code must meet production quality standards:

- **Complete Implementation**: No TODOs, placeholders, or "demonstration" code. Work a later task will finish must be marked `STUB(<issue id>)`.
- **Comprehensive Error Handling**: All error paths must be handled properly, with clear error messages and proper error propagation.
- **Full Test Coverage**: All functionality must have comprehensive tests covering happy paths, error cases, and edge conditions.
- **Production-Ready Documentation**: All public APIs must have complete reference docs with examples, error conditions, and behavioral specifications.
- **Security First**: All security-sensitive operations must be implemented with production-grade security measures.
- **Performance Conscious**: Code must be optimized for production workloads, not just correctness.
- **Observability**: All operations must have appropriate logging, metrics, and tracing for production debugging.

When implementing features:

- Write production code from the start - no prototypes or demos
- Think about failure scenarios and edge cases
- Consider operational concerns (monitoring, debugging, maintenance)
- Implement complete functionality, not partial demonstrations

## Pre-Implementation Checklist

Before implementing features, verify:

1. **Read Specifications**: Check `docs/spec/` for relevant documentation
2. Read `docs/spec/constraints.md`, if it exists (hard rules)
3. Read `docs/catalog.md`, if it exists (what is already there to reuse)
4. Read relevant standards in `docs/standards/`, if there are any
5. **Search Existing Code**: Look for similar implementations
6. **Check Module Structure**: Determine if code belongs in existing module or needs new one
7. **Security Review**: Identify sensitive data (tokens, secrets) requiring special handling
8. **Plan Tests**: Identify test scenarios before writing implementation

## Summary

Following these conventions ensures:

- **Consistency**: Codebase looks like one person wrote it
- **Maintainability**: Easy to find and understand code
- **Quality**: High test coverage and clear documentation
- **Security**: Sensitive data handled properly
- **Performance**: Conscious resource management

When in doubt, look at existing code in the repository as examples of these patterns in practice.

## Workflow

1. Check for existing ADRs related to your task
2. Follow coding standards in .tech-decisions.yml
3. Write tests before implementation (TDD preferred)
4. Run `bash tools/workflow/workflow.sh check` before pushing; CI runs the same command.
   It runs the engine release named in `.workflow-version`; `workflow.sh doc files` explains the files
5. Include context in commit messages
