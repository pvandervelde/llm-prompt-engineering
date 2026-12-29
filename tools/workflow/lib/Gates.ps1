# Gates for CI, run by `workflow check --only <name>`. A gate reads committed
# files and git history, never an agent's report, and fails when its input is
# missing. Mirrors gates.sh. Dot-sourced by workflow.ps1 after Run.ps1.

$GateNames = @("spec/assertion-coverage", "spec/traceability", "test/red-green-integrity", "quality/coverage-ratchet", "quality/mutation")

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

# Returns the file that gates.<Key>.<Setting> names, or "". CI must have just made
# it, so a report that is in git is refused.
function Get-GateReport {
    param([string]$TechFile, [string]$Key, [string]$Setting, [string]$Log)
    $ErrorActionPreference = "Continue"
    $path = Get-TechValue -Path $TechFile -Block "gates" -Key $Setting -Sub $Key
    if (-not $path) { Add-Content $Log "set gates.$Key.$Setting in .tech-decisions.yml to the report CI makes"; return "" }
    $full = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($script:StepRoot, $path))
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { Add-Content $Log "$path does not exist; CI must make it before this step"; return "" }
    git -C $script:StepRoot ls-files --error-unmatch -- $full 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { Add-Content $Log "$path is committed, so it may be stale; CI must make it"; return "" }
    return $full
}

# The line-rate of a Cobertura report, or "".
function Get-GateLineRate {
    param([string]$Path)
    $text = (Get-Content -LiteralPath $Path -Raw) -replace '[\r\n]', ' '
    $tag = [regex]::Match("$text", '<coverage(\s[^>]*)?>').Value
    return [regex]::Match($tag, '\sline-rate=["'']([0-9]+(\.[0-9]+)?([eE]-?[0-9]+)?)["'']').Groups[1].Value
}

function Test-GateCoverage {
    param([string]$TechFile, [string]$Log)
    $head = Get-GateReport -TechFile $TechFile -Key "coverage" -Setting "report" -Log $Log
    if (-not $head) { return $false }
    $base = Get-GateReport -TechFile $TechFile -Key "coverage" -Setting "base_report" -Log $Log
    if (-not $base) { return $false }
    if ($head -ceq $base) { Add-Content $Log "report and base_report are the same file"; return $false }
    $now = Get-GateLineRate $head; $then = Get-GateLineRate $base
    if (-not $now -or -not $then) { Add-Content $Log "no line-rate found; both reports must be Cobertura XML"; return $false }
    Add-Content $Log "line-rate is $now, and $then at the merge base"
    $culture = [Globalization.CultureInfo]::InvariantCulture
    if ([double]::Parse($now, $culture) -lt [double]::Parse($then, $culture)) { Add-Content $Log "coverage went down"; return $false }
    return $true
}

# One record per mutant: kind is d (detected), u (undetected), x (not counted) or
# b (a result that means the report can't be trusted). Throws if unreadable.
function Get-GateMutants {
    param([string]$Engine, [string]$Path)
    $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($Engine -ceq "cargo-mutants") {
        $kinds = @{ CaughtMutant = "d"; Timeout = "d"; MissedMutant = "u"; Unviable = "x" }
        if ($null -eq $data.PSObject.Properties["outcomes"]) { throw "no outcomes list" }
        foreach ($o in @($data.outcomes)) {
            if ($o.scenario -is [string]) { continue }
            $kind = $kinds["$($o.summary)"]; if (-not $kind) { $kind = "b" }
            @{ kind = $kind; path = "$($o.scenario.Mutant.file)".Replace('\', '/') }
        }
        return
    }
    $kinds = @{ Killed = "d"; Timeout = "d"; Survived = "u"; NoCoverage = "u"; CompileError = "x"; RuntimeError = "x"; Ignored = "x" }
    if ($data.files -isnot [System.Management.Automation.PSCustomObject]) { throw "no files map" }
    foreach ($file in $data.files.PSObject.Properties) {
        $path = $file.Name
        if ($path -notmatch '^([/\\]|[A-Za-z]:)' -and $data.projectRoot) { $path = "$($data.projectRoot)/$path" }
        foreach ($m in @($file.Value.mutants | Where-Object { $_ })) {
            $kind = $kinds["$($m.status)"]; if (-not $kind) { $kind = "b" }
            @{ kind = $kind; path = $path.Replace('\', '/') }
        }
    }
}

# The changed source file a report path means: the same path from the root, or
# else the only changed file that ends with it.
function Resolve-GateFile {
    param([string]$Path, [string[]]$Sources)
    $root = $script:StepRoot.Replace('\', '/').TrimEnd('/') + "/"
    if ($Path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $Path = $Path.Substring($root.Length) }
    if ($Path.StartsWith("./")) { $Path = $Path.Substring(2) }
    if ($Sources -ccontains $Path) { return $Path }
    $found = @($Sources | Where-Object { $_.EndsWith("/$Path", [StringComparison]::Ordinal) })
    if ($found.Count -eq 1) { return $found[0] }
    return ""
}

# The class of a path: the first entry under criticality: with a matching glob.
function Get-GateClass {
    param([string]$Path, [string]$TechFile)
    $inBlock = $false
    foreach ($line in (Get-Content $TechFile)) {
        if ($line -match '^[^ #]') { $inBlock = $line -cmatch '^criticality:'; continue }
        if (-not $inBlock -or $line -cnotmatch '^  ([A-Za-z_]+):') { continue }
        $class = $Matches[1]
        $globs = @(Split-InlineList (Get-TechRaw -Path $TechFile -Block "criticality" -Key $class))
        if (Test-PathGlob -Path $Path -Globs $globs) { return $class }
    }
    return "domain_logic"
}

# The mutation score of the changed source files meets the target of each class.
function Test-GateMutation {
    param([string]$TechFile, [string]$Base, [string]$Log)
    $toolchain = Resolve-Toolchain -Root $script:StepRoot -Path $TechFile
    $engine = Get-TechValue -Path $TechFile -Block "toolchains" -Key "mutation_engine" -Sub $toolchain
    $extensions = @{ "cargo-mutants" = '\.rs$'; "stryker-net" = '\.cs$'; "stryker-js" = '\.([cm]?js|jsx|ts|tsx)$' }["$engine"]
    if (-not $extensions) { Add-Content $Log "toolchains.$toolchain.mutation_engine must be cargo-mutants, stryker-net or stryker-js"; return $false }
    foreach ($name in @("safety_critical", "parser", "domain_logic", "api_boundary", "adapter")) {
        $raw = Get-TechRaw -Path $TechFile -Block "criticality" -Key $name
        if ($null -ne $raw -and -not $raw) { Add-Content $Log "write criticality.$name as a list on one line"; return $false }
    }
    $sha = Get-GateBase -Ref $Base -Log $Log
    if (-not $sha) { return $false }
    $globs = @(Get-TestGlobs -Root $script:StepRoot -Path $TechFile)
    $sources = @(Get-GateChangedFiles $sha | Where-Object {
            $_ -cmatch $extensions -and $_ -cnotmatch '\.d\.ts$' -and
            (Test-Path -LiteralPath (Join-Path $script:StepRoot $_) -PathType Leaf) -and -not (Test-IsTest -Path $_ -Globs $globs)
        } | Select-Object -Unique)
    if ($sources.Count -eq 0) { Write-Note "NOTE  quality/mutation: no source file changed"; return $true }
    $report = Get-GateReport -TechFile $TechFile -Key "mutation" -Setting "report" -Log $Log
    if (-not $report) { return $false }
    try { $mutants = @(Get-GateMutants -Engine $engine -Path $report) }
    catch { Add-Content $Log "$($_.Exception.Message)`nthe report can't be read as a $engine report"; return $false }
    $ok = $true; $seen = @{}; $counts = @{}
    foreach ($m in $mutants) {
        $file = Resolve-GateFile -Path $m.path -Sources $sources
        if (-not $file) { continue }
        $seen[$file] = $true
        if ($m.kind -ceq "b") { Add-Content $Log "${file}: a mutant has a result that isn't caught, missed or unviable"; $ok = $false }
        $class = Get-GateClass -Path $file -TechFile $TechFile
        if (-not $counts.ContainsKey($class)) { $counts[$class] = @{ d = 0; u = 0; x = 0; b = 0 } }
        $counts[$class][$m.kind]++
    }
    if ($counts.Count -eq 0) {
        Add-Content $Log (@("the report has no mutant in any changed source file:") + $sources)
        return $false
    }
    foreach ($file in $sources) { if (-not $seen.ContainsKey($file)) { Add-Content $Log "note: no mutants in $file" } }
    foreach ($class in @($counts.Keys | Sort-Object)) {
        $d = $counts[$class].d; $total = $d + $counts[$class].u
        if ($total -eq 0) { continue }
        $target = Get-TechValue -Path $TechFile -Block "mutation_targets" -Key $class -Sub $engine
        if ($target -notmatch '^[0-9]+(\.[0-9]+)?$') { Add-Content $Log "set mutation_targets.$engine.$class to a number"; $ok = $false; continue }
        Add-Content $Log "${class}: $d of $total mutants detected, target $target%"
        if (100 * $d / $total -lt [double]::Parse($target, [Globalization.CultureInfo]::InvariantCulture)) {
            Add-Content $Log "$class is below its target"; $ok = $false
        }
    }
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
        "quality/coverage-ratchet" { $ok = Test-GateCoverage -TechFile $TechFile -Log $log }
        "quality/mutation" { $ok = Test-GateMutation -TechFile $TechFile -Base $Base -Log $log }
    }
    Add-StepResult -Name $Name -ExitCode $(if ($ok) { 0 } else { 1 })
}
