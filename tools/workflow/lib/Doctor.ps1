# `workflow doctor`: reports what is missing or wrong in this repository's
# workflow setup. Reads only. Mirrors doctor.sh. Dot-sourced by workflow.ps1.

$script:DoctorFailed = @()
$script:DoctorWarned = @()

function Add-DoctorResult {
    param([string]$Level, [string]$Check, [string]$Message)
    Write-Note ("{0,-4}  {1}: {2}" -f $Level, $Check, $Message)
    if ($Level -eq "FAIL" -and $script:DoctorFailed -notcontains $Check) { $script:DoctorFailed += $Check }
    if ($Level -eq "WARN" -and $script:DoctorWarned -notcontains $Check) { $script:DoctorWarned += $Check }
}

# .workflow-version names the engine, and three small scripts in the repository
# start it. They must be the ones this engine came with. Git does the hashing,
# so line endings don't matter.
function Test-DoctorEngine {
    param([string]$Root)
    $file = Join-Path $Root ".workflow-version"
    if (-not (Test-Path $file)) { Add-DoctorResult FAIL engine ".workflow-version is missing; run bootstrap-ai-repo update"; return }
    $version = [System.IO.File]::ReadAllText($file).TrimEnd()
    if ($version -cnotmatch '^(v[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]{40})$') {
        Add-DoctorResult FAIL engine ".workflow-version must hold one release, such as v1.2.3, or one full commit id"
        return
    }
    $old = @()
    foreach ($name in @("workflow.sh", "workflow.ps1", "hook.sh")) {
        $path = "tools/workflow/$name"
        if (-not (Test-Path (Join-Path $Root $path) -PathType Leaf)) {
            Add-DoctorResult FAIL engine "$path is missing; run bootstrap-ai-repo update"
            return
        }
        $shipped = Join-Path $EngineRoot "tools/ai-bootstrap/templates/shim/$name"
        if ((git -C $Root hash-object -- $path) -cne (git -C $Root hash-object "--path=$path" $shipped)) { $old += $path }
    }
    if ($old.Count -gt 0) { Add-DoctorResult WARN engine "$($old -join ', ') differs from the version that belongs to this engine; run bootstrap-ai-repo update" }
    else { Add-DoctorResult OK engine "this repository uses $version" }
}

function Test-DoctorPipeline {
    param([string]$Root)
    $own = if (Test-Path (Join-Path $Root "workflow/pipelines.yml")) { " (this repository's own workflow/pipelines.yml)" } else { "" }
    $software = (Get-PipelinesData -Root $Root).pipelines.software
    $run = @($software.phases | Where-Object { $_.id -ceq "RUN" -and $_.agent -ceq "engine" })
    if ($run.Count -eq 0) { Add-DoctorResult WARN pipeline "the software pipeline has no RUN phase, so nothing proves the application starts$own" }
    else { Add-DoctorResult OK pipeline "the software pipeline runs the application$own" }
}

function Test-DoctorChecks {
    param([string]$Root)
    $file = Join-Path $Root ".tech-decisions.yml"
    if (-not (Test-Path $file)) { Add-DoctorResult FAIL checks ".tech-decisions.yml is missing; run bootstrap-ai-repo init"; return }
    $toolchains = @(Get-RepoStacks -Root $Root -Path $file | ForEach-Object { $_.Toolchain } | Select-Object -Unique)
    $bad = $false
    foreach ($mode in @("fast", "full")) {
        $raw = Get-TechRaw -Path $file -Block "checks" -Key $mode
        if ($null -eq $raw) { $raw = if ($mode -eq "fast") { $DefaultFastChecks } else { $DefaultFullChecks } }
        $names = @(Split-InlineList $raw | Select-Object -Unique)
        if ($names.Count -eq 0) { Add-DoctorResult FAIL checks "checks.$mode is empty"; $bad = $true }
        foreach ($name in $names) {
            if ($name -ceq "stubs") { continue }
            if ($toolchains.Count -eq 0) {
                Add-DoctorResult FAIL checks "no toolchain found; set toolchains.detect or toolchains.default in .tech-decisions.yml"
                return
            }
            foreach ($toolchain in $toolchains) {
                if (-not (Get-TechValue -Path $file -Block "toolchains" -Key $name -Sub $toolchain)) {
                    Add-DoctorResult FAIL checks "checks.$mode lists $name, but toolchains.$toolchain.$name has no command"; $bad = $true
                }
            }
        }
    }
    if (-not $bad) { Add-DoctorResult OK checks "every check has a command (toolchain: $($toolchains -join ','))" }
}

function Test-DoctorRun {
    param([string]$Root)
    $file = Join-Path $Root ".tech-decisions.yml"
    $smoke = Get-TechValue -Path $file -Block "run" -Key "smoke"
    $reason = Get-TechValue -Path $file -Block "run" -Key "not_runnable"
    if ($smoke) { Add-DoctorResult OK run "the RUN phase runs: $smoke" }
    elseif ($reason) { Add-DoctorResult OK run "nothing to run: $reason" }
    else { Add-DoctorResult WARN run "set run.smoke in .tech-decisions.yml to a command that starts and exercises the application, or run.not_runnable to the reason there is none" }
}

# The CI files a repository may have, from the root.
function Get-CiFiles {
    param([string]$Root)
    $specs = @(
        ".github/workflows/*.yml", ".github/workflows/*.yaml", ".gitea/workflows/*", ".forgejo/workflows/*",
        ".gitlab-ci.yml", "azure-pipelines*.yml", ".azure-pipelines/*", ".circleci/config.yml",
        "bitbucket-pipelines.yml", ".buildkite/*", ".woodpecker*", "Jenkinsfile") | ForEach-Object { ":(top)$_" }  # so PowerShell doesn't expand them
    git -C $Root -c core.quotePath=false ls-files -co --exclude-standard -- @specs | Where-Object { Test-Path (Join-Path $Root $_) -PathType Leaf }
}

# Without ci.workflow and ci.result_job: CI should call `workflow check`, so
# that a local pass and a CI pass mean the same thing. Only looks at the CI
# files themselves, not at scripts they call.
function Test-DoctorCiSearch {
    param([string]$Root)
    $paths = @(Get-CiFiles $Root)
    $calls = $false; $full = $false
    foreach ($path in $paths) {
        $lines = @(Get-Content (Join-Path $Root $path) | Where-Object { $_ -notmatch '^\s*(#|//)' })
        $hits = @($lines | Where-Object { $_ -cmatch "workflow\.(sh|ps1)[`"']?\s+check([^A-Za-z_-]|$)" -and $_ -cnotmatch '--only' })
        if ($hits.Count -eq 0) { continue }
        $calls = $true
        if (@($hits | Where-Object { $_ -notmatch '--fast' }).Count -gt 0) { $full = $true }
        if (@($hits | Where-Object { $_ -match '\|\|\s*(true|:|echo|exit 0)' }).Count -gt 0) {
            Add-DoctorResult FAIL ci "$path ignores the result of workflow check"
        }
        if (@($lines | Where-Object { $_ -cmatch "(continue-on-error|continueOnError|allow_failure):\s*[`"']?(true|[$])" }).Count -gt 0) {
            Add-DoctorResult WARN ci "$path lets a step or job fail without failing the build; make sure it is not the one that runs workflow check"
        }
    }
    if ($paths.Count -eq 0) { Add-DoctorResult FAIL ci "no CI configuration found; it should run: bash tools/workflow/workflow.sh check" }
    elseif (-not $calls) { Add-DoctorResult FAIL ci "CI does not run the workflow's checks; add this step: bash tools/workflow/workflow.sh check" }
    elseif (-not $full) { Add-DoctorResult WARN ci "CI only runs check --fast; run the full check before merging" }
    else { Add-DoctorResult OK ci "CI runs workflow check" }
}

# ---- named CI workflow -----------------------------------------------------
#
# When .tech-decisions.yml sets ci.workflow and ci.result_job, doctor reads
# that one workflow instead of searching every CI file for `workflow check`.
# doctor.sh reads the same file with awk, over the one shape GitHub Actions
# allows for `jobs:`; both agree on that subset.

# The `jobs:` map of a workflow file, in the order it is written.
function Get-CiJobs {
    param([string]$Path)
    $data = ConvertFrom-Yaml (Get-Content $Path -Raw) -Ordered
    if ($data -is [System.Collections.IDictionary] -and $data.Contains("jobs") -and
        $data["jobs"] -is [System.Collections.IDictionary]) { return $data["jobs"] }
    return [ordered]@{}
}

# The check names a result job can appear under: its id, and its `name:` when
# it sets one. A matrix job's name is not resolved -- a result job has no matrix.
function Get-CiResultContexts {
    param([string]$Root, [string]$Job, [string]$Workflow)
    $names = @($Job)
    if (-not $Workflow -or -not (Test-Path (Join-Path $Root $Workflow) -PathType Leaf)) { return $names }
    try { $jobs = Get-CiJobs (Join-Path $Root $Workflow) } catch { return $names }
    if ($jobs.Contains($Job) -and $jobs[$Job] -is [System.Collections.IDictionary]) {
        $name = "$($jobs[$Job]['name'])"
        if ($name -and $name -cne $Job) { $names += $name }
    }
    return $names
}

# The repository says which workflow decides CI and which job reports it, so
# doctor checks that job is wired up instead of grepping for `workflow check`.
# It cannot tell whether the jobs it needs cover checks.full; the OK says so.
function Test-DoctorCiNamed {
    param([string]$Root, [string]$Workflow, [string]$Job)
    if (-not $Workflow -or -not $Job) {
        Add-DoctorResult FAIL ci "set both ci.workflow and ci.result_job in .tech-decisions.yml, or neither"; return
    }
    $path = Join-Path $Root $Workflow
    if (-not (Test-Path $path -PathType Leaf)) {
        Add-DoctorResult FAIL ci "ci.workflow names $Workflow, which does not exist"; return
    }
    try { $jobs = Get-CiJobs $path }
    catch { Add-DoctorResult FAIL ci "$Workflow cannot be read as YAML: $($_.Exception.Message)"; return }
    $ids = @($jobs.Keys | ForEach-Object { "$_" })
    if ($ids -cnotcontains $Job) {
        Add-DoctorResult FAIL ci "$Workflow has no job $Job; it has: $($ids -join ', ')"; return
    }
    $result = $jobs[$Job]
    if ($result -isnot [System.Collections.IDictionary]) { $result = [ordered]@{} }
    $bad = $false
    if ("$($result['if'])" -notmatch 'always\(\)|!\s*cancelled\(\)') {
        Add-DoctorResult FAIL ci "$Job in $Workflow has no 'if: always()', so it is skipped when another job fails"
        $bad = $true
    }
    $needs = @($result["needs"] | Where-Object { $null -ne $_ } | ForEach-Object { "$_" })
    $missing = @($ids | Where-Object { $_ -cne $Job -and $needs -cnotcontains $_ })
    if ($missing.Count -gt 0) {
        Add-DoctorResult FAIL ci "$Job in $Workflow does not need: $($missing -join ', '); a failure there never reaches it"
        $bad = $true
    }
    $lines = @(Get-Content $path | Where-Object { $_ -notmatch '^\s*(#|//)' })
    if (@($lines | Where-Object { $_ -cmatch "(continue-on-error|continueOnError|allow_failure):\s*[`"']?(true|[$])" }).Count -gt 0) {
        Add-DoctorResult WARN ci "$Workflow lets a step or job fail without failing the build; make sure it is not one $Job depends on"
    }
    if (-not $bad) {
        Add-DoctorResult OK ci "CI result comes from $Job in $(Split-Path $Workflow -Leaf); make sure its jobs cover checks.full"
    }
}

function Test-DoctorCi {
    param([string]$Root)
    $file = Join-Path $Root ".tech-decisions.yml"
    $wf = Get-TechValue -Path $file -Block "ci" -Key "workflow"
    $job = Get-TechValue -Path $file -Block "ci" -Key "result_job"
    if ($wf -or $job) { Test-DoctorCiNamed -Root $Root -Workflow $wf -Job $job }
    else { Test-DoctorCiSearch -Root $Root }
}

# Each gate in gates.required must be run by CI, in ci.workflow when that is
# set. Only a `check --only` written on one line is seen. No list, no check.
function Test-DoctorGates {
    param([string]$Root)
    $file = Join-Path $Root ".tech-decisions.yml"
    $raw = Get-TechRaw -Path $file -Block "gates" -Key "required"
    if ($null -eq $raw) { return }
    if (-not $raw -or ($raw.StartsWith("[") -and -not $raw.Contains("]"))) {
        Add-DoctorResult FAIL gates "write gates.required as a list on one line, e.g. [spec/assertion-coverage]"; return
    }
    $names = @(Split-InlineList $raw)
    if ($names.Count -eq 0) { return }
    $wf = Get-TechValue -Path $file -Block "ci" -Key "workflow"
    $files = if ($wf) { @($wf) } else { @(Get-CiFiles $Root) }
    $bad = $false
    foreach ($gate in $names) {
        if ($GateNames -cnotcontains $gate) {
            Add-DoctorResult FAIL gates "gates.required lists $gate, which is not a gate; known: $($GateNames -join ', ')"
            $bad = $true; continue
        }
        $pattern = "workflow\.(sh|ps1)[`"']?\s+check\s(.*\s)?--only\s+[`"']?([A-Za-z0-9/_-]+,)*$([regex]::Escape($gate))([,`"' ;&|]|$)"
        $found = $false
        foreach ($path in $files) {
            $full = Join-Path $Root $path
            if (-not (Test-Path $full -PathType Leaf)) { continue }
            $lines = @(Get-Content $full | Where-Object { $_ -notmatch '^\s*(#|//)' })
            $hits = @($lines | Where-Object { $_ -cmatch $pattern })
            if ($hits.Count -eq 0) { continue }
            $found = $true
            if (@($hits | Where-Object { $_ -match '\|\|\s*(true|:|echo|exit 0)' }).Count -gt 0) {
                Add-DoctorResult FAIL gates "$path ignores the result of $gate"; $bad = $true
            }
            if (@($lines | Where-Object { $_ -cmatch "(continue-on-error|continueOnError|allow_failure):\s*[`"']?(true|[$])" }).Count -gt 0) {
                Add-DoctorResult WARN gates "$path lets a step or job fail without failing the build; make sure it is not the one that runs $gate"
            }
        }
        if (-not $found) {
            Add-DoctorResult FAIL gates "CI does not run $gate; add this step: bash tools/workflow/workflow.sh check --only $gate"
            $bad = $true
        }
    }
    if (-not $bad) { Add-DoctorResult OK gates "CI runs every required gate" }
}

function Test-DoctorHooks {
    param([string]$Root)
    $current = git -C $Root config --get core.hooksPath
    if ((Test-Path (Join-Path $Root ".githooks/pre-commit")) -and $current -cne ".githooks") {
        Add-DoctorResult WARN hooks "the hooks in .githooks are off in this clone; run: git config core.hooksPath .githooks"
    } else { Add-DoctorResult OK hooks "nothing to do" }
}

# Only with --remote: asks GitHub, as the signed-in gh user, which checks a
# merge requires. Rulesets and classic branch protection are separate APIs.
function Test-DoctorMerge {
    param([string]$Root)
    if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { Add-DoctorResult WARN merge "needs the GitHub CLI (gh)"; return }
    # Windows PowerShell turns a native command's stderr into an error record.
    $ErrorActionPreference = "Continue"
    # The JSON is parsed here: Windows PowerShell mangles quotes inside a --jq argument.
    Push-Location $Root
    try { $info = gh repo view --json "nameWithOwner,defaultBranchRef" 2>$null } finally { Pop-Location }
    if ($LASTEXITCODE -ne 0 -or -not $info) { Add-DoctorResult WARN merge "could not read the repository from GitHub"; return }
    $info = ($info -join "`n") | ConvertFrom-Json
    $repo = $info.nameWithOwner; $branch = $info.defaultBranchRef.name
    $names = @(); $unread = $false
    $rules = gh api "repos/$repo/rules/branches/$branch" 2>$null
    if ($LASTEXITCODE -ne 0) { $unread = $true }
    else {
        $parsed = ($rules -join "`n") | ConvertFrom-Json
        foreach ($rule in $parsed) {
            if ($rule.type -eq "required_status_checks") { $names += @($rule.parameters.required_status_checks | ForEach-Object { $_.context }) }
        }
    }
    $classic = gh api "repos/$repo/branches/$branch" 2>$null
    if ($LASTEXITCODE -ne 0) { $unread = $true }
    else { $names += @((($classic -join "`n") | ConvertFrom-Json).protection.required_status_checks.contexts | Where-Object { $_ }) }
    $file = Join-Path $Root ".tech-decisions.yml"
    $job = Get-TechValue -Path $file -Block "ci" -Key "result_job"
    $wf = Get-TechValue -Path $file -Block "ci" -Key "workflow"
    $required = @($names | ForEach-Object { "$_".Trim() })
    if ($names.Count -eq 0) {
        if ($unread) { Add-DoctorResult WARN merge "could not read which checks $branch requires" }
        else { Add-DoctorResult FAIL merge "no check is required to merge into $branch, so a failing check does not stop a merge" }
    } elseif (-not $job) {
        Add-DoctorResult OK merge "merging into $branch requires: $($required -join ', '). Make sure one of them runs workflow check"
    } elseif (@(Get-CiResultContexts -Root $Root -Job $job -Workflow $wf | Where-Object { $required -ccontains $_ }).Count -gt 0) {
        Add-DoctorResult OK merge "merging into $branch requires: $($required -join ', '), which includes the result job $job"
    } else {
        Add-DoctorResult FAIL merge "merging into $branch requires: $($required -join ', '), but not the result job $job, so a failing check does not stop a merge"
    }
}

function Invoke-Doctor {
    param([string[]]$ArgList)
    $remote = $false
    foreach ($a in @($ArgList | Where-Object { $_ })) {
        if ($a -eq "--remote") { $remote = $true } else { Fail "doctor: unknown argument $a" }
    }
    $root = Get-RepoRoot
    Test-DoctorEngine $root
    Test-DoctorPipeline $root
    Test-DoctorChecks $root
    Test-DoctorRun $root
    Test-DoctorCi $root
    Test-DoctorGates $root
    Test-DoctorHooks $root
    if ($remote) { Test-DoctorMerge $root }
    $result = if ($script:DoctorFailed.Count -gt 0) { "FAIL" } elseif ($script:DoctorWarned.Count -gt 0) { "WARN" } else { "OK" }
    [PSCustomObject]@{ result = $result; failed = @($script:DoctorFailed); warnings = @($script:DoctorWarned) } | ConvertTo-Json -Compress
    if ($result -eq "FAIL") { exit 1 }
}
