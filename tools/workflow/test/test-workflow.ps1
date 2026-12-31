#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Self-contained, dependency-free end-to-end test harness for
    tools/workflow/workflow.ps1 (issue #55).
.DESCRIPTION
    No Pester, no external test-framework dependency -- this repo validates
    its shell/PowerShell tooling by actually running it against a scratch
    git repo, not by reading the script or mocking its dependencies.
    Mirrors test-workflow.sh scenario-for-scenario for contract parity.
.EXAMPLE
    pwsh ./tools/workflow/test/test-workflow.ps1
#>

$ErrorActionPreference = "Stop"
$env:GITHUB_BASE_REF = $null  # set when this suite runs in a pull request

# TEMP is only set on Windows.
if (-not $env:TEMP) { $env:TEMP = [System.IO.Path]::GetTempPath() }

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "../../..")).Path
$ShimDir = Join-Path $RepoRoot "tools/ai-bootstrap/templates/shim"
$PipelinesYml = Join-Path $RepoRoot "workflow/pipelines.yml"
# The scratch repositories get the scripts a real one has; those run this engine.
$env:WORKFLOW_ENGINE_DIR = $RepoRoot

$script:PassCount = 0
$script:FailCount = 0
$script:FailedNames = @()

function Pass([string]$Name) {
    $script:PassCount++
    Write-Host "  PASS: $Name"
}

function Fail([string]$Name, [string]$Detail) {
    $script:FailCount++
    $script:FailedNames += $Name
    Write-Host "  FAIL: $Name -- $Detail"
}

function Assert-Eq([string]$Name, $Expected, $Actual) {
    if ("$Expected" -eq "$Actual") { Pass $Name } else { Fail $Name "expected [$Expected], got [$Actual]" }
}

function Assert-Contains([string]$Name, [string]$Haystack, [string]$Needle) {
    # Plain substring check -- `-like`/`-match` give `[`/`]` wildcard/regex
    # meaning we don't want here (state-file markers like "[None]" are literal).
    if ($Haystack.Contains($Needle)) { Pass $Name } else { Fail $Name "expected output to contain [$Needle], got [$Haystack]" }
}

function Get-JsonField([string]$Json, [string]$Field) {
    $m = [regex]::Match($Json, "`"$Field`":`"([^`"]*)`"")
    if ($m.Success) { return $m.Groups[1].Value }
    $m = [regex]::Match($Json, "`"$Field`":([^,}]*)")
    if ($m.Success) { return $m.Groups[1].Value }
    return ""
}

# Writes a .tech-decisions.yml whose commands work in any shell on any OS.
function Set-GoodConfig([string]$Dir, [string]$Smoke = "git --version", [string]$Test = "git --version") {
    @"
toolchains:
  default: fake  # comment
  detect:
    - if_exists: "*.nomatch|nomatch.txt"
      toolchain: other
  fake:
    build: "git --version"
    test:  "$Test"
    lint:  null
checks:
  fast: [build]
  full: [build, test]  # comment
run:
  smoke: "$Smoke"
  not_runnable: null
"@ | Set-Content "$Dir/.tech-decisions.yml"
}

# Replaces text in one file by regex.
function Edit-File([string]$Path, [string]$Pattern, [string]$Replacement) {
    (Get-Content $Path) -replace $Pattern, $Replacement | Set-Content $Path
}

function New-Scratch([string]$Dir) {
    if (Test-Path $Dir) { Remove-Item -Recurse -Force $Dir }
    New-Item -ItemType Directory -Path "$Dir/workflow", "$Dir/tools/workflow", "$Dir/docs/spec", "$Dir/.llm/spec-review" -Force | Out-Null
    Copy-Item $PipelinesYml "$Dir/workflow/pipelines.yml"
    Copy-Item "$ShimDir/*" "$Dir/tools/workflow/"
    "v1.2.3" | Set-Content "$Dir/.workflow-version"
    Set-GoodConfig $Dir
    Push-Location $Dir
    try {
        git init -q
        git config user.email test@test.com
        git config user.name test
        "initial" | Set-Content README.md
        git add -A
        git commit -q -m init
        git branch -m main 2>$null
    } finally {
        Pop-Location
    }
}

function Invoke-Wf([string]$Dir, [string[]]$WfArgs) {
    $script = Join-Path $Dir "tools/workflow/workflow.ps1"
    Push-Location $Dir
    try {
        $out = & $script @WfArgs 2>&1
        return [PSCustomObject]@{ Output = ($out -join "`n"); ExitCode = $LASTEXITCODE }
    } finally {
        Pop-Location
    }
}

Write-Host "=== tools/workflow/test/test-workflow.ps1 ==="
Write-Host ""

# --- Tier 1: happy path -----------------------------------------------------

Write-Host "Tier 1 - happy path"

$scr = Join-Path $env:TEMP "wf-ps-t1-$(Get-Random)"
New-Scratch $scr

$r = Invoke-Wf $scr @("init", "--task", "t1", "--pipeline", "software")
Assert-Eq "01 init creates branch and returns first phase" "SPEC_REVIEW_GATE" (Get-JsonField $r.Output "phase")
Push-Location $scr; $branch = (git branch --show-current); Pop-Location
Assert-Eq "02 init creates task/ branch from main" "task/t1" $branch
Assert-Eq "03 init returns first phase's agent name" "Spec Reviewer" (Get-JsonField $r.Output "agent")

$r = Invoke-Wf $scr @("init", "--task", "t1", "--pipeline", "software")
Assert-Eq "04 re-init on same task/branch reuses it (use)" "task/t1" (Get-JsonField $r.Output "branch")

Invoke-Wf $scr @("gate", "--phase", "SPEC_REVIEW_GATE", "--verdict", "CLEAR") | Out-Null
$r = Invoke-Wf $scr @("next")
Assert-Contains "05 RED -> GREEN -> REFACTOR sequential advance (RED next)" $r.Output '"phase":"RED"'
Invoke-Wf $scr @("gate", "--phase", "RED", "--verdict", "done") | Out-Null
$r = Invoke-Wf $scr @("next")
Assert-Contains "06 sequential advance (GREEN next)" $r.Output '"phase":"GREEN"'
Invoke-Wf $scr @("gate", "--phase", "GREEN", "--verdict", "done") | Out-Null
$r = Invoke-Wf $scr @("next")
Assert-Contains "07 sequential advance (REFACTOR next)" $r.Output '"phase":"REFACTOR"'
Invoke-Wf $scr @("gate", "--phase", "REFACTOR", "--verdict", "CLEAN") | Out-Null

$r = Invoke-Wf $scr @("next")
Assert-Contains "08 parallel stage returns both AUDIT and SECURITY" $r.Output '"phase":"AUDIT"'
Assert-Contains "09 parallel stage returns both AUDIT and SECURITY (cont.)" $r.Output '"phase":"SECURITY"'

Invoke-Wf $scr @("gate", "--phase", "AUDIT", "--verdict", "CLEAR", "--actual", "96", "--target", "95") | Out-Null
Invoke-Wf $scr @("gate", "--phase", "SECURITY", "--verdict", "CLEAR") | Out-Null
$r = Invoke-Wf $scr @("next")
Assert-Contains "10 both parallel phases done -> advances to DOCUMENT" $r.Output '"phase":"DOCUMENT"'

Invoke-Wf $scr @("gate", "--phase", "DOCUMENT", "--verdict", "done") | Out-Null
$r = Invoke-Wf $scr @("next")
Assert-Contains "11 advances to RUN, which the engine executes" $r.Output '"phase":"RUN","agent":"engine"'
$r = Invoke-Wf $scr @("run")
Assert-Eq "11b a passing run advances to VERIFY" "VERIFY" (Get-JsonField $r.Output "nextPhase")

$r = Invoke-Wf $scr @("gate", "--phase", "VERIFY", "--verdict", "PASS")
Assert-Eq "12 VERIFY PASS triggers onPass=open-pr" "open-pr" (Get-JsonField $r.Output "onPass")
$r = Invoke-Wf $scr @("next")
Assert-Contains "13 pipeline reports complete after VERIFY" $r.Output '"status":"complete"'

"- [ ] t1 Do the thing" | Set-Content (Join-Path $scr ".llm/tasks.md")
$r = Invoke-Wf $scr @("complete", "--task", "t1")
Assert-Eq "14 complete marks task done" "true" (Get-JsonField $r.Output "taskMarked")
Assert-Contains "15 complete rewrites tasks.md checkbox" (Get-Content (Join-Path $scr ".llm/tasks.md") -Raw) "[x] t1"

$scrInfra = Join-Path $env:TEMP "wf-ps-infra-$(Get-Random)"
New-Scratch $scrInfra
Invoke-Wf $scrInfra @("init", "--task", "i1", "--pipeline", "infrastructure") | Out-Null
$r = Invoke-Wf $scrInfra @("gate", "--phase", "IMPLEMENT", "--verdict", "done", "--pipeline", "infrastructure")
Assert-Eq "16 infra pipeline: IMPLEMENT advances to SECURITY" "SECURITY" (Get-JsonField $r.Output "nextPhase")
Invoke-Wf $scrInfra @("gate", "--phase", "SECURITY", "--verdict", "CLEAR", "--pipeline", "infrastructure") | Out-Null
$r = Invoke-Wf $scrInfra @("gate", "--phase", "VERIFY", "--verdict", "PASS", "--pipeline", "infrastructure")
Assert-Eq "17 infra pipeline: VERIFY PASS -> open-pr, no further phase" "open-pr" (Get-JsonField $r.Output "onPass")

Write-Host ""
Write-Host "Tier 2 - adversarial / boundary"

$scr2 = Join-Path $env:TEMP "wf-ps-t2-$(Get-Random)"
New-Scratch $scr2
Invoke-Wf $scr2 @("init", "--task", "t1", "--pipeline", "software") | Out-Null
$r = Invoke-Wf $scr2 @("init", "--task", "t2", "--pipeline", "software")
Assert-Eq "18 init on a different task's branch asks (exit 2)" "2" $r.ExitCode
Assert-Contains "19 wrong-task-branch reason surfaced" $r.Output "wrong-task-branch"

Push-Location $scr2; git switch -c some-other-branch -q; Pop-Location
$r = Invoke-Wf $scr2 @("init", "--task", "t2", "--pipeline", "software")
Assert-Eq "20 init on an unrecognized branch asks (exit 2)" "2" $r.ExitCode
Assert-Contains "21 ambiguous-branch reason surfaced" $r.Output "ambiguous-branch"
Push-Location $scr2; git switch task/t1 -q; Pop-Location

Invoke-Wf $scr2 @("gate", "--phase", "SPEC_REVIEW_GATE", "--verdict", "CLEAR") | Out-Null
Invoke-Wf $scr2 @("gate", "--phase", "RED", "--verdict", "done") | Out-Null
Invoke-Wf $scr2 @("gate", "--phase", "GREEN", "--verdict", "done") | Out-Null
Invoke-Wf $scr2 @("gate", "--phase", "REFACTOR", "--verdict", "CLEAN") | Out-Null

$r = Invoke-Wf $scr2 @("gate", "--phase", "AUDIT", "--verdict", "CLEAR", "--actual", "10", "--target", "95")
Assert-Eq "22 gate never ADVANCEs on an unmet threshold" "FAIL" (Get-JsonField $r.Output "result")
$r = Invoke-Wf $scr2 @("next")
Assert-Contains "23 AUDIT still pending after failed threshold (did not silently advance)" $r.Output '"phase":"AUDIT"'

$r = Invoke-Wf $scr2 @("gate", "--phase", "AUDIT", "--verdict", "CLEAR", "--actual", "96", "--target", "95")
Assert-Eq "24 gate advances once threshold is actually met" "ADVANCE" (Get-JsonField $r.Output "result")

$r = Invoke-Wf $scr2 @("gate", "--phase", "SECURITY", "--verdict", "BLOCKED", "--reason", "critical-finding")
Assert-Eq "25 gate PAUSEs on a recognized pauseWhen reason" "PAUSE" (Get-JsonField $r.Output "result")
Assert-Contains "26 Blocking Issues populated on PAUSE" (Get-Content (Join-Path $scr2 ".llm/workflow-state.md") -Raw) "critical-finding"

$r1 = Invoke-Wf $scr2 @("next")
$r2 = Invoke-Wf $scr2 @("next")
Assert-Eq "27 resumability: next is idempotent across repeated calls" $r1.Output $r2.Output
Assert-Contains "28 resumability: paused phase (SECURITY) still returned" $r1.Output '"phase":"SECURITY"'

Invoke-Wf $scr2 @("gate", "--phase", "SECURITY", "--verdict", "CLEAR") | Out-Null
Assert-Contains "29 clearing the pause resets Blocking Issues to [None]" (Get-Content (Join-Path $scr2 ".llm/workflow-state.md") -Raw) "[None]"
$r = Invoke-Wf $scr2 @("next")
Assert-Contains "30 pipeline resumes forward after the block clears" $r.Output '"phase":"DOCUMENT"'

$r = Invoke-Wf $scr2 @("gate", "--phase", "DOCUMENT", "--verdict", "done", "--reason", "not-a-real-reason")
Assert-Eq "31 an unrecognized --reason is rejected" "1" $r.ExitCode

$scr3 = Join-Path $env:TEMP "wf-ps-t3-$(Get-Random)"
New-Scratch $scr3
"## Verdict" | Set-Content (Join-Path $scr3 ".llm/spec-review/2026-01-01-test.md")
"CLEAR" | Add-Content (Join-Path $scr3 ".llm/spec-review/2026-01-01-test.md")
Invoke-Wf $scr3 @("init", "--task", "t3", "--pipeline", "software") | Out-Null
$r = Invoke-Wf $scr3 @("next")
Assert-Contains "32 SPEC_REVIEW_GATE auto-skips when a fresh CLEAR report exists" $r.Output '"phase":"RED"'

$scr4 = Join-Path $env:TEMP "wf-ps-t4-$(Get-Random)"
New-Scratch $scr4
"## Verdict" | Set-Content (Join-Path $scr4 ".llm/spec-review/2026-01-01-test.md")
"CLEAR" | Add-Content (Join-Path $scr4 ".llm/spec-review/2026-01-01-test.md")
Start-Sleep -Seconds 2
"newer spec" | Set-Content (Join-Path $scr4 "docs/spec/foo.md")
Push-Location $scr4; git add docs/spec/foo.md; git commit -q -m "update spec"; Pop-Location
Invoke-Wf $scr4 @("init", "--task", "t4", "--pipeline", "software") | Out-Null
$r = Invoke-Wf $scr4 @("next")
Assert-Contains "33 SPEC_REVIEW_GATE does not skip when the report predates a spec change" $r.Output '"phase":"SPEC_REVIEW_GATE"'

$scr5 = Join-Path $env:TEMP "wf-ps-t5-$(Get-Random)"
New-Scratch $scr5
Invoke-Wf $scr5 @("init", "--task", "sw", "--pipeline", "software") | Out-Null
Push-Location $scr5; git switch main -q; Pop-Location
Invoke-Wf $scr5 @("init", "--task", "in", "--pipeline", "infrastructure") | Out-Null
$r = Invoke-Wf $scr5 @("next")
Assert-Eq "34 next with two active pipelines and no --pipeline errors" "1" $r.ExitCode
$r = Invoke-Wf $scr5 @("next", "--pipeline", "software")
Assert-Contains "35 next --pipeline disambiguates correctly" $r.Output '"phase":"SPEC_REVIEW_GATE"'

$scr6 = Join-Path $env:TEMP "wf-ps-t6-$(Get-Random)"
New-Scratch $scr6
Invoke-Wf $scr6 @("init", "--task", "t1", "--pipeline", "software") | Out-Null
$r = Invoke-Wf $scr6 @("complete", "--task", "t1")
Assert-Eq "36 complete refuses when the pipeline isn't finished" "1" $r.ExitCode

Write-Host ""
Write-Host "Tier 3 - classify"

$scr7 = Join-Path $env:TEMP "wf-ps-t7-$(Get-Random)"
New-Scratch $scr7
@'
classify:
  frontend: ["docs/spec/components/**", "docs/spec/ui/**"]
  backend: ["docs/spec/interfaces/**"]
  infrastructure: ["docs/spec/infrastructure/**", "docs/spec/modules/**"]
'@ | Set-Content (Join-Path $scr7 ".tech-decisions.yml")
@'
- [ ] t1 Implement auth
  - Context: docs/spec/interfaces/auth-operations.md
- [ ] t2 Build login form
  - Context: docs/spec/components/login-form.md
- [ ] t3 Nothing resolvable
  - Context: no spec path here
- [ ] t4 Conflicting signals
  - Context: docs/spec/interfaces/x.md and docs/spec/components/y.md
'@ | Set-Content (Join-Path $scr7 ".llm/tasks.md")

$r = Invoke-Wf $scr7 @("classify", "--task", "t1")
Assert-Eq "37 classify resolves backend from docs/spec/interfaces/" "backend" (Get-JsonField $r.Output "domain")
$r = Invoke-Wf $scr7 @("classify", "--task", "t2")
Assert-Eq "38 classify resolves frontend from docs/spec/components/" "frontend" (Get-JsonField $r.Output "domain")
$r = Invoke-Wf $scr7 @("classify", "--task", "t3")
Assert-Eq "39 classify with no resolvable path is ambiguous" "ambiguous" (Get-JsonField $r.Output "domain")
$r = Invoke-Wf $scr7 @("classify", "--task", "t4")
Assert-Eq "40 classify with conflicting signals is ambiguous (preserved from the old prose)" "ambiguous" (Get-JsonField $r.Output "domain")
$r = Invoke-Wf $scr7 @("classify", "--path", "docs/spec/infrastructure/network-vpc.md")
Assert-Eq "41 classify resolves infrastructure via direct --path" "infrastructure" (Get-JsonField $r.Output "domain")
Remove-Item -Force (Join-Path $scr7 ".tech-decisions.yml")
$r = Invoke-Wf $scr7 @("classify", "--task", "t1")
Assert-Eq "42 classify is ambiguous (not an error) when .tech-decisions.yml is absent" "ambiguous" (Get-JsonField $r.Output "domain")

Write-Host ""
Write-Host "Tier 4 - context"

$scr8 = Join-Path $env:TEMP "wf-ps-t8-$(Get-Random)"
New-Scratch $scr8
New-Item -ItemType Directory -Path (Join-Path $scr8 "docs/spec") -Force | Out-Null
@'
### ASSERT-0001: Login succeeds

```yaml
id: ASSERT-0001
module: auth
tags: [security]
given: a registered user with correct credentials
when: they submit the login form
then: a session token is issued
requirementRef: REQ-0001
```

### ASSERT-0002: Order total excludes tax

```yaml
id: ASSERT-0002
module: orders
given: a tax-exempt customer
when: an order total is calculated
then: tax is not applied
```
'@ | Set-Content (Join-Path $scr8 "docs/spec/assertions.md")

$r = Invoke-Wf $scr8 @("context", "--module", "auth")
Assert-Contains "43 context returns matching-module assertions" $r.Output "ASSERT-0001"
Assert-Contains "43b context surfaces an assertion's requirementRef when present" $r.Output "REQ-0001"
$r = Invoke-Wf $scr8 @("context", "--module", "orders")
Assert-Contains "44 context scopes strictly to the requested module" $r.Output "ASSERT-0002"
if ($r.Output.Contains("ASSERT-0001")) { Fail "44b context must not leak other modules' assertions" "found ASSERT-0001 in orders query" } else { Pass "44b context must not leak other modules' assertions" }
$r = Invoke-Wf $scr8 @("context", "--module", "orders", "--agent", "security-reviewer")
Assert-Eq "45 context filters to security-tagged only for security-reviewer" '{"module":"orders","assertions":[],"external":[]}' $r.Output
$r = Invoke-Wf $scr8 @("context", "--module", "auth", "--agent", "security-reviewer")
Assert-Contains "46 security-reviewer still sees security-tagged assertions for its module" $r.Output "ASSERT-0001"
$r = Invoke-Wf $scr8 @("context", "--module", "nothing")
Assert-Eq "47 context returns an empty list for an unmatched module, not an error" '{"module":"nothing","assertions":[],"external":[]}' $r.Output
Remove-Item -Force (Join-Path $scr8 "docs/spec/assertions.md")
$r = Invoke-Wf $scr8 @("context", "--module", "auth")
Assert-Eq "48 context is empty (not an error) when assertions.md doesn't exist" '{"module":"auth","assertions":[],"external":[]}' $r.Output

Write-Host ""
Write-Host "Tier 5 - tasks next"

$scr9 = Join-Path $env:TEMP "wf-ps-t9-$(Get-Random)"
New-Scratch $scr9
@'
- [ ] 1.0 Core shared types

```yaml
id: "1.0"
title: "Core shared types"
issue: "#7"
deps: []
criticality: domain_logic
specRefs: []
status: ready
domain: backend
```

- [ ] 1.1 Domain types

```yaml
id: "1.1"
title: "Domain types"
deps: ["1.0"]
criticality: domain_logic
specRefs: []
status: ready
domain: backend
```
'@ | Set-Content (Join-Path $scr9 ".llm/tasks.md")

$r = Invoke-Wf $scr9 @("tasks", "next")
Assert-Eq "49 tasks next returns the task with no unmet deps first, with its issue" "1.0 #7" "$(Get-JsonField $r.Output "id") $(Get-JsonField $r.Output "issue")"

function Set-FirstReadyDone([string]$Dir) {
    $path = Join-Path $Dir ".llm/tasks.md"
    $raw = Get-Content $path -Raw
    $idx = $raw.IndexOf("status: ready")
    $raw = $raw.Remove($idx, "status: ready".Length).Insert($idx, "status: done")
    Set-Content -Path $path -Value $raw -NoNewline
}

Set-FirstReadyDone $scr9
$r = Invoke-Wf $scr9 @("tasks", "next")
Assert-Contains "50 tasks next advances once the dependency is done" $r.Output '"id":"1.1"'

Set-FirstReadyDone $scr9
$r = Invoke-Wf $scr9 @("tasks", "next")
Assert-Eq "51 tasks next reports all-done once every task is done" '{"task":null,"reason":"all-done"}' $r.Output

@'
- [ ] 2.0 A

```yaml
id: "2.0"
title: "A"
deps: ["2.1"]
criticality: domain_logic
specRefs: []
status: ready
domain: backend
```

- [ ] 2.1 B

```yaml
id: "2.1"
title: "B"
deps: ["2.0"]
criticality: domain_logic
specRefs: []
status: ready
domain: backend
```
'@ | Set-Content (Join-Path $scr9 ".llm/tasks.md")
$r = Invoke-Wf $scr9 @("tasks", "next")
Assert-Eq "52 tasks next detects a dependency cycle instead of silently misordering" "cycle-detected" (Get-JsonField $r.Output "reason")

Remove-Item -Force (Join-Path $scr9 ".llm/tasks.md")
$r = Invoke-Wf $scr9 @("tasks", "next")
Assert-Eq "53 tasks next is a clean no-op (not an error) when tasks.md is absent" '{"task":null,"reason":"no-tasks-file"}' $r.Output

$scr10 = Join-Path $env:TEMP "wf-ps-t10-$(Get-Random)"
New-Scratch $scr10
@'
- [ ] c1 Some task

```yaml
id: "c1"
title: "Some task"
deps: []
criticality: domain_logic
specRefs: []
status: ready
domain: backend
demo: "git --version"
```
'@ | Set-Content (Join-Path $scr10 ".llm/tasks.md")
Invoke-Wf $scr10 @("init", "--task", "c1", "--pipeline", "software") | Out-Null
Invoke-Wf $scr10 @("gate", "--phase", "SPEC_REVIEW_GATE", "--verdict", "CLEAR") | Out-Null
Invoke-Wf $scr10 @("gate", "--phase", "RED", "--verdict", "done") | Out-Null
Invoke-Wf $scr10 @("gate", "--phase", "GREEN", "--verdict", "done") | Out-Null
Invoke-Wf $scr10 @("gate", "--phase", "REFACTOR", "--verdict", "CLEAN") | Out-Null
Invoke-Wf $scr10 @("gate", "--phase", "AUDIT", "--verdict", "CLEAR") | Out-Null
Invoke-Wf $scr10 @("gate", "--phase", "SECURITY", "--verdict", "CLEAR") | Out-Null
Invoke-Wf $scr10 @("gate", "--phase", "DOCUMENT", "--verdict", "done") | Out-Null
Invoke-Wf $scr10 @("run") | Out-Null
Invoke-Wf $scr10 @("gate", "--phase", "VERIFY", "--verdict", "PASS") | Out-Null
Invoke-Wf $scr10 @("complete", "--task", "c1") | Out-Null
$content = Get-Content (Join-Path $scr10 ".llm/tasks.md") -Raw
Assert-Contains "54 complete also flips the structured task record's status to done" $content "status: done"
Assert-Contains "55 complete still flips the prose checkbox too" $content "- [x] c1"

Write-Host ""
Write-Host "Tier 6 - risk-tier gate"

$scr11 = Join-Path $env:TEMP "wf-ps-t11-$(Get-Random)"
New-Scratch $scr11
Invoke-Wf $scr11 @("init", "--task", "r1", "--pipeline", "software") | Out-Null

$r = Invoke-Wf $scr11 @("tier", "--files-changed", "2")
Assert-Eq "56 tier computes minimal for <=3 files changed, no risk paths" "minimal" (Get-JsonField $r.Output "tier")
$stateContent = Get-Content (Join-Path $scr11 ".llm/workflow-state.md") -Raw
Assert-Contains "57 tier writes Tier + Tier Reason into the active state file" $stateContent "**Tier:** minimal"

$r = Invoke-Wf $scr11 @("tier", "--files-changed", "8")
Assert-Eq "58 tier computes standard for a mid-range file count" "standard" (Get-JsonField $r.Output "tier")

$r = Invoke-Wf $scr11 @("tier", "--files-changed", "20")
Assert-Eq "59 tier computes elevated for >15 files changed" "elevated" (Get-JsonField $r.Output "tier")

$r = Invoke-Wf $scr11 @("tier", "--files-changed", "2", "--untested-module", "auth")
Assert-Eq "60 tier computes elevated when a touched module has no existing tests" "elevated" (Get-JsonField $r.Output "tier")

'risk_paths: ["src/auth/**", "src/safety/**"]' | Set-Content (Join-Path $scr11 ".tech-decisions.yml")
$r = Invoke-Wf $scr11 @("tier", "--files-changed", "2", "--path", "src/auth/session.rs")
Assert-Eq "61 tier computes elevated when a touched path matches risk_paths, regardless of file count" "elevated" (Get-JsonField $r.Output "tier")

$r = Invoke-Wf $scr11 @("tier", "--files-changed", "2", "--override", "elevated")
Assert-Eq "62 human override up (minimal -> elevated) is accepted" "elevated" (Get-JsonField $r.Output "tier")
Assert-Eq "63 an accepted override reports overridden=true" "true" (Get-JsonField $r.Output "overridden")

$r = Invoke-Wf $scr11 @("tier", "--files-changed", "2", "--path", "src/auth/session.rs", "--override", "minimal")
Assert-Eq "64 override cannot force a risk_paths-triggered elevated tier down" "elevated" (Get-JsonField $r.Output "tier")
Assert-Contains "65 a rejected override explains the refusal" $r.Output "cannot override down from elevated"

# The same list written every other way YAML allows.
function Test-RiskCase([string]$Name, [string]$Config, [string]$Path) {
    $Config | Set-Content (Join-Path $scr11 ".tech-decisions.yml")
    $r = Invoke-Wf $scr11 @("tier", "--files-changed", "2", "--path", $Path, "--override", "minimal")
    Assert-Eq $Name "elevated" (Get-JsonField $r.Output "tier")
}
Test-RiskCase "242 risk_paths as brackets over several lines" "risk_paths: [`n  `"src/auth/**`",`n  `"src/safety/**`"`n]" "src/safety/a.rs"
Test-RiskCase "243 risk_paths as a block list" "risk_paths:`n  - `"src/auth/**`"  # sign-in`n`n  # and safety`n  - 'src/safety/**'`nother: 1" "src/safety/a.rs"
Test-RiskCase "244 risk_paths as a block list at the key's indent" "risk_paths:`n- `"src/auth/**`"`n- src/safety/**" "src/safety/a.rs"
Test-RiskCase "245 risk_paths as brackets on the next line" "risk_paths:`n  [`"src/auth/**`"]" "src/auth/a.rs"
Test-RiskCase "246 risk_paths with brackets and # inside quotes" "risk_paths: [  # pages`n  `"app/[[]id]/**`",`n  `"a #b/**`"`n]" "app/[id]/page.ts"
Test-RiskCase "247 risk_paths in single quotes" "risk_paths: ['src/auth/**']" "src/auth/a.rs"

"risk_paths: [`n  `"src/auth/**`"" | Set-Content (Join-Path $scr11 ".tech-decisions.yml")
$r = Invoke-Wf $scr11 @("tier", "--files-changed", "2", "--path", "src/auth/a.rs")
Assert-Eq "248 a list that is never closed stops tier" 1 $r.ExitCode
Assert-Contains "249 and names the setting" $r.Output "risk_paths"
"risk_paths:`n  auth: src/auth/**" | Set-Content (Join-Path $scr11 ".tech-decisions.yml")
$r = Invoke-Wf $scr11 @("tier", "--files-changed", "2", "--path", "src/auth/a.rs")
Assert-Eq "250 a map where the list belongs stops tier" 1 $r.ExitCode

"classify:`n  frontend: [`n`"src/ui/**`"`n]`n  backend:`n    - `"src/api/**`"" | Set-Content (Join-Path $scr11 ".tech-decisions.yml")
$r = Invoke-Wf $scr11 @("classify", "--path", "src/ui/a.ts")
Assert-Contains "251 classify reads brackets over several lines" $r.Output '"domain":"frontend"'
$r = Invoke-Wf $scr11 @("classify", "--path", "src/api/a.ts")
Assert-Contains "252 classify reads a block list" $r.Output '"domain":"backend"'
Remove-Item -Force (Join-Path $scr11 ".tech-decisions.yml")

$scr12 = Join-Path $env:TEMP "wf-ps-t12-$(Get-Random)"
New-Scratch $scr12
Invoke-Wf $scr12 @("init", "--task", "r2", "--pipeline", "software") | Out-Null
Invoke-Wf $scr12 @("tier", "--files-changed", "2") | Out-Null
Invoke-Wf $scr12 @("gate", "--phase", "SPEC_REVIEW_GATE", "--verdict", "CLEAR") | Out-Null
Invoke-Wf $scr12 @("gate", "--phase", "RED", "--verdict", "done") | Out-Null
Invoke-Wf $scr12 @("gate", "--phase", "GREEN", "--verdict", "done") | Out-Null
$r = Invoke-Wf $scr12 @("gate", "--phase", "REFACTOR", "--verdict", "CLEAN")
Assert-Eq "66 gate on REFACTOR advances to AUDIT even under tier:minimal (the skip is lazy, applied only by next)" "AUDIT" (Get-JsonField $r.Output "nextPhase")
$r = Invoke-Wf $scr12 @("next")
Assert-Contains "67 next under tier:minimal returns only SECURITY (AUDIT auto-skipped)" $r.Output '"phase":"SECURITY"'
if ($r.Output.Contains('"phase":"AUDIT"')) {
    Fail "68 AUDIT must not appear in next's phases under tier:minimal" "found AUDIT in $($r.Output)"
} else {
    Pass "68 AUDIT must not appear in next's phases under tier:minimal"
}
$r = Invoke-Wf $scr12 @("gate", "--phase", "SECURITY", "--verdict", "CLEAR")
Assert-Eq "69 gate on SECURITY advances to DOCUMENT even under tier:minimal (the skip is lazy)" "DOCUMENT" (Get-JsonField $r.Output "nextPhase")
$r = Invoke-Wf $scr12 @("next")
Assert-Contains "70 next under tier:minimal returns RUN directly (DOCUMENT auto-skipped, RUN never is)" $r.Output '"phase":"RUN"'
$stateContent12 = Get-Content (Join-Path $scr12 ".llm/workflow-state.md") -Raw
Assert-Contains "70b a skipOnTier skip leaves an audit-trail entry Verifier can recognize as exempt" $stateContent12 "AUDIT: skipped (tier: minimal, skipOnTier)"

Write-Host ""
Write-Host "Tier 7 - code-review fixes (multi-reason pauseWhen, init resume, skip audit trail)"

$scr13 = Join-Path $env:TEMP "wf-ps-t13-$(Get-Random)"
New-Scratch $scr13
Invoke-Wf $scr13 @("init", "--task", "p1", "--pipeline", "software") | Out-Null
Invoke-Wf $scr13 @("gate", "--phase", "SPEC_REVIEW_GATE", "--verdict", "CLEAR") | Out-Null
Invoke-Wf $scr13 @("gate", "--phase", "RED", "--verdict", "done") | Out-Null
Invoke-Wf $scr13 @("gate", "--phase", "GREEN", "--verdict", "done") | Out-Null
Invoke-Wf $scr13 @("gate", "--phase", "REFACTOR", "--verdict", "CLEAN") | Out-Null
$r = Invoke-Wf $scr13 @("gate", "--phase", "AUDIT", "--verdict", "BLOCKED", "--reason", "safety-critical-survivor")
Assert-Eq "71 AUDIT pauses on the FIRST of its two pauseWhen reasons (safety-critical-survivor)" "PAUSE" (Get-JsonField $r.Output "result")

$scr14 = Join-Path $env:TEMP "wf-ps-t14-$(Get-Random)"
New-Scratch $scr14
Invoke-Wf $scr14 @("init", "--task", "p2", "--pipeline", "software") | Out-Null
Invoke-Wf $scr14 @("gate", "--phase", "SPEC_REVIEW_GATE", "--verdict", "CLEAR") | Out-Null
Invoke-Wf $scr14 @("gate", "--phase", "RED", "--verdict", "done") | Out-Null
Invoke-Wf $scr14 @("gate", "--phase", "GREEN", "--verdict", "done") | Out-Null
Invoke-Wf $scr14 @("gate", "--phase", "REFACTOR", "--verdict", "CLEAN") | Out-Null
$r = Invoke-Wf $scr14 @("gate", "--phase", "AUDIT", "--verdict", "BLOCKED", "--reason", "formal-counterexample")
Assert-Eq "72 AUDIT pauses on the SECOND of its two pauseWhen reasons (formal-counterexample)" "PAUSE" (Get-JsonField $r.Output "result")

$scr15 = Join-Path $env:TEMP "wf-ps-t15-$(Get-Random)"
New-Scratch $scr15
Invoke-Wf $scr15 @("init", "--task", "p3", "--pipeline", "software") | Out-Null
Invoke-Wf $scr15 @("gate", "--phase", "SPEC_REVIEW_GATE", "--verdict", "CLEAR") | Out-Null
Invoke-Wf $scr15 @("gate", "--phase", "RED", "--verdict", "done") | Out-Null
$r = Invoke-Wf $scr15 @("init", "--task", "p3", "--pipeline", "software")
Assert-Eq "73 re-running init on an in-progress task resumes (returns the current phase, not the first)" "GREEN" (Get-JsonField $r.Output "phase")
$stateContent15 = Get-Content (Join-Path $scr15 ".llm/workflow-state.md") -Raw
Assert-Contains "74 re-running init does not reset Current Phase in the state file" $stateContent15 "**Current Phase:** GREEN"

Write-Host ""
Write-Host "Tier 8 - the gate fails closed (verdicts, phase order, malformed input)"

# Drives a fresh scratch repo up to (not past) the named software phase.
function Step-To([string]$Dir, [string]$Stop) {
    Invoke-Wf $Dir @("init", "--task", "g1", "--pipeline", "software") | Out-Null
    foreach ($p in @("SPEC_REVIEW_GATE", "RED", "GREEN", "REFACTOR", "AUDIT", "SECURITY", "DOCUMENT", "RUN")) {
        if ($p -eq $Stop) { return }
        if ($p -eq "RUN") { Invoke-Wf $Dir @("run") | Out-Null; continue }
        Invoke-Wf $Dir @("gate", "--phase", $p, "--verdict", "done") | Out-Null
    }
}

$scr16 = Join-Path $env:TEMP "wf-ps-t16-$(Get-Random)"
New-Scratch $scr16
Step-To $scr16 "VERIFY"
$r = Invoke-Wf $scr16 @("gate", "--phase", "VERIFY", "--verdict", "FAIL")
Assert-Eq "75 verdict FAIL without a --reason never advances" "FAIL" (Get-JsonField $r.Output "result")
Assert-Eq "76 verdict FAIL never returns onPass=open-pr" "null" (Get-JsonField $r.Output "onPass")
Assert-Contains "77 verdict FAIL is recorded under Blocking Issues" (Get-Content (Join-Path $scr16 ".llm/workflow-state.md") -Raw) "**[VERIFY]** verdict-fail"
$r = Invoke-Wf $scr16 @("next")
Assert-Contains "78 VERIFY is still pending after verdict FAIL" $r.Output '"phase":"VERIFY"'
$r = Invoke-Wf $scr16 @("gate", "--phase", "VERIFY", "--verdict", "BLOCKED")
Assert-Eq "79 verdict BLOCKED without a --reason pauses" "PAUSE" (Get-JsonField $r.Output "result")
$r = Invoke-Wf $scr16 @("gate", "--phase", "VERIFY", "--verdict", "fail", "--reason", "fail")
Assert-Eq "80 verdicts are case-insensitive and a pauseWhen reason still pauses" "PAUSE" (Get-JsonField $r.Output "result")
$r = Invoke-Wf $scr16 @("gate", "--phase", "VERIFY", "--verdict", "looks-good")
Assert-Eq "81 an unrecognized --verdict is rejected" "1" $r.ExitCode
$r = Invoke-Wf $scr16 @("gate", "--phase", "VERIFY", "--verdict", "PASS", "--reason", "critical-finding")
Assert-Eq "82 a reason the phase does not list is rejected, not ignored" "1" $r.ExitCode
$r = Invoke-Wf $scr16 @("gate", "--phase", "VERIFY", "--verdict", "PASS", "--actual", "10")
Assert-Eq "83 --actual without --target is rejected, not ignored" "1" $r.ExitCode
$r = Invoke-Wf $scr16 @("gate", "--phase", "VERIFY", "--verdict", "PASS", "--actual", "unknown", "--target", "80")
Assert-Eq "84 a non-numeric threshold is rejected" "1" $r.ExitCode
$r = Invoke-Wf $scr16 @("gate", "--phase", "VERIFY", "--verdict", "PASS")
Assert-Eq "85 VERIFY still passes once the verdict is PASS" "open-pr" (Get-JsonField $r.Output "onPass")
$r = Invoke-Wf $scr16 @("gate", "--phase", "VERIFY", "--verdict", "PASS", "--pipeline", "software")
Assert-Eq "86 gating a finished pipeline is rejected" "1" $r.ExitCode

$scr17 = Join-Path $env:TEMP "wf-ps-t17-$(Get-Random)"
New-Scratch $scr17
Step-To $scr17 "RED"
$r = Invoke-Wf $scr17 @("gate", "--phase", "VERIFY", "--verdict", "PASS")
Assert-Eq "87 gating a later phase out of order is rejected" "1" $r.ExitCode
Assert-Contains "88 an out-of-order gate leaves Current Phase alone" (Get-Content (Join-Path $scr17 ".llm/workflow-state.md") -Raw) "**Current Phase:** RED"

$scr18 = Join-Path $env:TEMP "wf-ps-t18-$(Get-Random)"
New-Scratch $scr18
Step-To $scr18 "AUDIT"
$r = Invoke-Wf $scr18 @("gate", "--phase", "SECURITY", "--verdict", "CLEAR")
Assert-Eq "89 parallel phases may gate in either order" "0" $r.ExitCode
$r = Invoke-Wf $scr18 @("gate", "--phase", "SECURITY", "--verdict", "FAIL")
Assert-Eq "90 re-gating a phase that already passed is rejected" "1" $r.ExitCode

Write-Host ""
Write-Host "Tier 9 - check, run, demos and stubs"

# An empty demo omits the field.
function Set-TaskFile([string]$Dir, [string]$Status1, [string]$Demo1, [string]$Demo2) {
    $out = @()
    foreach ($n in 1, 2) {
        $status = if ($n -eq 1) { $Status1 } else { "ready" }
        $demo = if ($n -eq 1) { $Demo1 } else { $Demo2 }
        $out += "- [ ] s$n Slice", "", '```yaml', "id: `"s$n`"", "issue: `"#1$n`"", 'title: "Slice"', "deps: []", "status: $status", "domain: backend"
        if ($demo) { $out += "demo: `"$demo`"" }
        $out += '```', ""
    }
    $out | Set-Content "$Dir/.llm/tasks.md"
}
function Step-ToRun([string]$Dir, [string]$Task) {
    Invoke-Wf $Dir @("init", "--task", $Task, "--pipeline", "software") | Out-Null
    foreach ($p in @("SPEC_REVIEW_GATE", "RED", "GREEN", "REFACTOR", "AUDIT", "SECURITY", "DOCUMENT")) {
        Invoke-Wf $Dir @("gate", "--phase", $p, "--verdict", "done") | Out-Null
    }
}
function Get-Fields($R, [string[]]$Names) {
    return (@($R.ExitCode) + @($Names | ForEach-Object { Get-JsonField $R.Output $_ })) -join " "
}

$scr20 = Join-Path $env:TEMP "wf-ps-t20-$(Get-Random)"
New-Scratch $scr20
$r = Invoke-Wf $scr20 @("check")
Assert-Eq "91 check passes and exits 0 when every command does" "0 PASS 2" (Get-Fields $r @("result", "steps"))
$r = Invoke-Wf $scr20 @("check", "--fast")
Assert-Eq "92 check --fast runs only checks.fast" "1" (Get-JsonField $r.Output "steps")
Set-GoodConfig $scr20 -Test "git no-such-command"
$r = Invoke-Wf $scr20 @("check")
Assert-Eq "93 one failing command fails check" "1 FAIL" (Get-Fields $r @("result"))
Assert-Contains "94 check names what failed" $r.Output '"failed":["test"]'
Assert-Contains "95 check keeps the failing command's output" (Get-Content "$scr20/.llm/check/test.log" -Raw) "no-such-command"
Edit-File "$scr20/.tech-decisions.yml" 'full: .*' 'full: [build, lint]'
$r = Invoke-Wf $scr20 @("check")
Assert-Contains "96 a listed check with no command fails instead of being skipped" $r.Output '"failed":["lint"]'
Edit-File "$scr20/.tech-decisions.yml" 'full: .*' 'full: []'
$r = Invoke-Wf $scr20 @("check")
Assert-Eq "97 an empty check list is an error, not a pass" "1" $r.ExitCode
Remove-Item -Force "$scr20/.tech-decisions.yml"
$r = Invoke-Wf $scr20 @("check")
Assert-Eq "98 check without .tech-decisions.yml fails" "1 FAIL" (Get-Fields $r @("result"))
Set-GoodConfig $scr20
New-Item -ItemType Directory "$scr20/deep/er" | Out-Null
"x" | Set-Content "$scr20/deep/er/x.nomatch"
$r = Invoke-Wf $scr20 @("check")
Assert-Eq "99 toolchain detection finds a match in a subfolder" "other" (Get-JsonField $r.Output "toolchain")

$scrM = Join-Path $env:TEMP "wf-ps-mixed-$(Get-Random)"
New-Scratch $scrM
@'
toolchains:
  default: fallback
  detect:
    - if_exists: "*.csproj|*.sln"
      toolchain: dotnet
    - if_exists: "package.json"
      toolchain: typescript
'@ | Set-Content "$scrM/.tech-decisions.yml"
foreach ($d in "src/Api", "web/[id]", ".llm") { New-Item -ItemType Directory (Join-Path $scrM $d) -Force | Out-Null }
foreach ($f in "App.sln", "src/Api/Api.csproj", "web/package.json", "web/[id]/package.json") { [IO.File]::WriteAllText((Join-Path $scrM $f), "") }
@'
```yaml
id: "1.0"
paths: ["web/src/new.ts", "src/Api/"]
```
```yaml
id: "2.0"
```
'@ | Set-Content "$scrM/.llm/tasks.md"
$r = Invoke-Wf $scrM @("toolchain", "--path", "web/src/new.ts")
Assert-Contains "M1 the nearest manifest wins over the root's" $r.Output '{"toolchains":[{"toolchain":"typescript","directories":["web"],"paths":["web/src/new.ts"]}]}'
$r = Invoke-Wf $scrM @("toolchain", "--task", "1.0")
Assert-Contains "M2 a task across two stacks gets both" $r.Output '{"toolchains":[{"toolchain":"typescript","directories":["web"],"paths":["web/src/new.ts"]},{"toolchain":"dotnet","directories":["src/Api"],"paths":["src/Api/"]}]}'
$r = Invoke-Wf $scrM @("toolchain", "--task", "2.0")
Assert-Contains "M3 a task without paths gets the repository's toolchain and says so" $r.Output '{"toolchains":[{"toolchain":"dotnet","directories":["."],"paths":[]}],"reason":"no-paths"}'
$r = Invoke-Wf $scrM @("toolchain", "--path", "web/[id]/a.ts")
Assert-Contains "M4 a folder name is not read as a pattern" $r.Output '"directories":["web/[id]"]'
$r = Invoke-Wf $scrM @("toolchain", "--path", "docs/readme.md")
Assert-Contains "M5 a path with no manifest above it but the root's" $r.Output '"toolchain":"dotnet","directories":["."]'
Remove-Item "$scrM/App.sln"
$r = Invoke-Wf $scrM @("toolchain", "--path", "docs/readme.md")
Assert-Contains "M6 without a root manifest the repository's toolchain is used" $r.Output '"toolchain":"dotnet","directories":["."]'
Remove-Item -Recurse -Force $scrM

# Each command succeeds only in the folder that holds its file.
$scrS = Join-Path $env:TEMP "wf-ps-stacks-$(Get-Random)"
New-Scratch $scrS
function Set-StacksConfig {
    param([string]$Ignore = "")
    @"
toolchains:
  default: null
  ignore: [$Ignore]
  detect:
    - if_exists: "*.csproj|*.sln"
      toolchain: dotnet
    - if_exists: "package.json"
      toolchain: typescript
  dotnet:
    build: "git hash-object root.txt"
    test: "git --version"
  typescript:
    build: "git hash-object web.txt"
checks:
  fast: [build]
  full: [build, test]
"@ | Set-Content "$scrS/.tech-decisions.yml"
}
Set-StacksConfig
foreach ($d in "src/Api", "web") { New-Item -ItemType Directory (Join-Path $scrS $d) -Force | Out-Null }
foreach ($f in "App.sln", "root.txt", "src/Api/Api.csproj", "web/package.json", "web/web.txt") { [IO.File]::WriteAllText((Join-Path $scrS $f), "") }
$r = Invoke-Wf $scrS @("check", "--fast")
Assert-Eq "S1 check runs every stack, in its own folder, and a nested project once" "PASS dotnet,typescript 2" "$(Get-JsonField $r.Output 'result') $(($r.Output | Select-String '"toolchain":"([^"]*)"').Matches[0].Groups[1].Value) $(Get-JsonField $r.Output 'steps')"
Remove-Item "$scrS/web/web.txt"
$r = Invoke-Wf $scrS @("check", "--fast")
Assert-Contains "S2 a failure names the stack" $r.Output '"failed":["build-typescript-web"]'
$r = Invoke-Wf $scrS @("doctor")
Assert-Contains "S3 doctor wants every stack's commands" $r.Output '"failed":["checks"'
Set-StacksConfig '"web/**"'
$r = Invoke-Wf $scrS @("check")
Assert-Eq "S4 an ignored manifest is no stack" "PASS dotnet 2" "$(Get-JsonField $r.Output 'result') $(Get-JsonField $r.Output 'toolchain') $(Get-JsonField $r.Output 'steps')"
Remove-Item -Recurse -Force $scrS

$scr21 = Join-Path $env:TEMP "wf-ps-t21-$(Get-Random)"
New-Scratch $scr21
Step-ToRun $scr21 "s1"
$r = Invoke-Wf $scr21 @("gate", "--phase", "RUN", "--verdict", "PASS")
Assert-Eq "100 no verdict can gate RUN" "1" $r.ExitCode
Set-GoodConfig $scr21 -Smoke "git no-such-command"
$r = Invoke-Wf $scr21 @("run")
Assert-Eq "101 a failing smoke command fails RUN" "1 FAIL" (Get-Fields $r @("result"))
$r = Invoke-Wf $scr21 @("next")
Assert-Contains "102 RUN is still due after a failure" $r.Output '"phase":"RUN"'
Edit-File "$scr21/.tech-decisions.yml" 'smoke: .*' 'smoke: null'
$r = Invoke-Wf $scr21 @("run")
Assert-Eq "103 RUN pauses when neither smoke nor not_runnable is set" "1 PAUSE run-not-configured" (Get-Fields $r @("result", "reason"))
Edit-File "$scr21/.tech-decisions.yml" 'not_runnable: .*' 'not_runnable: "a library"'
Set-TaskFile $scr21 "ready" "" "git --version"
$r = Invoke-Wf $scr21 @("run")
Assert-Contains "104 a slice without a demo fails RUN" $r.Output '"failed":["demo-s1"]'
Set-TaskFile $scr21 "ready" "git --version" "git no-such-command"
$r = Invoke-Wf $scr21 @("run")
Assert-Eq "105 not_runnable skips smoke only, and later slices' demos are not run" "0 ADVANCE 4" (Get-Fields $r @("result", "steps"))
Assert-Contains "106 the skipped smoke is recorded" (Get-Content "$scr21/.llm/workflow-state.md" -Raw) "smoke skipped (run.not_runnable)"
$r = Invoke-Wf $scr21 @("run")
Assert-Eq "107 run outside an engine phase is rejected" "1" $r.ExitCode

$scr22 = Join-Path $env:TEMP "wf-ps-t22-$(Get-Random)"
New-Scratch $scr22
Step-ToRun $scr22 "s2"
Set-TaskFile $scr22 "done" "git no-such-command" "git --version"
$r = Invoke-Wf $scr22 @("run")
Assert-Contains "108 a broken demo from an earlier slice fails RUN" $r.Output '"failed":["demo-s1"]'
Set-TaskFile $scr22 "done" "git status" "git --version"
New-Item -ItemType Directory "$scr22/src", "$scr22/tests" | Out-Null
'throw new NotImplementedException();' | Set-Content "$scr22/src/a.cs"
$r = Invoke-Wf $scr22 @("run")
Assert-Contains "109 a stub with no owner fails RUN" $r.Output '"failed":["stubs"]'
Assert-Contains "110 the stub log gives the location" (Get-Content "$scr22/.llm/run/stubs.log" -Raw) "src/a.cs:1: no owner"
'throw new NotImplementedException(); // STUB(#12)' | Set-Content "$scr22/src/a.cs"
$r = Invoke-Wf $scr22 @("run")
Assert-Contains "111 a stub owned by the task being finished fails RUN" $r.Output '"failed":["stubs"]'
'throw new NotImplementedException(); // STUB(s2)' | Set-Content "$scr22/src/a.cs"
$r = Invoke-Wf $scr22 @("run")
Assert-Contains "112 a stub that names a task id instead of an issue fails RUN" $r.Output '"failed":["stubs"]'
'// STUB(PROJ-13): returned later', 'throw new NotImplementedException();' | Set-Content "$scr22/src/a.cs"
'- [ ] s3 Later', '', '```yaml', 'id: "s3"', 'title: "Later"', 'issue: PROJ-13', 'deps: []', 'status: ready', 'domain: backend', 'demo: "git --version"', '```' | Add-Content "$scr22/.llm/tasks.md"
'Assert.Throws<NotImplementedException>();' | Set-Content "$scr22/tests/a.cs"
$r = Invoke-Wf $scr22 @("run")
Assert-Eq "113 a stub owned by an open task passes (marker on the line above, tests ignored)" "0 ADVANCE" (Get-Fields $r @("result"))
$r = Invoke-Wf $scr22 @("run", "--release")
Assert-Contains "114 release fails on the stub and on open tasks" $r.Output '"failed":["stubs","security-controls","task-s2","task-s3"]'
Remove-Item "$scr22/src/a.cs"
'| CTRL-01 | Deny by default | implemented | src/auth.cs |' | Set-Content "$scr22/docs/spec/security-controls.md"
Edit-File "$scr22/.llm/tasks.md" '^status: ready' 'status: done'
$r = Invoke-Wf $scr22 @("run", "--release")
Assert-Eq "115 release passes with every task done and no stubs" "0 PASS" (Get-Fields $r @("result"))
Remove-Item "$scr22/.llm/tasks.md"
$r = Invoke-Wf $scr22 @("run", "--release")
Assert-Eq "116 release without structured tasks fails" "1 FAIL" (Get-Fields $r @("result"))

$scr23 = Join-Path $env:TEMP "wf-ps-t23-$(Get-Random)"
New-Scratch $scr23
Step-To $scr23 "VERIFY"
Invoke-Wf $scr23 @("gate", "--phase", "VERIFY", "--verdict", "PASS") | Out-Null
'- [ ] g1 Slice', '  - [x] 1.1 Built', '  - [ ] 1.2 Wired in', '- [ ] g2 Other', '  - [ ] 2.1 Later' | Set-Content "$scr23/.llm/tasks.md"
$r = Invoke-Wf $scr23 @("complete", "--task", "g1")
Assert-Eq "117 complete refuses a task with unticked items" "1" $r.ExitCode
Assert-Contains "118 complete names the unticked items of that task only" $r.Output 'unticked items: 1.2"'
Edit-File "$scr23/.llm/tasks.md" '\[ \] 1.2' '[x] 1.2'
$r = Invoke-Wf $scr23 @("complete", "--task", "g1")
Assert-Eq "119 complete succeeds once they are ticked" "true" (Get-JsonField $r.Output "taskMarked")

$scr24 = Join-Path $env:TEMP "wf-ps-t24-$(Get-Random)"
New-Scratch $scr24
Step-ToRun $scr24 "s1"
'while ($true) { Start-Sleep 1 }' | Set-Content "$scr24/hang.ps1"
Set-GoodConfig $scr24 -Smoke "pwsh -NoProfile -File hang.ps1"
'  timeout_seconds: 1' | Add-Content "$scr24/.tech-decisions.yml"
$r = Invoke-Wf $scr24 @("run")
Assert-Eq "120 a smoke command that never ends is stopped and fails" "1 FAIL" (Get-Fields $r @("result"))

$scr25 = Join-Path $env:TEMP "wf-ps-t25-$(Get-Random)"
New-Scratch $scr25
$r = Invoke-Wf $scr25 @("next")
Assert-Contains "121 an error raised inside a captured call still reaches stdout" $r.Output "no active task"

Write-Host ""
Write-Host "Tier 10 - external claims"

function Set-ClaimFile([string]$Dir, [string]$Status, [string[]]$Extra = @()) {
    @('### EXT-0001', '', '```yaml', 'id: EXT-0001', 'module: poller', 'claim: "Newest first unless order=asc is sent"', "status: $Status") + $Extra + '```' |
        Set-Content "$Dir/docs/spec/assumptions.md"
}
$sourced = @('source: https://example.com/docs', 'version: 2022-11-28', 'checked: 2026-01-15')

$scr26 = Join-Path $env:TEMP "wf-ps-t26-$(Get-Random)"
New-Scratch $scr26
Set-ClaimFile $scr26 "verified" $sourced
$r = Invoke-Wf $scr26 @("context", "--module", "poller")
Assert-Contains "122 context returns the module's external claims" $r.Output '"external":[{"id":"EXT-0001","claim":"Newest first unless order=asc is sent","status":"verified","source":"https://example.com/docs","version":"2022-11-28","checked":"2026-01-15"}]'
$r = Invoke-Wf $scr26 @("context", "--module", "other")
Assert-Contains "123 context leaves out other modules' claims" $r.Output '"external":[]'
Step-ToRun $scr26 "s1"
Set-TaskFile $scr26 "ready" "git --version" "git --version"
$lines = @(Get-Content "$scr26/.llm/tasks.md")
$at = [array]::IndexOf($lines, 'demo: "git --version"')
$lines[$at] = 'demo: "git --version"' + "`n" + 'externalRefs: ["EXT-0001", "EXT-0002"]'
$lines | Set-Content "$scr26/.llm/tasks.md"
$r = Invoke-Wf $scr26 @("run")
Assert-Contains "124 a task that references a missing claim fails RUN" $r.Output '"failed":["external-claims"]'
Assert-Contains "125 the log names the missing claim" (Get-Content "$scr26/.llm/run/external-claims.log" -Raw) "EXT-0002: referenced by a task"
Edit-File "$scr26/.llm/tasks.md" ', "EXT-0002"' ''
Set-ClaimFile $scr26 "verified"
$r = Invoke-Wf $scr26 @("run")
Assert-Contains "126 verified without a source fails RUN" $r.Output '"failed":["external-claims"]'
Set-ClaimFile $scr26 "contradicted" $sourced
$r = Invoke-Wf $scr26 @("run")
Assert-Contains "127 a contradicted claim fails RUN" $r.Output '"failed":["external-claims"]'
Set-ClaimFile $scr26 "probably" $sourced
$r = Invoke-Wf $scr26 @("run")
Assert-Contains "128 an unknown status fails RUN" $r.Output '"failed":["external-claims"]'
Set-ClaimFile $scr26 "assumed"
$r = Invoke-Wf $scr26 @("run")
Assert-Eq "129 an assumed claim does not fail RUN" "0 ADVANCE" (Get-Fields $r @("result"))
Assert-Contains "130 but it is reported" $r.Output '"assumed":["EXT-0001"]'
Assert-Contains "131 and recorded in the state file" (Get-Content "$scr26/.llm/workflow-state.md" -Raw) "unverified claims: EXT-0001"

function New-OldReview([string]$Dir, [string]$Task) {
    Invoke-Wf $Dir @("init", "--task", $Task, "--pipeline", "software") | Out-Null
    $report = "$Dir/.llm/spec-review/2020-01-01-x.md"
    '## Verdict', 'CLEAR' | Set-Content $report
    (Get-Item $report).LastWriteTime = [datetime]"2020-01-01"
}
function Save-Docs([string]$Dir) { git -C $Dir add docs; git -C $Dir commit -qm docs }
$scr27 = Join-Path $env:TEMP "wf-ps-t27-$(Get-Random)"
New-Scratch $scr27
New-OldReview $scr27 "f1"
Set-ClaimFile $scr27 "assumed"
Save-Docs $scr27
$r = Invoke-Wf $scr27 @("next")
Assert-Contains "132 recording a claim does not make the spec review stale" $r.Output '"phase":"RED"'
$scr28 = Join-Path $env:TEMP "wf-ps-t28-$(Get-Random)"
New-Scratch $scr28
New-OldReview $scr28 "f2"
"x" | Set-Content "$scr28/docs/spec/architecture.md"
Save-Docs $scr28
$r = Invoke-Wf $scr28 @("next")
Assert-Contains "133 any other spec change still does" $r.Output '"phase":"SPEC_REVIEW_GATE"'

Write-Host ""
Write-Host "Tier 11 - security controls"

function Set-Control([string]$Dir, [string]$Status, [string]$Evidence) {
    '| ID | Control | Status | Evidence |', '|---|---|---|---|', "| CTRL-01 | Deny by default | $Status | $Evidence |" | Set-Content "$Dir/docs/spec/security-controls.md"
}
$scr29 = Join-Path $env:TEMP "wf-ps-t29-$(Get-Random)"
New-Scratch $scr29
Step-ToRun $scr29 "s1"
Set-TaskFile $scr29 "ready" "git --version" "git --version"
Set-Control $scr29 "planned (#11)" ""
$r = Invoke-Wf $scr29 @("run")
Assert-Contains "134 a control planned for the task being finished fails RUN" $r.Output '"failed":["security-controls"]'
Set-Control $scr29 "planned (s2)" ""
$r = Invoke-Wf $scr29 @("run")
Assert-Contains "135 a control that names a task id instead of an issue fails RUN" $r.Output '"failed":["security-controls"]'
Set-Control $scr29 "implemented" ""
$r = Invoke-Wf $scr29 @("run")
Assert-Contains "136 implemented without evidence fails RUN" $r.Output '"failed":["security-controls"]'
Set-Control $scr29 "missing" "nothing"
$r = Invoke-Wf $scr29 @("run")
Assert-Contains "137 a missing control fails RUN" $r.Output '"failed":["security-controls"]'
Assert-Contains "138 the log names the control" (Get-Content "$scr29/.llm/run/security-controls.log" -Raw) "CTRL-01: status 'missing'"
Set-Control $scr29 "planned (#12)" ""
$r = Invoke-Wf $scr29 @("run", "--release")
Assert-Contains "139 a planned control fails a release" $r.Output '"failed":["security-controls",'
$r = Invoke-Wf $scr29 @("run")
Assert-Eq "140 a control planned for an open task passes RUN" "0 ADVANCE" (Get-Fields $r @("result"))

Write-Host ""
Write-Host "Tier 12 - doctor"

$scr30 = Join-Path $env:TEMP "wf-ps-t30-$(Get-Random)"
New-Scratch $scr30
$script:DocDir = $scr30
# Runs doctor in its own process, so its notes on stderr can be captured.
function Get-Doctor([string[]]$Options = @()) {
    $shell = (Get-Process -Id $PID).Path
    Push-Location $script:DocDir
    try {
        $all = @(& $shell -NoProfile -File "tools/workflow/workflow.ps1" doctor @Options 2>&1 | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
    } finally { Pop-Location }
    $json = @($all | Where-Object { $_.StartsWith("{") }) -join ""
    return [PSCustomObject]@{ Line = "$code $json"; Notes = $all -join "`n" }
}
function Set-WfFile([string]$Name, [string[]]$Lines) {
    New-Item -ItemType Directory -Path "$script:DocDir/.github/workflows" -Force | Out-Null
    $Lines | Set-Content "$script:DocDir/.github/workflows/$Name"
}
function Set-Ci([string[]]$Lines) { Set-WfFile "ci.yml" $Lines }
$callsCheck = "  - run: bash tools/workflow/workflow.sh check"
Remove-Item -Force "$scr30/.workflow-version"
$r = Get-Doctor
Assert-Eq "141 no CI configuration fails, and so does no version file" '1 {"result":"FAIL","failed":["engine","ci"],"warnings":[]}' $r.Line
"latest" | Set-Content "$scr30/.workflow-version"
$r = Get-Doctor
Assert-Contains "141a a version file that names no release fails" $r.Notes "FAIL  engine: .workflow-version must hold one release"
[System.IO.File]::WriteAllText("$scr30/.workflow-version", "v1.2.3`r`n")
Set-Ci "steps:", "  - run: make test", "  # bash tools/workflow/workflow.sh check"
$r = Get-Doctor
Assert-Eq "142 CI that only mentions the check in a comment fails" '1 {"result":"FAIL","failed":["ci"],"warnings":[]}' $r.Line
Set-Ci "steps:", $callsCheck
$r = Get-Doctor
Assert-Eq "143 a healthy repository is OK" '0 {"result":"OK","failed":[],"warnings":[]}' $r.Line
Set-Ci "steps:", "$callsCheck || true"
$r = Get-Doctor
Assert-Contains "144 CI that ignores the result fails" $r.Notes "ci.yml ignores the result"
Set-Ci "steps:", $callsCheck, "    continue-on-error: true"
$r = Get-Doctor
Assert-Eq "145 continue-on-error warns" '0 {"result":"WARN","failed":[],"warnings":["ci"]}' $r.Line
Set-Ci "steps:", "$callsCheck --fast"
$r = Get-Doctor
Assert-Contains "146 CI that only runs the fast check warns" $r.Notes "CI only runs check --fast"
Set-Ci "steps:", $callsCheck
"# edited" | Add-Content "$scr30/tools/workflow/workflow.ps1"
$r = Get-Doctor
Assert-Eq "147 a script that isn't the engine's warns" '0 {"result":"WARN","failed":[],"warnings":["engine"]}' $r.Line
Assert-Contains "147a doctor says which engine ran" $r.Notes "workflow: engine $RepoRoot"
Assert-Contains "147b and that the repository has its own pipeline" $r.Notes "runs the application (this repository's own workflow/pipelines.yml)"
Copy-Item "$ShimDir/workflow.ps1" "$scr30/tools/workflow/workflow.ps1"
Edit-File "$scr30/workflow/pipelines.yml" 'agent: "engine"' 'agent: "Coder"'
Edit-File "$scr30/.tech-decisions.yml" 'smoke: .*' 'smoke: null'
Edit-File "$scr30/.tech-decisions.yml" '^  full: .*' '  full: [build, lint]'
New-Item -ItemType Directory -Path "$scr30/.githooks" -Force | Out-Null
"x" | Set-Content "$scr30/.githooks/pre-commit"
$r = Get-Doctor
Assert-Eq "148 no RUN phase, no smoke, a check without a command, hooks off" '1 {"result":"FAIL","failed":["checks"],"warnings":["pipeline","run","hooks"]}' $r.Line
$fakeBin = Join-Path $env:TEMP "wf-ps-gh-$(Get-Random)"
New-Item -ItemType Directory -Path $fakeBin -Force | Out-Null
@'
$line = "$args"
if ($line.StartsWith("repo view")) { '{"nameWithOwner":"o/r","defaultBranchRef":{"name":"main"}}'; exit 0 }
if ($line.Contains("rules/branches")) {
    if ($env:FAKE_GH -eq "unreadable") { exit 1 }
    if ($env:FAKE_GH -eq "required") { '[{"type":"deletion"},{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"build"}]}}]' }
    elseif ($env:FAKE_GH -eq "result") { '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"CI result"}]}}]' }
    else { '[]' }
    exit 0
}
'{"name":"main","protection":{"enabled":false}}'
exit 0
'@ | Set-Content "$fakeBin/gh.ps1"
$oldPath = $env:PATH
$env:PATH = $fakeBin + [System.IO.Path]::PathSeparator + $env:PATH
try {
    $env:FAKE_GH = "required"
    Assert-Contains "149 --remote names the required checks" (Get-Doctor "--remote").Notes "OK    merge: merging into main requires: build."
    $env:FAKE_GH = "none"
    Assert-Contains "150 no required check fails" (Get-Doctor "--remote").Notes "FAIL  merge: no check is required"
    $env:FAKE_GH = "unreadable"
    Assert-Contains "151 unreadable rules only warn" (Get-Doctor "--remote").Notes "WARN  merge: could not read which checks"
} finally { $env:PATH = $oldPath; $env:FAKE_GH = $null }

# A repository that names the workflow and the job reporting CI, instead of a
# job that calls `workflow check` (issue #85). None of these pr.yml files
# mentions `workflow check`: not having to is the point.
$scr32 = Join-Path $env:TEMP "wf-ps-t32-$(Get-Random)"
New-Scratch $scr32
$script:DocDir = $scr32

# $If replaces the result job's `if:` line, $Needs its `needs:` line, $Extra
# adds a line to the lint job.
function Set-PrYml([string]$If = '    if: ${{ always() }}', [string[]]$Needs = @("    needs: [lint, test]"), [string[]]$Extra = @()) {
    Set-WfFile "pr.yml" (@("name: PR", "jobs:", "  lint:", "    runs-on: ubuntu-latest") + $Extra +
        @("    steps:", "      - run: make lint", "  test:", "    runs-on: ubuntu-latest", "    steps:",
          "      - run: make test", "  ci-result:", "    name: CI result", $If) + $Needs +
        @("    steps:", "      - if: contains(needs.*.result, 'failure')", "        run: exit 1"))
}
# Rewrites the settings and appends the ci: block; -None leaves it out.
function Set-NamedCi([string]$Workflow = ".github/workflows/pr.yml", [string]$Job = "ci-result", [switch]$None) {
    Set-GoodConfig $scr32
    if ($None) { return }
    @("ci:", "  workflow: `"$Workflow`"", "  result_job: $Job") | Add-Content "$scr32/.tech-decisions.yml"
}
Set-PrYml; Set-NamedCi
$r = Get-Doctor
Assert-Eq "152 a named result job is OK with no workflow check anywhere in CI" '0 {"result":"OK","failed":[],"warnings":[]}' $r.Line
Assert-Contains "153 the OK names the job and says what doctor cannot see" $r.Notes "OK    ci: CI result comes from ci-result in pr.yml; make sure its jobs cover checks.full"
Set-NamedCi -Workflow ".github/workflows/absent.yml"
Assert-Contains "154 a workflow that does not exist fails" (Get-Doctor).Notes "ci.workflow names .github/workflows/absent.yml, which does not exist"
Set-NamedCi -Job "gate"
Assert-Contains "155 a result job not in the workflow fails, and names the jobs there" (Get-Doctor).Notes "pr.yml has no job gate; it has: lint, test, ci-result"
Set-NamedCi
Set-PrYml -If "    if: `${{ github.event_name == 'push' }}"
Assert-Contains "156 a result job without if: always() fails" (Get-Doctor).Notes "ci-result in .github/workflows/pr.yml has no 'if: always()'"
Set-PrYml -Needs @("    needs:", "      - test")
Assert-Contains "157 a needs that leaves a job out fails, and names it" (Get-Doctor).Notes "does not need: lint;"
Set-PrYml -Extra @("    continue-on-error: true")
Assert-Eq "158 continue-on-error in the named workflow warns" '0 {"result":"WARN","failed":[],"warnings":["ci"]}' (Get-Doctor).Line
Set-PrYml
Set-NamedCi -Job "null"
Assert-Contains "159 only one of the two settings fails" (Get-Doctor).Notes "set both ci.workflow and ci.result_job"
Set-NamedCi -None
Assert-Contains "160 without the settings doctor still looks for workflow check" (Get-Doctor).Notes "FAIL  ci: CI does not run the workflow's checks"
Set-NamedCi
$env:PATH = $fakeBin + [System.IO.Path]::PathSeparator + $oldPath
try {
    $env:FAKE_GH = "result"
    Assert-Contains "161 --remote accepts the result job under its display name" (Get-Doctor "--remote").Notes "OK    merge: merging into main requires: CI result, which includes the result job ci-result"
    $env:FAKE_GH = "required"
    Assert-Contains "162 --remote fails when the result job is not required" (Get-Doctor "--remote").Notes "FAIL  merge: merging into main requires: build, but not the result job ci-result"
} finally { $env:PATH = $oldPath; $env:FAKE_GH = $null }
$script:DocDir = $scr30

Write-Host ""
Write-Host "Tier 13 - large pipeline files"
$scr31 = Join-Path $env:TEMP "wf-ps-t31-$(Get-Random)"
New-Scratch $scr31
$padding = "    # padding padding padding padding padding padding`n" * 4000
$big = (Get-Content "$scr31/workflow/pipelines.yml" -Raw) -replace "(?m)^  infrastructure:", ($padding + "  infrastructure:")
$big | Set-Content "$scr31/workflow/pipelines.yml"
Invoke-Wf $scr31 @("init", "--task", "big", "--pipeline", "software") | Out-Null
$r = Invoke-Wf $scr31 @("gate", "--phase", "SPEC_REVIEW_GATE", "--verdict", "CLEAR")
Assert-Eq "163 a pipeline longer than a pipe buffer still works" "RED" (Get-JsonField $r.Output "nextPhase")

Write-Host ""
Write-Host "Tier 14 - check --only and the assertion-coverage gate"
$scr32 = Join-Path $env:TEMP "wf-ps-t32-$(Get-Random)"
New-Scratch $scr32
$gate = "spec/assertion-coverage"
function Invoke-Only([string[]]$Extra) {
    $r = Invoke-Wf $scr32 (@("check", "--only") + $Extra)
    $log = "$scr32/.llm/check/spec-assertion-coverage.log"
    $text = if (Test-Path $log) { Get-Content $log -Raw } else { "" }
    $r | Add-Member -NotePropertyName Log -NotePropertyValue "$text" -PassThru
}
function Add-Assertion([string]$Id, [string]$Module, [string]$Extra = "") {
    $fence = '```'
    Add-Content "$scr32/docs/spec/assertions.md" "### ${Id}: x`n`n${fence}yaml`nid: $Id`nmodule: $Module`n$Extra`n$fence`n"
}
function Save-Commit([string]$Message) { git -C $scr32 add -A; git -C $scr32 commit -q -m $Message }
function Get-Result($r) { Get-JsonField $r.Output "result" }

$r = Invoke-Only "build,test"
Assert-Eq "164 --only runs the named checks" "PASS|only|2" "$(Get-Result $r)|$(Get-JsonField $r.Output 'mode')|$(Get-JsonField $r.Output 'steps')"
$r = Invoke-Only "lint"
Assert-Contains "165 --only fails a named check without a command" $r.Output '"failed":["lint"]'
$r = Invoke-Wf $scr32 @("check", "--only", "build", "--fast")
Assert-Contains "166 --only and --fast are refused together" $r.Output "use --only or --fast"
$r = Invoke-Wf $scr32 @("check", "--base", "main")
Assert-Contains "167 --base needs --only" $r.Output "--base only applies to --only"
$r = Invoke-Only "spec/nothing"
Assert-Contains "168 an unknown gate is refused" $r.Output "unknown check or gate spec/nothing"
$r = Invoke-Only $gate
Assert-Eq "169 the gate fails without assertions.md" "FAIL|1" "$(Get-Result $r)|$($r.ExitCode)"

New-Item -ItemType Directory -Path "$scr32/tests", "$scr32/src/auth" -Force | Out-Null
Add-Assertion "ASSERT-0001" "auth"
Add-Assertion "ASSERT-0002" "billing"
"def test_assert_0001_locks(): pass" | Set-Content "$scr32/tests/test_a.py"
"ASSERT-0002 is handled here" | Set-Content "$scr32/src/auth/a.txt"
$r = Invoke-Only $gate
Assert-Eq "170 an assertion named only outside test files fails" "FAIL" (Get-Result $r)
Assert-Contains "171 the log names the assertion" $r.Log "ASSERT-0002 (module: billing): no test names it"
Add-Content "$scr32/tests/test_a.py" "# ASSERT-0002`n// assert_0002"
$r = Invoke-Only $gate
Assert-Eq "172 a comment does not count" "FAIL" (Get-Result $r)
Add-Content "$scr32/tests/test_a.py" "def test_assert_0002_bills(): pass"
$r = Invoke-Only $gate
Assert-Eq "173 the gate passes when tests name every assertion" "PASS|0" "$(Get-Result $r)|$($r.ExitCode)"
Add-Assertion "ASSERT-0003" "auth" "status: deprecated"
$r = Invoke-Only "$gate,build"
Assert-Eq "174 a deprecated assertion is skipped; checks and gates combine" "PASS|2" "$(Get-Result $r)|$(Get-JsonField $r.Output 'steps')"
Add-Content "$scr32/docs/spec/assertions.md" "### ASSERT-0004: prose only`n"
$r = Invoke-Only $gate
Assert-Contains "175 a heading without a yaml block fails" $r.Log "ASSERT-0004: no yaml block"
$kept = @(Get-Content "$scr32/docs/spec/assertions.md" | Where-Object { $_ -notmatch 'ASSERT-0004' })
$kept | Set-Content "$scr32/docs/spec/assertions.md"

Add-Assertion "ASSERT-0005" "auth"
Add-Content "$scr32/.tech-decisions.yml" "gates:`n  required: [$gate]`nmodules:`n  auth: [`"src/auth/**`"]"
Remove-Item "$scr32/src/auth/a.txt"
Save-Commit "spec"
git -C $scr32 switch -q -c feature
$r = Invoke-Only @($gate, "--base", "main")
Assert-Eq "176 a mapped module that did not change is skipped" "PASS" (Get-Result $r)
$r = Invoke-Only $gate
Assert-Contains "177 mapped modules need a base branch" $r.Log "no base branch"
$r = Invoke-Only @($gate, "--base", "nowhere")
Assert-Contains "178 an unknown base fails" $r.Log "fetch-depth: 0"
"x" | Set-Content "$scr32/src/auth/b.txt"
$r = Invoke-Only @($gate, "--base", "main")
Assert-Contains "179 an uncommitted change to a mapped module counts" $r.Log "ASSERT-0005 (module: auth)"
Save-Commit "auth"
git -C $scr32 update-ref refs/remotes/origin/main main
$env:GITHUB_BASE_REF = "main"
$r = Invoke-Only $gate
$env:GITHUB_BASE_REF = $null
Assert-Eq "180 the pull request's base branch is used" "FAIL" (Get-Result $r)
git -C $scr32 symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
$r = Invoke-Only $gate
Assert-Contains "181 origin/HEAD is the fallback base" $r.Log "ASSERT-0005 (module: auth)"
Edit-File "$scr32/.tech-decisions.yml" '^  auth: \["src/auth/\*\*"\]' "  auth:`n    - `"src/other/**`""
$r = Invoke-Only $gate
Assert-Eq "256 a module mapped with a block list is read" "PASS" (Get-Result $r)
Edit-File "$scr32/.tech-decisions.yml" '^    - "src/other/\*\*"$' "    - [`"src/other/**`"]"
$r = Invoke-Only $gate
Assert-Eq "182 a module mapped in a form that can't be read is still checked" "FAIL" (Get-Result $r)
New-Item -ItemType Directory -Path "$scr32/checks" -Force | Out-Null
"assert_0005" | Set-Content "$scr32/checks/a.py"
$r = Invoke-Only $gate
Assert-Eq "183 a folder outside test_paths is not a test" "FAIL" (Get-Result $r)
Edit-File "$scr32/.tech-decisions.yml" '^  fake:$' "  fake:`n    test_paths: [`"checks/`"]"
$r = Invoke-Only $gate
Assert-Eq "184 test_paths adds test files" "PASS" (Get-Result $r)
Remove-Item -Recurse -Force "$scr32/checks"
$r = Invoke-Wf $scr32 @("check")
Assert-Eq "185 a plain check runs no gate" "PASS|2" "$(Get-Result $r)|$(Get-JsonField $r.Output 'steps')"

Write-Host ""
Write-Host "Tier 15 - doctor and required gates"
$script:DocDir = $scr32
$runOnly = "bash tools/workflow/workflow.sh check --only"
function Invoke-GatesCase([string]$Required, [string[]]$Lines) {
    Set-GoodConfig $scr32
    if ($Required) { Add-Content "$scr32/.tech-decisions.yml" "gates:`n  required: $Required" }
    New-Item -ItemType Directory -Path "$scr32/.github/workflows" -Force | Out-Null
    $steps = @($Lines | ForEach-Object { "      - run: $_" })
    (@("jobs:", "  a:", "    steps:") + $steps) | Set-Content "$scr32/.github/workflows/ci.yml"
    Get-Doctor
}
$r = Invoke-GatesCase "" @("bash tools/workflow/workflow.sh check")
Assert-Eq "186 without required gates doctor says nothing about gates" "False" ($r.Notes -match ' gates:')
$r = Invoke-GatesCase "[$gate]" @("bash tools/workflow/workflow.sh check")
Assert-Contains "187 a required gate CI does not run fails" $r.Notes "FAIL  gates: CI does not run $gate"
$r = Invoke-GatesCase "[$gate]" @("bash tools/workflow/workflow.sh check", "$runOnly stubs,$gate --base origin/main")
Assert-Contains "188 a required gate CI runs passes" $r.Notes "OK    gates: CI runs every required gate"
$r = Invoke-GatesCase "[$gate]" @("$runOnly $gate")
Assert-Contains "189 check --only does not count as the full check" $r.Notes "FAIL  ci: CI does not run the workflow's checks"
$r = Invoke-GatesCase "[$gate]" @("$runOnly $gate || true")
Assert-Contains "190 an ignored gate result fails" $r.Notes "ignores the result of $gate"
$r = Invoke-GatesCase "[spec/nothing]" @("$runOnly spec/nothing")
Assert-Contains "191 an unknown required gate fails" $r.Notes "lists spec/nothing, which is not a gate"
$r = Invoke-GatesCase "`n    - $gate" @("$runOnly $gate")
Assert-Contains "192 a block list of required gates is read" $r.Notes "OK    gates: CI runs every required gate"
$r = Invoke-GatesCase "`n    - spec/nothing" @("$runOnly spec/nothing")
Assert-Contains "255 and each of its entries is checked" $r.Notes "lists spec/nothing, which is not a gate"
@("jobs:", "  b:", "    steps:", "      - run: $runOnly $gate") | Set-Content "$scr32/.github/workflows/other.yml"
Set-GoodConfig $scr32
Add-Content "$scr32/.tech-decisions.yml" "gates:`n  required: [$gate]`nci:`n  workflow: .github/workflows/ci.yml`n  result_job: a"
@("jobs:", "  a:", "    if: always()", "    steps:", "      - run: true") | Set-Content "$scr32/.github/workflows/ci.yml"
Assert-Contains "193 with ci.workflow the gate must be in that workflow" (Get-Doctor).Notes "FAIL  gates: CI does not run $gate"

Write-Host ""
Write-Host "Tier 16 - traceability and red-green integrity"
$scr33 = Join-Path $env:TEMP "wf-ps-t33-$(Get-Random)"
New-Scratch $scr33
function Invoke-Gate33([string]$Name, [string[]]$Extra = @()) {
    $r = Invoke-Wf $scr33 (@("check", "--only", $Name) + $Extra)
    $log = "$scr33/.llm/check/$($Name.Replace('/', '-')).log"
    $text = if (Test-Path $log) { Get-Content $log -Raw } else { "" }
    $r | Add-Member -NotePropertyName Log -NotePropertyValue "$text" -PassThru
}
function Save-33([string]$Message) { git -C $scr33 add -A; git -C $scr33 commit -q -m $Message }
$t = "spec/traceability"; $rg = "test/red-green-integrity"
$r = Invoke-Gate33 $t
Assert-Eq "194 traceability fails without assertions.md" "FAIL" (Get-Result $r)
New-Item -ItemType Directory -Path "$scr33/tests", "$scr33/src" -Force | Out-Null
"**Assertion RCA-001: another format**" | Set-Content "$scr33/docs/spec/assertions.md"
$r = Invoke-Gate33 $t
Assert-Contains "194b traceability fails when no assertion can be read" $r.Log "has no assertions"
$fence = '```'
"${fence}yaml`nid: ASSERT-0001`n$fence`n${fence}yaml`nid: ASSERT-0002`nstatus: deprecated`n$fence" | Set-Content "$scr33/docs/spec/assertions.md"
"def test_assert_0001(): assert_200(r)" | Set-Content "$scr33/tests/test_a.py"
$r = Invoke-Gate33 $t
Assert-Eq "195 tests naming real assertions pass; assert_200 is not one" "PASS|0" "$(Get-Result $r)|$($r.ExitCode)"
Add-Content "$scr33/tests/test_a.py" "def test_assert_0002(): pass`ndef test_assert_0009(): pass"
$r = Invoke-Gate33 $t
Assert-Contains "196 a deprecated assertion in a test fails" $r.Log "ASSERT-0002: named by a test, but deprecated"
Assert-Contains "197 an unknown assertion in a test fails" $r.Log "ASSERT-0009: named by a test, but not in"

"x = 1" | Set-Content "$scr33/src/a.py"
Save-33 "chore: base"
git -C $scr33 switch -q -c feature
$r = Invoke-Gate33 $rg
Assert-Contains "198 red-green needs a base" $r.Log "no base branch"
"def test_b(): pass" | Set-Content "$scr33/tests/test_b.py"
Save-33 "test: red"
"x = 2" | Set-Content "$scr33/src/a.py"
"def test_c(): pass" | Set-Content "$scr33/tests/test_c.py"
Save-33 "feat: green, with a new test"
$r = Invoke-Gate33 $rg @("--base", "main")
Assert-Eq "199 code and new tests after a test commit pass" "PASS|0" "$(Get-Result $r)|$($r.ExitCode)"
Add-Content "$scr33/tests/test_b.py" "# looser"
Save-33 "test(mutation): kill a mutant"
$r = Invoke-Gate33 $rg @("--base", "main")
Assert-Eq "200 a test(scope): commit may change a test" "PASS" (Get-Result $r)
Add-Content "$scr33/tests/test_b.py" "# weaker"
Save-33 "feat: make it pass"
$r = Invoke-Gate33 $rg @("--base", "main")
Assert-Eq "201 another commit changing a test fails" "FAIL|1" "$(Get-Result $r)|$($r.ExitCode)"
Assert-Contains "202 the log names the commit and the test" $r.Log '"feat: make it pass" changes the test tests/test_b.py'
git -C $scr33 reset -q --hard "HEAD~1"
git -C $scr33 rm -q tests/test_a.py
git -C $scr33 commit -q -m "refactor: tidy"
$r = Invoke-Gate33 $rg @("--base", "main")
Assert-Contains "203 deleting a test fails" $r.Log "changes the test tests/test_a.py"
git -C $scr33 reset -q --hard "HEAD~1"
git -C $scr33 mv tests/test_b.py src/b.py
git -C $scr33 commit -q -m "fix: move"
$r = Invoke-Gate33 $rg @("--base", "main")
Assert-Contains "204 moving a test away fails" $r.Log "changes the test tests/test_b.py"
git -C $scr33 reset -q --hard "HEAD~1"
$r = Invoke-Gate33 $rg @("--base", "main")
Assert-Eq "205 the branch passes again without those commits" "PASS" (Get-Result $r)

Write-Host ""
Write-Host "Tier 17 - coverage ratchet and mutation"
$scr34 = Join-Path $env:TEMP "wf-ps-t34-$(Get-Random)"
New-Scratch $scr34
function Invoke-Gate34([string]$Name, [string[]]$Extra = @()) {
    $r = Invoke-Wf $scr34 (@("check", "--only", $Name) + $Extra)
    $log = "$scr34/.llm/check/$($Name.Replace('/', '-')).log"
    $text = if (Test-Path $log) { Get-Content $log -Raw } else { "" }
    $r | Add-Member -NotePropertyName Log -NotePropertyValue "$text" -PassThru
}
$c = "quality/coverage-ratchet"; $mu = "quality/mutation"
function Set-Cov([string]$File, [string]$Rate) {
    "<?xml version=`"1.0`"?>`n<coverage`n  line-rate=`"$Rate`" version=`"1`">`n<packages/></coverage>" | Set-Content "$scr34/$File"
}
New-Item -ItemType Directory -Path "$scr34/out", "$scr34/src/safety" -Force | Out-Null
"out/" | Set-Content "$scr34/.gitignore"
$r = Invoke-Gate34 $c
Assert-Contains "206 coverage without settings fails" $r.Log "set gates.coverage.report"
Add-Content "$scr34/.tech-decisions.yml" "gates:`n  coverage:`n    report: out/head.xml`n    base_report: out/base.xml"
Set-Cov "out/head.xml" "0.80"
$r = Invoke-Gate34 $c
Assert-Contains "207 a missing base report fails" $r.Log "out/base.xml does not exist"
Set-Cov "out/base.xml" "0.80"
$r = Invoke-Gate34 $c
Assert-Eq "208 equal coverage passes" "PASS|0" "$(Get-Result $r)|$($r.ExitCode)"
Set-Cov "out/head.xml" "0.7999"
$r = Invoke-Gate34 $c
Assert-Contains "209 lower coverage fails" $r.Log "coverage went down"
"<nothing/>" | Set-Content "$scr34/out/head.xml"
$r = Invoke-Gate34 $c
Assert-Contains "210 an unreadable report fails" $r.Log "no line-rate found"
Set-Cov "out/head.xml" "0.9"
git -C $scr34 add -f out/head.xml
git -C $scr34 commit -q -m report
$r = Invoke-Gate34 $c
Assert-Contains "211 a committed report fails" $r.Log "is committed"
git -C $scr34 rm -q --cached out/head.xml
git -C $scr34 commit -q -m unreport

function Set-MutationConfig([string]$Engine) {
    Set-GoodConfig $scr34
    Edit-File "$scr34/.tech-decisions.yml" '^  fake:$' "  fake:`n    mutation_engine: `"$Engine`""
    Add-Content "$scr34/.tech-decisions.yml" "gates:`n  mutation:`n    report: out/mutation.json`nmutation_targets:`n  ${Engine}:`n    safety_critical: 90`n    domain_logic: 50`ncriticality:`n  safety_critical: [`"src/safety/**`"]`n  domain_logic: []"
}
function Set-CargoReport([string[]]$Items) {
    $list = @('{"scenario":"Baseline","summary":"Success"}')
    foreach ($item in $Items) {
        $file, $summary = $item -split ' '
        $list += "{`"scenario`":{`"Mutant`":{`"file`":`"$file`"}},`"summary`":`"$summary`"}"
    }
    "{`"outcomes`":[$($list -join ',')]}" | Set-Content "$scr34/out/mutation.json"
}
Set-MutationConfig "cargo-mutants"
git -C $scr34 add -A
git -C $scr34 commit -q -m config
git -C $scr34 switch -q -c feature
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Eq "212 no changed source file passes without a report" "PASS" (Get-Result $r)
"fn a() {}" | Set-Content "$scr34/src/a.rs"
"fn s() {}" | Set-Content "$scr34/src/safety/s.rs"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "213 changed source without a report fails" $r.Log "out/mutation.json does not exist"
Set-CargoReport "src/a.rs CaughtMutant", "src/a.rs MissedMutant", "src/a.rs Unviable", "src/safety/s.rs Timeout"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Eq "214 scores on target pass" "PASS|0" "$(Get-Result $r)|$($r.ExitCode)"
Assert-Contains "215 the log has a score per class" $r.Log "domain_logic: 1 of 2 mutants detected, target 50%"
Set-CargoReport "src/a.rs CaughtMutant", "src/safety/s.rs CaughtMutant", "src/safety/s.rs MissedMutant"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "216 a class below its target fails" $r.Log "safety_critical is below its target"
Edit-File "$scr34/.tech-decisions.yml" '^  safety_critical: \["src/safety/\*\*"\]$' "  safety_critical: [`n    `"src/safety/**`"`n]"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "253 criticality as brackets over several lines" $r.Log "safety_critical is below its target"
Set-MutationConfig "cargo-mutants"
Edit-File "$scr34/.tech-decisions.yml" '^  safety_critical: \["src/safety/\*\*"\]$' "  safety_critical:`n    - `"src/safety/**`""
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "254 criticality as a block list" $r.Log "safety_critical is below its target"
Set-CargoReport "src/other.rs CaughtMutant"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "217 a report without the changed files fails" $r.Log "no mutant in any changed source file"
Set-CargoReport "src/a.rs Failure"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Eq "218 an unknown mutant result fails" "FAIL" (Get-Result $r)
'{"outcomes":[{"scenario":"Baseline","summary":"Failure"}]}' | Set-Content "$scr34/out/mutation.json"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "218b a failed unmutated run is named" $r.Log "unmutated test run failed"
'{"modules":[]}' | Set-Content "$scr34/out/mutation.json"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "219 a report of another shape fails" $r.Log "can't be read as a cargo-mutants or Stryker report"

Set-MutationConfig "stryker-js"
'{"files":{"src/a.js":{"mutants":[{"status":"Killed"},{"status":"NoCoverage"},{"status":"Ignored"}]}}}' | Set-Content "$scr34/out/mutation.json"
"x" | Set-Content "$scr34/src/a.js"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Eq "220 a Stryker report on target passes" "PASS" (Get-Result $r)
$projectRoot = "$(git -C $scr34 rev-parse --show-toplevel)"
"{`"projectRoot`":`"$projectRoot`",`"files`":{`"src/a.js`":{`"mutants`":[{`"status`":`"Survived`"}]}}}" | Set-Content "$scr34/out/mutation.json"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "221 a surviving mutant under projectRoot counts" $r.Log "domain_logic is below its target"
Set-MutationConfig "mystery"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "222 an unknown engine fails" $r.Log "mutation_engine must be"

# Two stacks: Rust at the root and TypeScript in web/.
Set-MutationConfig "cargo-mutants"
Edit-File "$scr34/.tech-decisions.yml" '^    - if_exists: "\*\.nomatch\|nomatch\.txt"$' "    - if_exists: `"rs.manifest`"`n      toolchain: fake`n    - if_exists: `"js.manifest`"`n      toolchain: web`n    - if_exists: `"*.nomatch|nomatch.txt`""
Edit-File "$scr34/.tech-decisions.yml" '^  fake:$' "  web:`n    mutation_engine: `"stryker-js`"`n  fake:"
Edit-File "$scr34/.tech-decisions.yml" '^    report: out/mutation\.json$' "    report: [out/mutation.json, out/web.json]"
Edit-File "$scr34/.tech-decisions.yml" '^mutation_targets:$' "mutation_targets:`n  stryker-js:`n    domain_logic: 50"
New-Item -ItemType Directory -Path "$scr34/web" -Force | Out-Null
"" | Set-Content "$scr34/rs.manifest"
"" | Set-Content "$scr34/web/js.manifest"
Remove-Item "$scr34/src/a.js"
"x" | Set-Content "$scr34/web/b.ts"
Set-CargoReport "src/a.rs CaughtMutant", "src/safety/s.rs CaughtMutant"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "222b a changed second language needs its own report" $r.Log "the stryker-js report has no mutant in any changed source file"
'{"files":{"web/b.ts":{"mutants":[{"status":"Survived"}]}}}' | Set-Content "$scr34/out/web.json"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Contains "222c the second language is scored" $r.Log "domain_logic: 0 of 1 mutants detected, target 50% (stryker-js)"
'{"files":{"web/b.ts":{"mutants":[{"status":"Killed"}]}}}' | Set-Content "$scr34/out/web.json"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Eq "222d both languages on target pass" "PASS|0" "$(Get-Result $r)|$($r.ExitCode)"
Remove-Item "$scr34/web/b.ts", "$scr34/out/web.json"
$r = Invoke-Gate34 $mu @("--base", "main")
Assert-Eq "222e an unchanged language needs no report" "PASS" (Get-Result $r)

Write-Host ""
Write-Host "Tier 18 - security findings"
$scr35 = Join-Path $env:TEMP "wf-ps-t35-$(Get-Random)"
New-Scratch $scr35
function Invoke-Sec {
    $r = Invoke-Wf $scr35 @("check", "--only", "security/findings")
    $log = "$scr35/.llm/check/security-findings.log"
    $text = if (Test-Path $log) { Get-Content $log -Raw } else { "" }
    $r | Add-Member -NotePropertyName Log -NotePropertyValue "$text" -PassThru
}
function Set-Sarif([string]$Results, [string]$Score = "9.8", [string]$Extra = "") {
    "{`"version`":`"2.1.0`",`"runs`":[{$Extra`"tool`":{`"driver`":{`"name`":`"x`",`"rules`":[{`"id`":`"R1`",`"properties`":{`"security-severity`":`"$Score`"}},{`"id`":`"R2`"}]}},`"results`":[$Results]}]}" |
        Set-Content "$scr35/out/scan.sarif"
}
New-Item -ItemType Directory -Path "$scr35/out" -Force | Out-Null
$r = Invoke-Sec
Assert-Contains "223 security without settings fails" $r.Log "set gates.security.reports"
Add-Content "$scr35/.tech-decisions.yml" "gates:`n  security:`n    reports: [out/scan.sarif]"
$r = Invoke-Sec
Assert-Contains "224 a missing scan report fails" $r.Log "out/scan.sarif does not exist"
Set-Sarif ""
$r = Invoke-Sec
Assert-Eq "225 a scan without findings passes" "PASS|0" "$(Get-Result $r)|$($r.ExitCode)"
Set-Sarif '{"ruleId":"R1","locations":[{"physicalLocation":{"artifactLocation":{"uri":"src/a.c"},"region":{"startLine":3}}}]}'
$r = Invoke-Sec
Assert-Eq "226 a critical finding fails" "FAIL|1" "$(Get-Result $r)|$($r.ExitCode)"
Assert-Contains "227 the log says where" $r.Log "R1 (9.8) at src/a.c:3"
Set-Sarif '{"ruleId":"R1","level":"error"}' "6.9"
$r = Invoke-Sec
Assert-Eq "228 a medium finding passes, whatever its level" "PASS" (Get-Result $r)
Set-Sarif '{"ruleIndex":0}' "7.0"
$r = Invoke-Sec
Assert-Eq "229 a high finding named by rule index fails" "FAIL" (Get-Result $r)
Set-Sarif '{"ruleId":"R2","level":"error"}'
$r = Invoke-Sec
Assert-Eq "230 an unscored error fails" "FAIL" (Get-Result $r)
Set-Sarif '{"ruleId":"R2"}'
$r = Invoke-Sec
Assert-Eq "231 an unscored warning passes" "PASS" (Get-Result $r)
Set-Sarif '{"ruleId":"R1","suppressions":[{"kind":"external","status":"accepted"}]}'
$r = Invoke-Sec
Assert-Eq "232 an accepted suppression resolves a finding" "PASS" (Get-Result $r)
Set-Sarif '{"ruleId":"R1","suppressions":[{"kind":"external","status":"underReview"}]}'
$r = Invoke-Sec
Assert-Eq "233 a suppression under review does not" "FAIL" (Get-Result $r)
Set-Sarif "" "9.8" '"invocations":[{"executionSuccessful":false}],'
$r = Invoke-Sec
Assert-Contains "234 a scan that did not finish fails" $r.Log "can't be read as a SARIF report"
'{}' | Set-Content "$scr35/out/scan.sarif"
$r = Invoke-Sec
Assert-Eq "235 a file that is not SARIF fails" "FAIL" (Get-Result $r)
Set-Sarif ""
git -C $scr35 add -f out/scan.sarif
git -C $scr35 commit -q -m scan
$r = Invoke-Sec
Assert-Contains "236 a committed scan report fails" $r.Log "is committed"

Write-Host ""
Write-Host "Tier 17 - what comes with the engine"

$scr36 = Join-Path $env:TEMP "wf-ps-t36-$(Get-Random)"
New-Scratch $scr36
Remove-Item -Recurse "$scr36/workflow"
$r = Invoke-Wf $scr36 @("init", "--task", "t1", "--pipeline", "software")
Assert-Eq "237 without a pipeline file the engine's own is used" "SPEC_REVIEW_GATE" (Get-JsonField $r.Output "phase")
$r = Invoke-Wf $scr36 @("doc", "checklists")
Assert-Eq "238 doc prints a document" ((Get-Content "$RepoRoot/tools/workflow/checklists.md" -Encoding UTF8) -join "`n") $r.Output
$r = Invoke-Wf $scr36 @("doc", "../workflow")
Assert-Contains "239 and nothing else" "$($r.ExitCode) $($r.Output)" '1 {"error":"doc: usage: workflow.ps1 doc'
"### ASSERT-0001: a", "", "**Module:** m", "**Given** g", "**When** w", "**Then** t" | Set-Content "$scr36/docs/spec/assertions.md"
Invoke-Wf $scr36 @("migrate-assertions") | Out-Null
Assert-Contains "240 migrate-assertions converts the repository's file" (Get-Content "$scr36/docs/spec/assertions.md" -Raw) "id: ASSERT-0001"
Push-Location $scr36
& (Get-Process -Id $PID).Path -NoProfile -File tools/workflow/workflow.ps1 migrate-assertions nosuch.md 2>&1 | Out-Null
$code = $LASTEXITCODE
Pop-Location
Assert-Eq "241 and passes on a failure" "1" $code

Write-Host ""
Write-Host "=== Results: $($script:PassCount) passed, $($script:FailCount) failed ==="
if ($script:FailCount -gt 0) {
    Write-Host "Failed scenarios:"
    foreach ($n in $script:FailedNames) { Write-Host "  - $n" }
    exit 1
}
exit 0
