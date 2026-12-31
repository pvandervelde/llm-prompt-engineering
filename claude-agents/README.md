# Agent Pipeline Graph

This graph is generated from the `## Collaboration` block in each agent file. If you add,
remove, or reorder an agent, update that agent's Collaboration block (and the block of
every agent it now hands off to or receives from) and update this diagram to match — the
two must never drift apart.

The Conductor is the only agent that may invoke another agent directly (via the `Task`
tool) — the same agent drives both pipelines below. Every edge below is a logical artifact
handoff, not a literal subagent call made by the producing agent itself.

This diagram shows *who hands off what to whom* — it deliberately omits gates, pauses, and
parallel-stage joins, since those are the engine's concern, not an agent-to-agent
relationship. For the phase-execution shape the workflow engine actually enforces
(including `PAUSE`/skip behavior), see
[workflow/README.md's Phase Flow diagram](../workflow/README.md#phase-flow). For how the
Conductor actually drives a task through the CLI step by step, see
[tools/workflow/README.md's Task Lifecycle diagram](../tools/workflow/README.md#task-lifecycle).

```mermaid
flowchart TD
    subgraph Software Pipeline
        ReqAnalyst["Requirements Analyst"]
        Architect["Software Architect"]
        UX["UX Designer"]
        IFace["Interface Designer"]
        DesignRev["Design Reviewer"]
        Doc["Doc Writer"]
        CodeSurvey["Codebase Surveyor"]
        Plan["Task Planner"]
        SpecRev["Spec Reviewer"]
        CondSW["Conductor — software pipeline"]
        Tester["Tester"]
        Coder["Coder"]
        Refactor["Refactor"]
        QA["QA Engineer"]
        Sec["Security Reviewer"]
        Verifier["Verifier"]

        ReqAnalyst --> Architect
        Architect --> IFace
        Architect --> UX
        UX --> IFace
        IFace --> DesignRev
        DesignRev -->|CLEAR| Doc
        DesignRev -->|CLEAR| Plan
        DesignRev -.->|BLOCKED: routes to owning agent| Architect
        Doc --> Plan
        CodeSurvey --> Plan
        Plan --> SpecRev
        SpecRev -->|CLEAR| CondSW
        SpecRev -.->|BLOCKED: routes to owning agent| Architect
        CondSW --> Tester --> Coder --> Refactor
        Refactor --> QA
        Refactor --> Sec
        QA --> Doc2["Doc Writer (DOCUMENT mode)"]
        Sec --> Doc2
        Doc2 --> Run["RUN (engine, no agent)"] --> Verifier
        Verifier -->|PASS| PR1[("Open PR")]
    end

    subgraph Infrastructure Pipeline
        InfraArch["Infrastructure Architect"]
        InfraDes["Infrastructure Designer"]
        CondInfra["Conductor — infrastructure pipeline"]
        InfraEng["Infrastructure Engineer"]
        Sec2["Security Reviewer"]
        Verifier2["Verifier"]

        InfraArch --> InfraDes --> Plan
        Plan -->|no Spec Reviewer gate| CondInfra
        CondInfra --> InfraEng --> Sec2 --> Verifier2
        Verifier2 -->|PASS| PR2[("Open PR")]
    end
```

## Notes

- **Compliance Reviewer** (see #63) is deliberately absent from the diagram above: it is
  not a pipeline phase, isn't gated on every task, and isn't dispatched by `workflow next`.
  The Conductor or a human invokes it ad hoc, naming a specific regulatory framework and
  article; its only output is a new section appended to `docs/spec/constraints.md`, which
  Security Reviewer and Verifier pick up the normal way (as part of the Security Rules
  slice/constraints read already in their own Collaboration blocks) the next time either
  runs — no separate wiring needed.
- **Codebase Surveyor** (see #64) feeds Task Planner for both project types (the edge
  above is drawn once since Planner is one agent serving both subgraphs). It's a
  durable-artifact producer, not a gate: Planner reads `.llm/codebase-survey.md` if it's
  fresh (checked via a recorded git commit timestamp, not a new state file) and only asks
  for a re-run when it's stale or missing.
- **Requirements Analyst** (see #62) is the true entry point of the software pipeline: it
  elicits measurable acceptance criteria, explicit out-of-scope boundaries, and open
  questions into `docs/spec/requirements.md` before the Architect starts proposing *how*.
- **Doc Writer** appears twice in the diagram above (DRAFT mode, between Interface Designer
  and Task Planner; DOCUMENT mode, after AUDIT + SECURITY) because it is one file operating
  in two explicit modes — see `docwriter.md`.
- **Design Reviewer** is the pre-code adversarial gate (see #51): it runs before any test or
  code exists, checking the whole design bundle (architecture, responsibilities,
  assertions, vocabulary, constraints, and the interface spec) for defects that would
  otherwise only surface once the Verifier runs at the very end of the pipeline.
- **QA Engineer** and **Security Reviewer** run in parallel in the software pipeline (both
  gate on the same Refactor output); Security Reviewer is reused standalone in the
  infrastructure pipeline, where there is no QA Engineer phase.
- **Spec Reviewer** only gates the software pipeline. The infrastructure pipeline has no
  pre-implementation spec-review gate (see `conductor.md` / `planner.md` Collaboration
  blocks).
- **Conductor** is one agent (`conductor.md`) driving both pipelines — it appears twice in
  the diagram (once per subgraph) purely for layout clarity, not because it's two agents.

## Models

Each agent file sets the cheapest model expected to do its job well, so an agent doesn't run on your
session's model:

| Model | Agents |
|---|---|
| `opus` | Software Architect, Infrastructure Architect, Interface Designer, Infrastructure Designer, UX Designer, Requirements Analyst, Compliance Reviewer |
| `sonnet` | Task Planner, Conductor, Coder, Tester, Doc Writer, Infrastructure Engineer, Codebase Surveyor, Security Reviewer, QA Engineer |
| `haiku` | Refactor, Spec Reviewer, Design Reviewer, Verifier |

The Security Reviewer and QA Engineer are a step above the other reviewers, because a problem they miss
costs more than the cheaper model saves. When a result is weak, the Conductor runs that phase again
one model higher.

To use another model, change the `model:` line; `inherit` uses the session's model. If you change it
only in `~/.claude/agents/`, `install.sh --force` overwrites it. If your session itself acts as the
Conductor, it uses the session's model: start it with `claude --model sonnet`.

## Review models

A model that reviews its own family's work tends to share its blind spots.

- **Copilot**: the Security Reviewer and Design Reviewer name a model from another vendor in
  their `model:` line (`agents/security-reviewer.agent.md`, `agents/design-reviewer.agent.md`).
  Change it if your plan doesn't offer that model. Use one name, not a list: VS Code accepts a
  list, but there is an open report that the Copilot CLI doesn't load such agents.
- **Claude Code**: subagents can only run on Claude models. The reviewers get their independence from
  working against [checklists.md](../tools/workflow/checklists.md) and the system instead of the
  author's notes.
  For a second opinion from another vendor, run a review with another tool on the pull request.
