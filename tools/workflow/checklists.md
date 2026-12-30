# Design and Security Checklists

Questions and controls that belong to the whole system, so no single task raises them. Agents
read this file with `workflow doc checklists`. It comes with the engine, so new rows are added here,
at the end of a table; never renumber or reuse an id.

## Design questions

The Software Architect answers every row in `docs/spec/cross-cutting.md`, and updates it when a
design change affects an answer. The Design Reviewer and Spec Reviewer block on a missing or
empty answer, and the Verifier checks that the code and tests match.

| ID | Topic | Question |
|---|---|---|
| DQ-01 | Identity and authorisation | Who can call this, how is that proven, and which tenant's or user's data can they read and write? Which facts about themselves may they state, and which must come from the verified identity? |
| DQ-02 | Idempotency and uniqueness | What is the natural key of each thing we store? What happens on a retry, and on a duplicate with different content? |
| DQ-03 | Concurrency | What happens when two instances run this, or two requests race on the same record? |
| DQ-04 | Limits | What is the maximum size, count and rate of every input? What happens beyond it? |
| DQ-05 | Schema evolution | How do stored data and messages carry a version, and can old and new code read each other's? Do the keys suit the real access patterns and data volumes? |
| DQ-06 | Failure modes | What happens on an input that always fails, a dependency that is down or slow, and a write that half succeeds? |
| DQ-07 | External systems | Which external behaviour does the design rely on? (List the `EXT-NNNN` claims.) |
| DQ-08 | Exposure | Which endpoints and ports are public, which are internal or for operators only, and what enforces that? |
| DQ-09 | Operation | How does someone running this know it is unhealthy, and what can they do about it? |

Format of `docs/spec/cross-cutting.md`:

```markdown
| ID | Answer | Assertions |
|---|---|---|
| DQ-02 | Key is (org, entry id). A repeat with the same content is ignored; different content is rejected and logged. | ASSERT-0014, ASSERT-0015 |
| DQ-05 | Not applicable: nothing is stored or sent between versions. | |
```

An answer is a decision, not an intention ("we should consider rate limiting" is not one). Every
answer other than "Not applicable: <reason>" names the assertions that make it testable. If a
question can't be answered yet, list it under `## Open Decisions` in `docs/spec/assumptions.md`
and say so in the answer.

## Required controls

Reviewing a diff finds what is wrong in it, not what is absent. Each control here must exist
wherever its condition applies.

| ID | Applies when there is | Control |
|---|---|---|
| CTRL-01 | any network endpoint | Requests are refused unless authenticated. Each public endpoint is an explicit, listed exception |
| CTRL-02 | data belonging to more than one user or tenant | Every read and write is limited by the verified identity, never by an id the caller supplies |
| CTRL-03 | an actor, owner or audit field | Its value comes from the verified identity, never from the request body |
| CTRL-04 | any external input | Size, count and page limits are enforced before the input is processed |
| CTRL-05 | any network endpoint | Request rate and duration are limited |
| CTRL-06 | tokens issued by someone else (OIDC, JWT) | Signature, algorithm, issuer, audience and expiry are all checked. Allow-lists match stable ids, not display names |
| CTRL-07 | webhooks or signed messages | The signature is checked over the raw body in constant time, and replays are rejected |
| CTRL-08 | security settings, secrets or allow-lists | A missing or empty value stops start-up or denies the request. It never means "allow everything" |
| CTRL-09 | metrics, health detail, admin or debug endpoints | They are not reachable from the public listener |
| CTRL-10 | outbound calls | Time-outs, certificate checks and response size limits are set. Addresses taken from input are restricted |
| CTRL-11 | files, archives, templates, queries or commands built from input | Paths are confined, parsing is safe by type, and nothing is built by joining strings |
| CTRL-12 | secrets or personal data | They never appear in logs, errors or telemetry |
| CTRL-13 | sign-in, permission or data-access decisions | Refusals and sensitive changes are logged with who, what and when |
| CTRL-14 | third-party dependencies | A scan fails the build at the severity set in `.tech-decisions.yml` |

The state of each one is kept in `docs/spec/security-controls.md`. The Architect seeds the
table, the Task Planner assigns each row to an issue, and the Security Reviewer owns it from then
on:

```markdown
| ID | Control | Status | Evidence |
|---|---|---|---|
| CTRL-08 | Fail closed on missing settings | implemented | src/Webhooks/SecretOptions.cs; test rejects_empty_secret |
| CTRL-07 | Webhook signatures | planned (#123) | |
| CTRL-06 | Third-party tokens | not applicable | We issue our own sessions |
| CTRL-05 | Rate and time limits | accepted | Behind the internal gateway, which limits both; accepted by the owner |
```

| Status | Meaning | `Evidence` must give |
|---|---|---|
| `implemented` | in place for the whole system | where it is, and a test that shows it refusing something |
| `planned (<issue id>)` | the work for that issue will add it. Use the id from your issue tracker (`#123`, `PROJ-45`), never a task id: `.llm/tasks.md` isn't in Git | nothing yet |
| `not applicable` | the condition doesn't apply | why |
| `accepted` | a human decided to go without it | why, and who decided. Never set by an agent on its own |

`workflow run` fails on any other status, on missing evidence, and on a control whose task is
finished but which is still `planned`. `workflow run --release` also fails if anything is still
`planned`, or if the table doesn't exist. As with claims, the engine checks the record, not
whether the control works: that is the Security Reviewer's job.

## Escaped defects

A defect found later than it should have been says more about the workflow than about the code.
The Conductor adds one row to `docs/escaped-defects.md` for each, creating the file if needed:

```markdown
| Date | Issue | Defect | Found in | Should have been caught in | Why it was missed | Change |
|---|---|---|---|---|---|---|
| 2026-01-15 | #123 | Audit poller reads the oldest page only | production | RED | The API's sort order was taken from the spec, not its documentation | EXT-0001 corrected; test reads two pages |
```

- **Found in**: `RUN`, `VERIFY`, `review` or `production`.
- **Should have been caught in**: a phase from `workflow/pipelines.yml`, or, before the pipeline
  starts, `architecture`, `interfaces` or `planning`.
- **Change**: what now stops it from happening again: a test, check, assertion, control or claim.
  "Fixed" is not enough.

When the same phase keeps turning up, change that agent's instructions or add a check, in the
framework if it isn't specific to this repository.
