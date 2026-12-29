# Gates for CI, run by `workflow check --only <name>`. A gate reads committed
# files and git history, never an agent's report, and fails when its input is
# missing. Mirrors gates.sh. Dot-sourced by workflow.ps1 after Run.ps1.

$GateNames = @("spec/assertion-coverage", "spec/traceability", "test/red-green-integrity")

# Returns the merge base with --base, or with the branch the pull request targets.
# Writes why it can't to the log and returns "".
function Get-GateBase {
    param([string]$Ref, [string]$Log)
    # Windows PowerShell turns a native command's stderr into an error record.
    $ErrorActionPreference = "Continue"
    if (-not $Ref -and $env:GITHUB_BASE_REF) { $Ref = "origin/$env:GITHUB_BASE_REF" }
    if (-not $Ref) { $Ref = "$(git -C $script:StepRoot symbolic-ref -q --short refs/remotes/origin/HEAD)" }
    if (-not $Ref) { Add-Content $Log "no base branch to compare with; pass --base <ref>"; return "" }
    $sha = ""
    git -C $script:StepRoot rev-parse -q --verify --end-of-options "$Ref^{commit}" 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { $sha = "$(git -C $script:StepRoot merge-base $Ref HEAD 2>$null)" }
    if (-not $sha) { Add-Content $Log "no common history with $Ref; in CI, check out with fetch-depth: 0" }
    return $sha
}

# Files that differ from the merge base, including ones not yet committed.
function Get-GateChangedFiles {
    param([string]$Base)
    git -C $script:StepRoot -c core.quotePath=false diff --name-only --no-renames $Base --
    if ($LASTEXITCODE -ne 0) { throw "workflow: git diff against $Base failed" }
    git -C $script:StepRoot -c core.quotePath=false ls-files -o --exclude-standard
}

# One record per assertion yaml block, and one with status "no-block" for each
# heading without a block.
function Get-GateAssertions {
    param([string]$Path)
    $headings = @(); $blocks = @(); $inBlock = $false; $current = $null
    foreach ($line in (Get-Content $Path)) {
        if ($line -cmatch '^### +(ASSERT-[0-9]+)') { $headings += $Matches[1]; continue }
        if ($line -ceq '```yaml') { $inBlock = $true; $current = @{ id = ""; module = ""; status = "" }; continue }
        if ($line -ceq '```') {
            if ($inBlock -and $current.id -cmatch '^ASSERT-[0-9]+$') { $current; $blocks += $current.id }
            $inBlock = $false
            continue
        }
        if ($inBlock -and $line -cmatch '^(id|module|status):\s*(.*)$') {
            $key = $Matches[1]
            $current[$key] = ($Matches[2] -replace '\s+#.*$', '').Trim() -replace '^["'']|["'']$', ''
        }
    }
    foreach ($id in $headings) {
        if ($blocks -cnotcontains $id) { @{ id = $id; module = ""; status = "no-block" } }
    }
}

# The numbers of the assertions that test files name. A line that is only a
# comment names nothing.
function Get-GateTestedIds {
    param([string]$TechFile)
    $globs = @(Get-TestGlobs -Root $script:StepRoot -Path $TechFile)
    $ids = @{}
    foreach ($path in @(git -C $script:StepRoot -c core.quotePath=false ls-files -co --exclude-standard)) {
        if ($path -cmatch '\.md$' -or -not (Test-IsTest -Path $path -Globs $globs)) { continue }
        $full = Join-Path $script:StepRoot $path
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        foreach ($line in (Get-Content -LiteralPath $full)) {
            if ($line -match '^\s*(//|/[*]|[*]|<!--|#($|[^\[!]))') { continue }
            foreach ($m in [regex]::Matches($line, 'assert[-_]?([0-9]+)', 'IgnoreCase')) { $ids[$m.Groups[1].Value] = $true }
        }
    }
    return $ids
}

# Every active assertion is named by a test, unless `modules:` maps its module to
# paths and none of them changed.
function Test-GateAssertionCoverage {
    param([string]$TechFile, [string]$Base, [string]$Log)
    $spec = Join-Path $script:StepRoot "docs/spec/assertions.md"
    if (-not (Test-Path $spec -PathType Leaf)) { Add-Content $Log "docs/spec/assertions.md is missing"; return $false }
    $records = @(Get-GateAssertions $spec)
    if ($records.Count -eq 0) { Add-Content $Log "docs/spec/assertions.md has no assertions"; return $false }
    $changed = @(); $resolved = $false
    if ($Base) {
        $sha = Get-GateBase -Ref $Base -Log $Log
        if (-not $sha) { return $false }
        $changed = @(Get-GateChangedFiles $sha); $resolved = $true
    }
    $tested = Get-GateTestedIds $TechFile
    $checked = 0; $ok = $true
    foreach ($a in $records) {
        if ($a.status -ceq "no-block") {
            Add-Content $Log "$($a.id): no yaml block, so it can't be checked; run tools/workflow/migrate-assertions"
            $ok = $false; continue
        }
        if ($a.status -ceq "deprecated") { continue }
        $globs = @()
        if ($a.module) {
            $raw = Get-TechRaw -Path $TechFile -Block "modules" -Key $a.module
            if ($null -ne $raw) { $globs = @(Split-InlineList $raw) }
        }
        if ($globs.Count -gt 0) {
            if (-not $resolved) {
                $sha = Get-GateBase -Ref "" -Log $Log
                if (-not $sha) { return $false }
                $changed = @(Get-GateChangedFiles $sha); $resolved = $true
            }
            if (@($changed | Where-Object { Test-PathGlob -Path $_ -Globs $globs }).Count -eq 0) { continue }
        }
        $checked++
        if (-not $tested.ContainsKey($a.id.Substring(7))) {
            $module = if ($a.module) { $a.module } else { "none" }
            Add-Content $Log "$($a.id) (module: $module): no test names it"
            $ok = $false
        }
    }
    Add-Content $Log "$checked active assertion(s) checked"
    if ($checked -eq 0) { Write-Note "NOTE  spec/assertion-coverage: no active assertion applies to what changed" }
    return $ok
}

# Every ASSERT-NNNN a test file names exists and is active. Only four digits or
# more count, so a helper such as assert_200() isn't read as an assertion.
function Test-GateTraceability {
    param([string]$TechFile, [string]$Log)
    $spec = Join-Path $script:StepRoot "docs/spec/assertions.md"
    if (-not (Test-Path $spec -PathType Leaf)) { Add-Content $Log "docs/spec/assertions.md is missing"; return $false }
    $records = @(Get-GateAssertions $spec)
    # With nothing to trace to, a pass would mean nothing.
    if ($records.Count -eq 0) { Add-Content $Log "docs/spec/assertions.md has no assertions"; return $false }
    $known = @{}; $retired = @{}
    foreach ($a in $records) {
        if ($a.status -ceq "deprecated") { $retired[$a.id.Substring(7)] = $true } else { $known[$a.id.Substring(7)] = $true }
    }
    $ok = $true
    foreach ($number in @((Get-GateTestedIds $TechFile).Keys | Sort-Object)) {
        if ($number.Length -lt 4) { continue }
        if ($retired.ContainsKey($number)) { Add-Content $Log "ASSERT-${number}: named by a test, but deprecated"; $ok = $false }
        elseif (-not $known.ContainsKey($number)) { Add-Content $Log "ASSERT-${number}: named by a test, but not in docs/spec/assertions.md"; $ok = $false }
    }
    return $ok
}

# Only a `test:` commit may change or delete a test that exists. Adding one is
# fine. Merge commits are not looked at.
function Test-GateRedGreen {
    param([string]$TechFile, [string]$Base, [string]$Log)
    $sha = Get-GateBase -Ref $Base -Log $Log
    if (-not $sha) { return $false }
    $globs = @(Get-TestGlobs -Root $script:StepRoot -Path $TechFile)
    $commits = @(git -C $script:StepRoot log --no-merges --format="%H %s" "$sha..HEAD")
    if ($LASTEXITCODE -ne 0) { Add-Content $Log "git log failed"; return $false }
    $ok = $true
    foreach ($commit in $commits) {
        $id, $subject = $commit -split ' ', 2
        if ($subject -cmatch '^test(\([^)]*\))?!?:') { continue }
        foreach ($line in @(git -C $script:StepRoot -c core.quotePath=false diff-tree -r --root --no-commit-id --no-renames --name-status $id)) {
            $status, $path = $line -split "`t", 2
            if ($status.StartsWith("A") -or $path -cmatch '\.md$' -or -not (Test-IsTest -Path $path -Globs $globs)) { continue }
            Add-Content $Log "$($id.Substring(0, 10)) `"$subject`" changes the test $path"
            $ok = $false
        }
    }
    if (-not $ok) { Add-Content $Log "Change tests in a commit of their own, with a subject starting test:" }
    return $ok
}

function Invoke-GateStep {
    param([string]$Name, [string]$TechFile, [string]$Base)
    $log = Join-Path $script:StepLogDir "$($Name.Replace('/', '-')).log"
    Set-Content -Path $log -Value $null
    $ok = $false
    switch -CaseSensitive ($Name) {
        "spec/assertion-coverage" { $ok = Test-GateAssertionCoverage -TechFile $TechFile -Base $Base -Log $log }
        "spec/traceability" { $ok = Test-GateTraceability -TechFile $TechFile -Log $log }
        "test/red-green-integrity" { $ok = Test-GateRedGreen -TechFile $TechFile -Base $Base -Log $log }
    }
    Add-StepResult -Name $Name -ExitCode $(if ($ok) { 0 } else { 1 })
}
