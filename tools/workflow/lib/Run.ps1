# `workflow check` and `workflow run`: executes the repo's own commands and
# decides pass/fail from their exit codes, never from an agent's claim.
# Mirrors run.sh. Dot-sourced by workflow.ps1, which provides Fail,
# Get-RepoRoot, Get-TaskRecords, Resolve-* and Invoke-GateCore.

$DefaultFullChecks = "format_check, lint, build, test, stubs"
$DefaultFastChecks = "format_check, build"
$DefaultStubPatterns = 'NotImplementedException|NotImplementedError|todo![(]|unimplemented![(]|new Error[(].(TODO|[Nn]ot [Ii]mplemented)'
$DefaultStubExclude = '**/*.md, docs/**, .llm/**, tools/workflow/**, **/test/**, **/tests/**, **/*.Tests/**, **/*Tests.cs, **/*_test.*, **/*.test.*, **/*.spec.*'

# ---- .tech-decisions.yml / task-record values ------------------------------

# Unquotes one YAML scalar and drops a trailing comment. null -> empty.
function ConvertFrom-YamlScalar {
    param([string]$Value)
    if ($Value -match '^"(.*)"\s*(#.*)?$') { return $Matches[1].Replace('\"', '"').Replace('\\', '\') }
    if ($Value -match "^'(.*)'\s*(#.*)?$") { return $Matches[1].Replace("''", "'") }
    $v = ($Value -replace '(^|\s+)#.*$', '').Trim()
    if ($v -ceq "null" -or $v -eq "~") { return "" }
    return $v
}

# A line without its comment. A quote only opens a string where a value can
# start, so an apostrophe inside a word does not.
function Remove-YamlComment {
    param([string]$Line)
    $quote = ""; $prev = " "; $i = 0
    for (; $i -lt $Line.Length; $i++) {
        $c = [string]$Line[$i]
        if ($quote) { if ($c -eq $quote) { $quote = "" } }
        elseif (($c -eq '"' -or $c -eq "'") -and " [,{".Contains($prev)) { $quote = $c }
        elseif ($c -eq "#" -and ($prev -eq " " -or $prev -eq "`t")) { break }
        $prev = $c
    }
    return $Line.Substring(0, $i).TrimEnd()
}

# 1: one complete flat list; 0: not closed yet; -1: anything else.
function Test-YamlFlowList {
    param([string]$Value)
    $quote = ""; $prev = " "; $depth = 0
    for ($i = 0; $i -lt $Value.Length; $i++) {
        $c = [string]$Value[$i]
        if ($quote) { if ($c -eq $quote) { $quote = "" } }
        elseif (($c -eq '"' -or $c -eq "'") -and " [,".Contains($prev)) { $quote = $c }
        elseif ($c -eq "[") { $depth++; if ($depth -gt 1) { return -1 } }
        elseif ($c -eq "]") { $depth--; if ($depth -eq 0) { if ($i -eq $Value.Length - 1) { return 1 } else { return -1 } } }
        $prev = $c
    }
    return 0
}

# The file with every list on one line, so that the readers, which work line by
# line, see "key: [a, b]" however the list was written: on one line, as brackets
# over several lines, or as "- item" lines. A list that can't be read that way
# becomes "key: <unreadable>", which is not the same as an empty one.
function Get-TechLines {
    param([string]$Path)
    $lines = @(Get-Content $Path)
    $code = @($lines | ForEach-Object { Remove-YamlComment $_ })
    $count = $lines.Count
    $indent = { param($n) $code[$n].Length - $code[$n].TrimStart(' ').Length }
    $after = { param($n) $n++; while ($n -lt $count -and -not $code[$n].Trim()) { $n++ }; $n }
    for ($i = 0; $i -lt $count; $i++) {
        if ($code[$i] -notmatch '^( *[A-Za-z0-9_.-]+:)(\s+\[.*)?$') { $lines[$i]; continue }
        $head = $Matches[1]; $rest = "$($Matches[2])".Trim()
        $value = ""; $start = -1; $last = $i
        if ($rest) {
            if ((Test-YamlFlowList $rest) -eq 1) { $lines[$i]; continue }
            $value = $rest; $start = $i
        }
        else {
            $j = & $after $i
            $next = if ($j -lt $count) { $code[$j].Trim() } else { "" }
            if ($next -match '^-(\s|$)' -and (& $indent $j) -ge (& $indent $i)) {
                $at = & $indent $j
                $items = @(); $scalars = $true
                while ($j -lt $count -and (& $indent $j) -eq $at -and $code[$j].Trim() -match '^-(\s|$)') {
                    $item = $code[$j].Trim().Substring(1).Trim()
                    if (-not $item -or $item -match '^[\[{&|>]' -or $item -match '^("[^"]*"|''[^'']*''|[^"'']*):(\s|$)') { $scalars = $false; break }
                    $items += $item
                    $last = $j
                    $j = & $after $j
                }
                # Something indented further belongs to the last item.
                if ($scalars -and -not ($j -lt $count -and (& $indent $j) -gt $at)) { $value = "[" + ($items -join ", ") + "]" }
            }
            elseif ($next -match '^\[' -and (& $indent $j) -gt (& $indent $i)) { $value = $next; $start = $j }
            elseif (-not ($head -ceq "risk_paths:" -and $next -and (& $indent $j) -gt 0)) { $lines[$i]; continue }
        }
        if ($start -ge 0) {
            $last = $start
            while ((Test-YamlFlowList $value) -eq 0 -and $last -lt $count - 1) {
                $last++
                if ($code[$last].Trim()) { $value += " " + $code[$last].Trim() }
            }
            if ((Test-YamlFlowList $value) -ne 1) { $value = "" }
        }
        if ($value) { "$head $value"; $i = $last } else { "$head <unreadable>" }
    }
}

# Raw text of <Block>.<Key>, or of <Block>.<Sub>.<Key>. Returns $null when the
# key is absent, so "unset" and "null" stay distinct.
function Get-TechRaw {
    param([string]$Path, [string]$Block, [string]$Key, [string]$Sub = "")
    if (-not (Test-Path $Path)) { return $null }
    $inBlock = $false; $inSub = $false
    $prefix = $(if ($Sub) { "    " } else { "  " }) + $Key + ":"
    foreach ($line in (Get-TechLines $Path)) {
        if ($line -match '^[^ #]') { $inBlock = $line.StartsWith("${Block}:", [StringComparison]::Ordinal); $inSub = $false; continue }
        if (-not $inBlock) { continue }
        if ($Sub -and $line -match '^  [^ #]') { $inSub = $line.StartsWith("  ${Sub}:", [StringComparison]::Ordinal); continue }
        if ((-not $Sub -or $inSub) -and $line.StartsWith($prefix, [StringComparison]::Ordinal)) {
            return $line.Substring($prefix.Length).Trim()
        }
    }
    return $null
}

function Get-TechValue {
    param([string]$Path, [string]$Block, [string]$Key, [string]$Sub = "")
    $raw = Get-TechRaw -Path $Path -Block $Block -Key $Key -Sub $Sub
    if ($null -eq $raw) { return "" }
    return ConvertFrom-YamlScalar $raw
}

# A list that Get-TechLines could not read has no items.
function Split-InlineList {
    param([string]$Raw)
    if ($Raw -ceq "<unreadable>") { return @() }
    $text = ($Raw -replace '\]\s*#.*$', ']').Trim() -replace '^\[', '' -replace '\]$', ''
    return @($text -split ',' | ForEach-Object { ConvertFrom-YamlScalar $_.Trim() } | Where-Object { $_ -ne "" })
}

# toolchains.detect as { Globs, Name } entries, in order.
function Get-DetectEntries {
    param([string]$Path)
    $inBlock = $false; $inDetect = $false; $globs = ""
    foreach ($line in (Get-TechLines $Path)) {
        if ($line -match '^[^ #]') { $inBlock = $line -cmatch '^toolchains:'; $inDetect = $false; continue }
        if (-not $inBlock) { continue }
        if ($line -match '^  [^ #]') { $inDetect = $line -cmatch '^  detect:'; continue }
        if (-not $inDetect) { continue }
        if ($line -match '- if_exists:\s*(.*)$') { $globs = $Matches[1].Trim().Trim('"') }
        elseif ($line -match '^ +toolchain:\s*(\S+)') {
            [PSCustomObject]@{ Globs = @($globs -split '\|' | Where-Object { $_ }); Name = $Matches[1].Trim('"') }
        }
    }
}

# Files matching a glob, without those toolchains.ignore leaves out of detection.
function Get-RepoFiles {
    param([string]$Root, [string]$Path, [string]$Pattern)
    $specs = @(":(glob)$Pattern")
    $raw = Get-TechRaw -Path $Path -Block "toolchains" -Key "ignore"
    if ($null -ne $raw) { $specs += @(Split-InlineList $raw | ForEach-Object { ":(exclude,glob)$_" }) }
    return @(git -C $Root -c core.quotePath=false ls-files -co --exclude-standard -- @specs)
}

# First toolchains.detect entry with a matching file anywhere in the repo,
# else toolchains.default. Empty if neither resolves.
function Resolve-Toolchain {
    param([string]$Root, [string]$Path)
    if (-not (Test-Path $Path)) { return "" }
    foreach ($entry in (Get-DetectEntries $Path)) {
        foreach ($glob in $entry.Globs) {
            if (@(Get-RepoFiles $Root $Path "**/$glob").Count -gt 0) { return $entry.Name }
        }
    }
    return Get-TechValue -Path $Path -Block "toolchains" -Key "default"
}

# The toolchain whose manifest sits directly in a folder ("" for the root).
function Get-DirectoryToolchain {
    param([string]$Root, [string]$Path, [object[]]$Entries, [string]$Directory)
    # A folder such as "[id]" must not be read as a pattern. Each special character
    # becomes a class of its own: Git for Windows reads a backslash as a slash.
    $prefix = if ($Directory) { ($Directory -replace '([\[*?])', '[$1]') + "/" } else { "" }
    foreach ($entry in $Entries) {
        foreach ($glob in $entry.Globs) {
            if (@(Get-RepoFiles $Root $Path "$prefix$glob").Count -gt 0) { return $entry.Name }
        }
    }
    return ""
}

# The toolchain for one path from the root: the manifest in the nearest folder at
# or above it wins, so each part of a mixed repository gets its own stack. Without
# one, the repository's toolchain. The path need not exist yet.
function Resolve-PathToolchain {
    param([string]$Root, [string]$Path, [string]$Target)
    $dir = $Target.TrimEnd('/')
    if (-not (Test-Path -LiteralPath (Join-Path $Root $dir) -PathType Container)) {
        $dir = if ($dir.Contains('/')) { $dir.Substring(0, $dir.LastIndexOf('/')) } else { "" }
    }
    if ($dir -eq ".") { $dir = "" }
    if (Test-Path $Path) {
        $entries = @(Get-DetectEntries $Path)
        while ($true) {
            $name = Get-DirectoryToolchain $Root $Path $entries $dir
            if ($name) { return [PSCustomObject]@{ Name = $name; Directory = $(if ($dir) { $dir } else { "." }) } }
            if (-not $dir) { break }
            $dir = if ($dir.Contains('/')) { $dir.Substring(0, $dir.LastIndexOf('/')) } else { "" }
        }
    }
    return [PSCustomObject]@{ Name = (Resolve-Toolchain -Root $Root -Path $Path); Directory = "." }
}

# What check, run and the hooks cover. A repository with one toolchain is checked
# from its root. With several, each is checked in the topmost folders that hold
# its manifest. Empty if none resolves.
function Get-RepoStacks {
    param([string]$Root, [string]$Path)
    if (-not (Test-Path $Path)) { return @() }
    $entries = @(Get-DetectEntries $Path)
    # The first detect entry wins a folder.
    $found = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    foreach ($entry in $entries) {
        foreach ($glob in $entry.Globs) {
            foreach ($file in (Get-RepoFiles $Root $Path "**/$glob")) {
                $dir = if ($file.Contains('/')) { $file.Substring(0, $file.LastIndexOf('/')) } else { "." }
                if (-not $found.ContainsKey($dir)) { $found[$dir] = $entry.Name }
            }
        }
    }
    # Ordinal order puts "." and every parent before the folders inside it.
    $dirs = [string[]]@($found.Keys)
    [Array]::Sort($dirs, [StringComparer]::Ordinal)
    $stacks = @()
    foreach ($dir in $dirs) {
        if (-not (Test-Path -LiteralPath (Join-Path $Root $dir) -PathType Container)) { continue }
        $name = $found[$dir]
        $covered = @($stacks | Where-Object { $_.Toolchain -ceq $name -and ($_.Directory -eq "." -or $dir.StartsWith("$($_.Directory)/", [StringComparison]::Ordinal)) })
        if ($covered.Count -eq 0) { $stacks += [PSCustomObject]@{ Toolchain = $name; Directory = $dir } }
    }
    if (@($stacks | ForEach-Object { $_.Toolchain } | Select-Object -Unique).Count -gt 1) { return $stacks }
    $only = Resolve-Toolchain -Root $Root -Path $Path
    if ($only) { return @([PSCustomObject]@{ Toolchain = $only; Directory = "." }) }
    return @()
}

# ---- test files ------------------------------------------------------------
# Matches hook.sh, which uses the Bash version.

$CommonTests = '(^|/)tests?/|\.(test|spec)\.[jt]sx?$|Tests?\.cs$|_test\.go$|(^|/)test_[^/]*\.py$'

function Get-TestGlobs {
    param([string]$Root, [string]$Path)
    foreach ($stack in @(Get-RepoStacks -Root $Root -Path $Path)) {
        $raw = Get-TechRaw -Path $Path -Block "toolchains" -Key "test_paths" -Sub $stack.Toolchain
        if ($null -eq $raw) { continue }
        # test_paths are relative to the stack's folder.
        $prefix = if ($stack.Directory -eq ".") { "" } else { ($stack.Directory -replace '([\[*?])', '[$1]') + "/" }
        foreach ($glob in @(Split-InlineList $raw)) { if ($glob) { "$prefix$glob" } }
    }
}

# A trailing "/" means everything below it. "**/" also matches no folder at all;
# a "*" crosses slashes, as in the Bash version.
function Test-PathGlob {
    param([string]$Path, [string[]]$Globs)
    foreach ($glob in @($Globs | Where-Object { $_ })) {
        if ($glob.EndsWith("/")) { $glob += "*" }
        $glob = "/$glob"
        if ("/$Path" -clike $glob.Replace("/**/", "/") -or "/$Path" -clike $glob.Replace("/**/", "/*/")) { return $true }
    }
    return $false
}

# A usual test location, or one in test_paths.
function Test-IsTest {
    param([string]$Path, [string[]]$Globs)
    return ($Path -cmatch $CommonTests) -or (Test-PathGlob -Path $Path -Globs $Globs)
}

# ---- step execution --------------------------------------------------------

$script:StepTotal = 0
$script:StepFailed = @()
$script:StepLogDir = ""
$script:StepRoot = ""

function Write-Note { param([string]$Text) [Console]::Error.WriteLine($Text) }

function Add-StepResult {
    param([string]$Name, [int]$ExitCode)
    $log = Join-Path $script:StepLogDir "$($Name.Replace('/', '-')).log"  # gate names have a slash
    $script:StepTotal++
    if ($ExitCode -eq 0) { Write-Note "PASS  $Name"; return }
    $script:StepFailed += $Name
    Write-Note "FAIL  $Name (exit $ExitCode); last lines of ${log}:"
    Get-Content $log -Tail 20 | ForEach-Object { Write-Note "      $_" }
}

function Add-StepFailure {
    param([string]$Name, [string]$Message)
    Set-Content -Path (Join-Path $script:StepLogDir "$Name.log") -Value $Message
    Add-StepResult -Name $Name -ExitCode 1
}

# Runs one command through cmd (Windows) or bash, with a timeout in seconds
# (0 for none).
function Invoke-StepCommand {
    param([string]$Name, [string]$CommandLine, [int]$Limit, [string]$Directory = ".")
    $onWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    if ($onWindows) {
        $psi.FileName = "cmd.exe"
        $psi.Arguments = "/d /s /c `"$CommandLine`""
    } else {
        $psi.FileName = "bash"
        $psi.ArgumentList.Add("-c")
        $psi.ArgumentList.Add($CommandLine)
    }
    $psi.WorkingDirectory = if ($Directory -eq ".") { $script:StepRoot } else { Join-Path $script:StepRoot $Directory }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $process = [System.Diagnostics.Process]::Start($psi)
    $process.StandardInput.Close()
    $streams = @($process.StandardOutput.ReadToEndAsync(), $process.StandardError.ReadToEndAsync())
    $note = ""
    if ($Limit -gt 0 -and -not $process.WaitForExit($Limit * 1000)) {
        $note = "stopped: exceeded ${Limit}s"
        # Stop the children too, or a server the command started keeps running.
        if ($onWindows) { taskkill /T /F /PID $process.Id *>$null } else { $process.Kill($true) }
    }
    $process.WaitForExit($(if ($note) { 10000 } else { -1 })) | Out-Null
    $code = if ($note) { 124 } else { $process.ExitCode }
    $text = @("$ $CommandLine")
    if ($Directory -ne ".") { $text += "(in $Directory)" }
    foreach ($s in $streams) {
        # A background process the command left behind can hold a stream open.
        if ($s.Wait(5000)) { $text += $s.Result } else { $text += "(output lost: a background process is still holding it open)" }
    }
    if ($note) { $text += $note }
    Set-Content -Path (Join-Path $script:StepLogDir "$Name.log") -Value $text
    Add-StepResult -Name $Name -ExitCode $code
}

function Start-Steps {
    param([string]$Root, [string]$Kind)
    $script:StepRoot = $Root
    $script:StepLogDir = Join-Path $Root ".llm/$Kind"
    New-Item -ItemType Directory -Path $script:StepLogDir -Force | Out-Null
    Get-ChildItem -Path $script:StepLogDir -Filter "*.log" -File | Remove-Item -Force
    Set-Content -Path (Join-Path $script:StepLogDir ".gitignore") -Value "*"
}

# ---- stub scan -------------------------------------------------------------

# Files in git name work by its issue, never by its task id: .llm/tasks.md isn't
# in git, so nobody else could look the task up. An issue is finished when its
# last task is; the current task counts as finished.
function Get-IssueState {
    param([string]$CurrentTask)
    $records = @(Get-TaskRecords -Root $script:StepRoot | Where-Object { $_.issue })
    $open = @($records | Where-Object { $_.status -cne "done" -and $_.id -cne $CurrentTask } | ForEach-Object { $_.issue })
    $known = @($records | ForEach-Object { $_.issue })
    return @{ Known = $known; Finished = @($known | Where-Object { $open -cnotcontains $_ }) }
}

function Get-StubOwner {
    param([string]$Text)
    if ($Text -cmatch '.*STUB\(([^)]*)\)') { return $Matches[1] }
    return ""
}

# Every stub must carry STUB(<issue id>) on its own line or the line above, and
# a task for that issue must still be open. With -Release no stub may remain.
function Invoke-StubStep {
    param([string]$TechFile, [string]$CurrentTask, [bool]$Release)
    $patterns = Get-TechValue -Path $TechFile -Block "stubs" -Key "patterns"
    if (-not $patterns) { $patterns = $DefaultStubPatterns }
    $excludes = Get-TechRaw -Path $TechFile -Block "stubs" -Key "exclude"
    if ($null -eq $excludes) { $excludes = $DefaultStubExclude }
    $specs = @(Split-InlineList $excludes | ForEach-Object { ":(exclude,glob)$_" })

    # Windows PowerShell turns a native command's stderr into an error record.
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $output = @(git -C $script:StepRoot -c core.quotePath=false grep -nIE --no-color --untracked -e "($patterns|STUB[(])" -- . ":(exclude).tech-decisions.yml" @specs 2>&1 | ForEach-Object { "$_" })
    $code = $LASTEXITCODE
    $ErrorActionPreference = $previous
    $log = Join-Path $script:StepLogDir "stubs.log"
    if ($code -gt 1) {
        Set-Content -Path $log -Value ($output + "stub scan could not run; check stubs.patterns and stubs.exclude")
        Add-StepResult -Name "stubs" -ExitCode $code
        return
    }

    $records = @(Get-TaskRecords -Root $script:StepRoot)
    $issues = Get-IssueState $CurrentTask
    $problems = @()
    foreach ($hit in $output) {
        if ($hit -notmatch '^([^:]+):(\d+):(.*)$') { continue }
        $path = $Matches[1]; $number = [int]$Matches[2]; $text = $Matches[3]
        $owner = Get-StubOwner $text
        if (-not $owner -and $number -gt 1) {
            $owner = Get-StubOwner (@(Get-Content (Join-Path $script:StepRoot $path) -TotalCount ($number - 1))[-1])
        }
        $why = ""
        if ($Release) { $why = "stub remains at release" }
        elseif (-not $owner -or $owner -eq "unassigned") { $why = "no owner; mark it STUB(<issue id>)" }
        elseif ($issues.Finished -ccontains $owner) { $why = "the work for issue $owner is finished" }
        elseif ($records.Count -gt 0 -and $issues.Known -cnotcontains $owner) { $why = "no task in .llm/tasks.md has issue $owner" }
        if ($why) { $problems += "${path}:${number}: $why" }
    }
    Set-Content -Path $log -Value $problems
    Add-StepResult -Name "stubs" -ExitCode $(if ($problems.Count -gt 0) { 1 } else { 0 })
}

# ---- external claims -------------------------------------------------------

# Each EXT-* yaml block in docs/spec/assumptions.md, in file order.
function Get-ClaimRecords {
    param([string]$Root)
    $path = Join-Path $Root "docs/spec/assumptions.md"
    if (-not (Test-Path $path)) { return }
    $inBlock = $false; $current = $null
    foreach ($line in (Get-Content $path)) {
        if ($line -ceq '```yaml') { $inBlock = $true; $current = @{ id = ""; module = ""; claim = ""; status = ""; source = ""; version = ""; checked = "" }; continue }
        if ($line -ceq '```') {
            if ($inBlock -and $current.id -cmatch '^EXT-') { $current }
            $inBlock = $false
            continue
        }
        if ($inBlock -and $line -cmatch '^([a-z]+):\s*(.*)$') {
            $key = $Matches[1]; $value = $Matches[2].Trim()
            if ($value -match '^"(.*)"$') { $value = $Matches[1] }
            $current[$key] = $value
        }
    }
}

$script:ClaimsAssumed = @()

# Checks the record, not the truth of a claim: a verified claim must say where
# and when it was checked, a contradicted one blocks, and a task may only
# reference claims that exist. Assumed claims pass but are reported.
function Invoke-ClaimStep {
    param([string]$CurrentTask)
    $records = @(Get-ClaimRecords -Root $script:StepRoot)
    $refs = @(Get-TaskRecords -Root $script:StepRoot |
        Where-Object { -not $CurrentTask -or $_.id -eq $CurrentTask } |
        ForEach-Object { $_.externalRefs -split ',' } | Where-Object { $_ })
    if ($records.Count -eq 0 -and $refs.Count -eq 0) { return }

    $problems = @(); $ids = @()
    foreach ($c in $records) {
        $why = ""
        if ($ids -ccontains $c.id) { $why = "duplicate id" }
        elseif (-not $c.module -or -not $c.claim) { $why = "module and claim are required" }
        elseif ($c.status -ceq "assumed") { $script:ClaimsAssumed += $c.id }
        elseif ($c.status -ceq "contradicted") { $why = "the source contradicts this claim; correct the spec" }
        elseif ($c.status -ceq "verified") {
            if (-not $c.source -or -not $c.version -or $c.checked -notmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}$') { $why = "verified needs source, version and checked (YYYY-MM-DD)" }
        }
        else { $why = "status must be assumed, verified or contradicted" }
        $ids += $c.id
        if ($why) { $problems += "$($c.id): $why" }
    }
    foreach ($ref in $refs) {
        if ($ids -cnotcontains $ref) { $problems += "${ref}: referenced by a task but not in docs/spec/assumptions.md" }
    }
    Set-Content -Path (Join-Path $script:StepLogDir "external-claims.log") -Value $problems
    Add-StepResult -Name "external-claims" -ExitCode $(if ($problems.Count -gt 0) { 1 } else { 0 })
}

# Checks the CTRL-* rows of docs/spec/security-controls.md; the statuses are
# defined in tools/workflow/checklists.md.
function Invoke-ControlStep {
    param([string]$CurrentTask, [bool]$Release)
    $path = Join-Path $script:StepRoot "docs/spec/security-controls.md"
    $rows = @()
    if (Test-Path $path) { $rows = @(Get-Content $path | Where-Object { $_ -cmatch '^\| *CTRL-' }) }
    if ($rows.Count -eq 0) {
        if ($Release) { Add-StepFailure "security-controls" "no CTRL- rows in docs/spec/security-controls.md; see workflow doc checklists" }
        return
    }
    $records = @(Get-TaskRecords -Root $script:StepRoot)
    $issues = Get-IssueState $CurrentTask

    $problems = @(); $ids = @()
    foreach ($row in $rows) {
        $cells = @($row -split '\|' | ForEach-Object { $_.Trim() }) + @("", "", "", "")
        $id = $cells[1]; $status = $cells[3]; $evidence = $cells[4]
        $why = ""
        if ($ids -ccontains $id) { $why = "duplicate id" }
        elseif (@("implemented", "not applicable", "accepted") -ccontains $status) {
            if (-not $evidence) { $why = "'$status' needs evidence or a reason" }
        }
        elseif ($status -cmatch '^planned \((.*)\)$') {
            $owner = $Matches[1]
            if ($Release) { $why = "still planned at release" }
            elseif ($issues.Finished -ccontains $owner) { $why = "still planned, but the work for issue $owner is finished" }
            elseif ($records.Count -gt 0 -and $issues.Known -cnotcontains $owner) { $why = "planned, but no task in .llm/tasks.md has issue $owner" }
        }
        else { $why = "status '$status' is not implemented, planned (<issue id>), not applicable or accepted" }
        $ids += $id
        if ($why) { $problems += "${id}: $why" }
    }
    Set-Content -Path (Join-Path $script:StepLogDir "security-controls.log") -Value $problems
    Add-StepResult -Name "security-controls" -ExitCode $(if ($problems.Count -gt 0) { 1 } else { 0 })
}

# ---- commands --------------------------------------------------------------

# Check names for fast|full. Names become log file names, so anything but a
# plain key is refused.
function Get-CheckNames {
    param([string]$TechFile, [string]$Mode)
    $raw = Get-TechRaw -Path $TechFile -Block "checks" -Key $Mode
    if ($null -eq $raw) { $raw = if ($Mode -eq "fast") { $DefaultFastChecks } else { $DefaultFullChecks } }
    $names = @(Split-InlineList $raw | Select-Object -Unique)
    if ($names.Count -eq 0) { Fail "checks.$Mode is empty in .tech-decisions.yml" }
    if (@($names | Where-Object { $_ -notmatch '^[A-Za-z0-9_-]+$' }).Count -gt 0) { Fail "checks.$Mode has an invalid check name in .tech-decisions.yml" }
    return $names
}

# Runs each named check except `stubs`, which the callers handle, once for every
# stack from Get-RepoStacks.
function Invoke-CheckSteps {
    param([string]$TechFile, [object[]]$Stacks, [string[]]$Names)
    $checks = @($Names | Where-Object { $_ -cne "stubs" })
    if ($Stacks.Count -eq 0) {
        foreach ($name in $checks) { Add-StepFailure $name "no toolchain resolved; set toolchains.detect or toolchains.default in .tech-decisions.yml" }
        return
    }
    foreach ($stack in $Stacks) {
        $toolchain = $stack.Toolchain
        foreach ($name in $checks) {
            $step = $name
            if ($Stacks.Count -gt 1) {
                $step = "$name-$toolchain"
                if ($stack.Directory -ne ".") { $step += "-" + ($stack.Directory -replace '[^A-Za-z0-9._-]', '-') }
            }
            $cmd = Get-TechValue -Path $TechFile -Block "toolchains" -Key $name -Sub $toolchain
            if (-not $cmd) {
                Add-StepFailure $step "toolchains.$toolchain.$name has no command; set one, or remove $name from the checks list"
            } else {
                Invoke-StepCommand -Name $step -CommandLine $cmd -Limit 0 -Directory $stack.Directory
            }
        }
    }
}

function Invoke-Check {
    param([string[]]$ArgList)
    $mode = "full"; $only = @(); $haveOnly = $false; $base = ""
    $items = @($ArgList | Where-Object { $_ })
    for ($i = 0; $i -lt $items.Count; $i++) {
        switch -CaseSensitive ($items[$i]) {
            "--fast" { $mode = "fast" }
            "--only" { if ($i + 1 -ge $items.Count) { Fail "check: --only needs a name" }; $only += $items[++$i]; $haveOnly = $true }
            "--base" { if ($i + 1 -ge $items.Count) { Fail "check: --base needs a ref" }; $base = $items[++$i] }
            default { Fail "check: unknown argument $($items[$i])" }
        }
    }
    if ($haveOnly -and $mode -ne "full") { Fail "check: use --only or --fast, not both" }
    if (-not $haveOnly -and $base) { Fail "check: --base only applies to --only" }
    $root = Get-RepoRoot
    $techFile = Join-Path $root ".tech-decisions.yml"
    $plain = @(); $gates = @(); $stacks = @()
    if ($haveOnly) {
        $mode = "only"
        # PowerShell turns an unquoted a,b into "a b", so spaces separate too.
        $names = @(($only -join ",") -split '[,\s]+' | Where-Object { $_ } | Select-Object -Unique)
        if ($names.Count -eq 0) { Fail "check: --only needs a name" }
        foreach ($name in $names) {
            if ($GateNames -ccontains $name) { $gates += $name }
            elseif ($name -match '^[A-Za-z0-9_-]+$') { $plain += $name }
            else { Fail "check: unknown check or gate $name" }
        }
    } else {
        $plain = @(Get-CheckNames -TechFile $techFile -Mode $mode)
    }
    # A gate on its own needs no toolchain.
    if ($plain.Count -gt 0) { $stacks = @(Get-RepoStacks -Root $root -Path $techFile) }
    Start-Steps -Root $root -Kind "check"
    if ($plain.Count -gt 0) { Invoke-CheckSteps -TechFile $techFile -Stacks $stacks -Names $plain }
    if ($plain -ccontains "stubs") { Invoke-StubStep -TechFile $techFile -CurrentTask "" -Release $false }
    foreach ($gate in $gates) { Invoke-GateStep -Name $gate -TechFile $techFile -Base $base }

    $result = if ($script:StepFailed.Count -eq 0) { "PASS" } else { "FAIL" }
    [PSCustomObject]@{ result = $result; mode = $mode; toolchain = (@($stacks | ForEach-Object { $_.Toolchain } | Select-Object -Unique) -join ","); steps = $script:StepTotal; failed = @($script:StepFailed); logs = ".llm/check" } | ConvertTo-Json -Compress
    if ($result -ne "PASS") { exit 1 }
}

# Runs the demo of every finished slice plus the current one (all, at release).
function Invoke-DemoSteps {
    param([string]$CurrentTask, [bool]$Release, [int]$Limit, [string]$Smoke)
    $records = @(Get-TaskRecords -Root $script:StepRoot)
    if ($Release -and $records.Count -eq 0) {
        Add-StepFailure "tasks" "no structured tasks in .llm/tasks.md; nothing to release"
        return
    }
    $seen = @($Smoke)
    foreach ($t in $records) {
        $safeId = $t.id -replace '[^A-Za-z0-9._-]', '-'
        if ($Release -and $t.status -ne "done") {
            Add-StepFailure "task-$safeId" "task $($t.id) is not done (status: $($t.status))"
            continue
        }
        if ($t.status -ne "done" -and $t.id -ne $CurrentTask) { continue }
        if ($t.domain -eq "infrastructure") { continue }  # infra tasks have no RUN phase
        if (-not $t.demo) {
            if ($Release -or $t.id -eq $CurrentTask) { Add-StepFailure "demo-$safeId" "task $($t.id) has no demo: command in .llm/tasks.md" }
            else { Write-Note "NOTE  finished task $($t.id) has no demo: command" }
            continue
        }
        if ($seen -ccontains $t.demo) { continue }
        $seen += $t.demo
        Invoke-StepCommand -Name "demo-$safeId" -CommandLine $t.demo -Limit $Limit
    }
}

function Invoke-Run {
    param([string[]]$ArgList)
    $release = $false; $pipeline = ""
    $argItems = @($ArgList | Where-Object { $_ })
    $i = 0
    while ($i -lt $argItems.Count) {
        switch ($argItems[$i]) {
            "--release" { $release = $true; $i += 1 }
            "--pipeline" { $pipeline = $argItems[$i + 1]; $i += 2 }
            default { Fail "run: unknown argument $($argItems[$i])" }
        }
    }
    $root = Get-RepoRoot
    $techFile = Join-Path $root ".tech-decisions.yml"
    $task = ""; $phaseId = ""; $resolved = $null

    if (-not $release) {
        $data = Get-PipelinesData -Root $root
        $resolved = if ($pipeline) { Resolve-NamedPipeline -Data $data -Root $root -Pipeline $pipeline } else { Resolve-ActivePipeline -Data $data -Root $root }
        if (-not (Test-Path $resolved.StateFile)) { Fail "no state file for $($resolved.Name); run 'init' first" }
        $phaseId = Get-StateField -Path $resolved.StateFile -Field "Current Phase"
        if ((Get-Phase -PipelineBlock $resolved.Block -PhaseId $phaseId).agent -ne "engine") {
            Fail "run: $phaseId is not an engine phase; run 'next' to see what is due"
        }
        $task = Get-StateField -Path $resolved.StateFile -Field "Task"
    }

    $smoke = Get-TechValue -Path $techFile -Block "run" -Key "smoke"
    $notRunnable = Get-TechValue -Path $techFile -Block "run" -Key "not_runnable"
    $limitText = Get-TechValue -Path $techFile -Block "run" -Key "timeout_seconds"
    if (-not $limitText) { $limitText = "300" }
    if ($limitText -notmatch '^[1-9][0-9]*$') { Fail "run: run.timeout_seconds must be a whole number of seconds" }
    $limit = [int]$limitText
    if ($smoke -and $notRunnable) { Fail "run: set run.smoke or run.not_runnable in .tech-decisions.yml, not both" }
    if (-not $smoke -and -not $notRunnable) {
        if ($release) { Fail "run: set run.smoke, or run.not_runnable with a reason, in .tech-decisions.yml" }
        $gate = Invoke-GateCore -ArgList @("--pipeline", $resolved.Name, "--phase", $phaseId, "--verdict", "BLOCKED") -FromEngine
        [PSCustomObject]@{ result = $gate.result; nextPhase = $gate.nextPhase; onPass = $gate.onPass; reason = "run-not-configured"; steps = 0; failed = @() } | ConvertTo-Json -Compress
        exit 1
    }

    $names = @(Get-CheckNames -TechFile $techFile -Mode "full")
    Start-Steps -Root $root -Kind "run"
    Invoke-CheckSteps -TechFile $techFile -Stacks @(Get-RepoStacks -Root $root -Path $techFile) -Names $names
    Invoke-StubStep -TechFile $techFile -CurrentTask $task -Release $release
    Invoke-ClaimStep -CurrentTask $task
    Invoke-ControlStep -CurrentTask $task -Release $release
    if ($smoke) { Invoke-StepCommand -Name "smoke" -CommandLine $smoke -Limit $limit }
    else { Write-Note "NOTE  smoke not run: $notRunnable" }
    Invoke-DemoSteps -CurrentTask $task -Release $release -Limit $limit -Smoke $smoke

    $verdict = if ($script:StepFailed.Count -eq 0) { "PASS" } else { "FAIL" }
    if ($release) {
        [PSCustomObject]@{ result = $verdict; mode = "release"; steps = $script:StepTotal; failed = @($script:StepFailed); assumed = @($script:ClaimsAssumed); logs = ".llm/run" } | ConvertTo-Json -Compress
    } else {
        $gate = Invoke-GateCore -ArgList @("--pipeline", $resolved.Name, "--phase", $phaseId, "--verdict", $verdict) -FromEngine
        $summary = "$($script:StepTotal) steps, $($script:StepFailed.Count) failed"
        if ($verdict -ne "PASS") { $summary += " ($($script:StepFailed -join ' '))" }
        if (-not $smoke) { $summary += ", smoke skipped (run.not_runnable)" }
        if ($script:ClaimsAssumed.Count -gt 0) { $summary += ", unverified claims: $($script:ClaimsAssumed -join ' ')" }
        $summary += ", at $(git -C $root rev-parse --short HEAD 2>$null)"
        Add-StateExistingWork -Path $resolved.StateFile -Line "${phaseId}: $summary; logs in .llm/run"
        [PSCustomObject]@{ result = $gate.result; nextPhase = $gate.nextPhase; onPass = $gate.onPass; steps = $script:StepTotal; failed = @($script:StepFailed); assumed = @($script:ClaimsAssumed); logs = ".llm/run" } | ConvertTo-Json -Compress
    }
    if ($verdict -ne "PASS") { exit 1 }
}
