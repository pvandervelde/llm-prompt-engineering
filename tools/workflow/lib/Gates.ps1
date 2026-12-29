# Gates for CI, run by `workflow check --only <name>`. A gate reads committed
# files and git history, never an agent's report, and fails when its input is
# missing. Mirrors gates.sh. Dot-sourced by workflow.ps1 after Run.ps1.

$GateNames = @("spec/assertion-coverage", "spec/traceability", "test/red-green-integrity", "quality/coverage-ratchet", "quality/mutation", "security/findings")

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
    if (-not (Test-GateFresh -Full $full -Name $path -Log $Log)) { return "" }
    return $full
}

# The report exists and isn't in git.
function Test-GateFresh {
    param([string]$Full, [string]$Name, [string]$Log)
    $ErrorActionPreference = "Continue"
    if (-not (Test-Path -LiteralPath $Full -PathType Leaf)) { Add-Content $Log "$Name does not exist; CI must make it before this step"; return $false }
    git -C $script:StepRoot ls-files --error-unmatch -- $Full 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { Add-Content $Log "$Name is committed, so it may be stale; CI must make it"; return $false }
    return $true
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

# One record per mutant of a cargo-mutants or Stryker report: kind is d
# (detected), u (undetected), x (not counted), b (a result that means the report
# can't be trusted) or f (cargo-mutants' unmutated test run failed). Throws if
# unreadable.
function Get-GateMutants {
    param([string]$Path)
    $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($null -ne $data.PSObject.Properties["outcomes"]) {
        $kinds = @{ CaughtMutant = "d"; Timeout = "d"; MissedMutant = "u"; Unviable = "x" }
        foreach ($o in @($data.outcomes)) {
            if ($o.scenario -is [string]) {
                if ($o.scenario -ceq "Baseline" -and $o.summary -cne "Success") { @{ kind = "f"; path = "-" } }
                continue
            }
            $kind = $kinds["$($o.summary)"]; if (-not $kind) { $kind = "b" }
            @{ kind = $kind; path = "$($o.scenario.Mutant.file)".Replace('\', '/') }
        }
        return
    }
    $kinds = @{ Killed = "d"; Timeout = "d"; Survived = "u"; NoCoverage = "u"; CompileError = "x"; RuntimeError = "x"; Ignored = "x" }
    if ($data.files -isnot [System.Management.Automation.PSCustomObject]) { throw "neither an outcomes list nor a files map" }
    foreach ($file in $data.files.PSObject.Properties) {
        $name = $file.Name
        if ($name -notmatch '^([/\\]|[A-Za-z]:)' -and $data.projectRoot) { $name = "$($data.projectRoot)/$name" }
        foreach ($m in @($file.Value.mutants | Where-Object { $_ })) {
            $kind = $kinds["$($m.status)"]; if (-not $kind) { $kind = "b" }
            @{ kind = $kind; path = $name.Replace('\', '/') }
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

# The mutation score of the changed source files meets the target of each class,
# for every toolchain the repository uses.
function Test-GateMutation {
    param([string]$TechFile, [string]$Base, [string]$Log)
    $patterns = @{ "cargo-mutants" = '\.rs$'; "stryker-net" = '\.cs$'; "stryker-js" = '\.([cm]?js|jsx|ts|tsx)$' }
    $engines = @()
    foreach ($stack in @(Get-RepoStacks -Root $script:StepRoot -Path $TechFile)) {
        $engine = Get-TechValue -Path $TechFile -Block "toolchains" -Key "mutation_engine" -Sub $stack.Toolchain
        if (-not $engine) { continue }
        if ($patterns.Keys -cnotcontains $engine) { Add-Content $Log "toolchains.$($stack.Toolchain).mutation_engine must be cargo-mutants, stryker-net or stryker-js"; return $false }
        if ($engines -cnotcontains $engine) { $engines += $engine }
    }
    if ($engines.Count -eq 0) { Add-Content $Log "no toolchain has a mutation_engine; it must be cargo-mutants, stryker-net or stryker-js"; return $false }
    foreach ($name in @("safety_critical", "parser", "domain_logic", "api_boundary", "adapter")) {
        $raw = Get-TechRaw -Path $TechFile -Block "criticality" -Key $name
        if ($null -ne $raw -and -not $raw) { Add-Content $Log "write criticality.$name as a list on one line"; return $false }
    }
    $sha = Get-GateBase -Ref $Base -Log $Log
    if (-not $sha) { return $false }
    $globs = @(Get-TestGlobs -Root $script:StepRoot -Path $TechFile)
    $changed = @(Get-GateChangedFiles $sha)
    $byEngine = [ordered]@{}; $all = @()
    foreach ($engine in $engines) {
        $sources = @($changed | Where-Object {
                $_ -cmatch $patterns[$engine] -and $_ -cnotmatch '\.d\.ts$' -and
                (Test-Path -LiteralPath (Join-Path $script:StepRoot $_) -PathType Leaf) -and -not (Test-IsTest -Path $_ -Globs $globs)
            } | Select-Object -Unique)
        if ($sources.Count -gt 0) { $byEngine[$engine] = $sources; $all += $sources }
    }
    if ($all.Count -eq 0) { Write-Note "NOTE  quality/mutation: no source file changed"; return $true }
    $raw = Get-TechRaw -Path $TechFile -Block "gates" -Key "report" -Sub "mutation"
    $reports = @(if ($null -ne $raw) { Split-InlineList $raw } )
    $reports = @($reports | Where-Object { $_ -and $_ -cne "null" })
    if ($reports.Count -eq 0) { Add-Content $Log "set gates.mutation.report in .tech-decisions.yml to the report CI makes, or a list of them on one line"; return $false }
    $ok = $true; $seen = @{}; $counts = @{}
    foreach ($path in $reports) {
        $full = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($script:StepRoot, $path))
        if (-not (Test-GateFresh -Full $full -Name $path -Log $Log)) {
            # A language that didn't change needs no report; one that did fails below.
            if (Test-Path -LiteralPath $full -PathType Leaf) { $ok = $false }
            continue
        }
        try { $mutants = @(Get-GateMutants -Path $full) }
        catch { Add-Content $Log "$($_.Exception.Message)`n$path can't be read as a cargo-mutants or Stryker report"; $ok = $false; continue }
        foreach ($m in $mutants) {
            if ($m.kind -ceq "f") { Add-Content $Log "${path}: cargo-mutants' unmutated test run failed, so nothing was mutated"; $ok = $false; continue }
            $file = Resolve-GateFile -Path $m.path -Sources $all
            if (-not $file) { continue }
            $seen[$file] = $true
            if ($m.kind -ceq "b") { Add-Content $Log "${file}: a mutant has a result that isn't caught, missed or unviable"; $ok = $false }
            foreach ($engine in $byEngine.Keys) {
                if ($byEngine[$engine] -cnotcontains $file) { continue }
                $key = "$engine $(Get-GateClass -Path $file -TechFile $TechFile)"
                if (-not $counts.ContainsKey($key)) { $counts[$key] = @{ d = 0; u = 0; x = 0; b = 0 } }
                $counts[$key][$m.kind]++
            }
        }
    }
    foreach ($engine in $byEngine.Keys) {
        if (-not @($counts.Keys | Where-Object { $_.StartsWith("$engine ") })) {
            Add-Content $Log (@("the $engine report has no mutant in any changed source file:") + $byEngine[$engine]); $ok = $false; continue
        }
        foreach ($file in $byEngine[$engine]) { if (-not $seen.ContainsKey($file)) { Add-Content $Log "note: no mutants in $file" } }
    }
    foreach ($key in @($counts.Keys | Sort-Object)) {
        $engine, $class = $key -split ' ', 2
        $d = $counts[$key].d; $total = $d + $counts[$key].u
        if ($total -eq 0) { continue }
        $target = Get-TechValue -Path $TechFile -Block "mutation_targets" -Key $class -Sub $engine
        if ($target -notmatch '^[0-9]+(\.[0-9]+)?$') { Add-Content $Log "set mutation_targets.$engine.$class to a number"; $ok = $false; continue }
        Add-Content $Log "${class}: $d of $total mutants detected, target $target% ($engine)"
        if (100 * $d / $total -lt [double]::Parse($target, [Globalization.CultureInfo]::InvariantCulture)) {
            Add-Content $Log "$class is below its target ($engine)"; $ok = $false
        }
    }
    return $ok
}

# One line per open finding of one SARIF report that is Critical or High. A rule's
# security-severity of 7.0 or more is; without a score, level "error" is.
# Suppressed results are resolved. Throws if the report can't be trusted.
function Get-GateFindings {
    param([string]$Path)
    $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($data.version -cne "2.1.0" -or @($data.runs | Where-Object { $_ }).Count -eq 0) { throw "not a SARIF 2.1.0 report with a run" }
    foreach ($run in @($data.runs)) {
        if (@($run.invocations | Where-Object { $_.executionSuccessful -eq $false }).Count -gt 0) { throw "the scan did not finish" }
        if ($null -eq $run.PSObject.Properties["results"]) { throw "a run has no results list" }
        $rules = @{}
        foreach ($rule in @(@($run.tool.driver.rules) + @($run.tool.extensions | ForEach-Object { $_.rules }) | Where-Object { $_ })) { $rules["$($rule.id)"] = $rule }
        foreach ($result in @($run.results | Where-Object { $_ })) {
            if ($result.kind -and $result.kind -cne "fail") { continue }
            $suppressions = @($result.suppressions | Where-Object { $_ })
            if ($suppressions.Count -gt 0 -and @($suppressions | Where-Object { $_.status -and $_.status -cne "accepted" }).Count -eq 0) { continue }
            $id = "$($result.ruleId)"
            if (-not $id) { $id = "$($result.rule.id)" }
            if (-not $id -and $null -ne $result.ruleIndex -and $result.ruleIndex -ge 0) { $id = "$(@($run.tool.driver.rules)[$result.ruleIndex].id)" }
            $rule = $null
            if ($id) { $rule = $rules[$id]; if (-not $rule) { $rule = $rules[($id -split '/')[0]] } }
            $score = $null
            if ($rule) { $score = $rule.properties.'security-severity' }
            if ($null -eq $score) { $score = $result.properties.'security-severity' }
            $level = "$($result.level)"
            if (-not $level -and $rule) { $level = "$($rule.defaultConfiguration.level)" }
            if (-not $level) { $level = "warning" }
            if ($null -ne $score) { if ([double]::Parse("$score", [Globalization.CultureInfo]::InvariantCulture) -lt 7) { continue } }
            elseif ($level -cne "error") { continue }
            $where = @($result.locations)[0].physicalLocation
            $name = if ($id) { $id } else { "no rule" }
            $why = if ($null -ne $score) { $score } else { $level }
            $uri = if ($where.artifactLocation.uri) { $where.artifactLocation.uri } else { "?" }
            $line = if ($where.region.startLine) { $where.region.startLine } else { "?" }
            "$name ($why) at ${uri}:$line"
        }
    }
}

# No open Critical or High finding in any report that gates.security.reports names.
function Test-GateSecurity {
    param([string]$TechFile, [string]$Log)
    $raw = Get-TechRaw -Path $TechFile -Block "gates" -Key "reports" -Sub "security"
    $reports = @()
    if ($raw) { $reports = @(Split-InlineList $raw | Where-Object { $_ -cne "null" }) }
    if ($reports.Count -eq 0) { Add-Content $Log "set gates.security.reports in .tech-decisions.yml to the SARIF reports CI makes, on one line"; return $false }
    $ok = $true
    foreach ($path in $reports) {
        $full = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($script:StepRoot, $path))
        if (-not (Test-GateFresh -Full $full -Name $path -Log $Log)) { $ok = $false; continue }
        try { $found = @(Get-GateFindings $full) }
        catch { Add-Content $Log "$($_.Exception.Message)`n$path can't be read as a SARIF report"; $ok = $false; continue }
        if ($found.Count -gt 0) { Add-Content $Log $found; $ok = $false }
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
        "security/findings" { $ok = Test-GateSecurity -TechFile $TechFile -Log $log }
    }
    Add-StepResult -Name $Name -ExitCode $(if ($ok) { 0 } else { 1 })
}
