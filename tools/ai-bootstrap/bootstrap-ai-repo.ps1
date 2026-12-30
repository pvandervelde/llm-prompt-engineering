#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Sets up a repository for the agent workflow, and keeps it up to date.
.DESCRIPTION
    Mirrors bootstrap-ai-repo.sh. See README.md in this directory. Run it from
    anywhere inside the repository to configure.
.PARAMETER Command
    init (default) adds whatever is missing. update brings these scripts and
    hooks up to date.
.PARAMETER DiscardLocal
    With update: replace workflow files even if they were changed locally.
.PARAMETER Force
    Old name for update.
.EXAMPLE
    .\bootstrap-ai-repo.ps1
    .\bootstrap-ai-repo.ps1 update
#>
param(
    [Parameter(Position = 0)]
    [ValidateSet("init", "update")]
    [string]$Command = "init",
    [switch]$DiscardLocal,
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Write-Step { param([string]$Text) Write-Host "`n$Text" }
function Write-Added { param([string]$Text) Write-Host "  added    $Text" }
function Write-Line { param([string]$Text) Write-Host "  $Text" }
function Stop-Bootstrap { param([string]$Text) [Console]::Error.WriteLine("error: $Text"); exit 1 }

# Runs git, returning its stdout or $null when it fails. Windows PowerShell
# turns a native command's stderr into an error record, hence the preference.
function Invoke-GitQuiet {
    $ErrorActionPreference = "Continue"
    $out = & git @args 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    if ($null -eq $out) { return "" }
    return $out
}

if ($Force) { $Command = "update"; Write-Host "-Force no longer overwrites your settings; running update instead." }
if ($DiscardLocal -and $Command -ne "update") { Stop-Bootstrap "-DiscardLocal only works with update" }

# Where the framework's files are copied FROM: this script's own checkout.
# Everything is written below $root, which comes from git and the current
# directory, never from this script's location (see AGENTS.md).
$scriptDir = $PSScriptRoot
$frameworkRoot = (Resolve-Path (Join-Path $scriptDir "../..")).Path
$versionFile = ".workflow-version"
# Written by older versions, which copied the whole engine into the repository.
$lockPath = "tools/workflow/framework.lock"
$toplevel = Invoke-GitQuiet rev-parse --show-toplevel
if (-not $toplevel) { Stop-Bootstrap "not in a git repository; run git init first" }
$root = (Resolve-Path $toplevel).Path
if ($root -eq $frameworkRoot) { Stop-Bootstrap "this is the framework's own repository; run it from the repository you want to set up" }

# ---- managed files -----------------------------------------------------------
# shim: runs the engine named in .workflow-version. Never edited in a project,
#       replaced by update.
# hooks: may be customised; update replaces one only while it is unchanged.
# The engine itself is downloaded, not copied: see docs/design/engine-distribution.md.

$shimFiles = @("tools/workflow/workflow.sh", "tools/workflow/workflow.ps1", "tools/workflow/hook.sh")
$hookFiles = @(".githooks/pre-commit", ".githooks/commit-msg", ".githooks/pre-push")

function Get-SourcePath {
    param([string]$Path)
    if ($Path -like ".githooks/*") { return Join-Path $scriptDir "templates/hooks/$(Split-Path -Leaf $Path)" }
    if ($Path -like "tools/workflow/*") { return Join-Path $scriptDir "templates/shim/$(Split-Path -Leaf $Path)" }
    return Join-Path $frameworkRoot $Path
}

function Test-Link {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    return [bool]($item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint))
}

function Test-Present {
    param([string]$Path)
    $full = Join-Path $root $Path
    return ((Test-Path -LiteralPath $full) -or (Test-Link $full))
}

# A symlink planted in the framework's tree could copy any file this user can
# read into the repository, so none is ever followed.
function Assert-Sources {
    foreach ($f in @("shim", "hooks")) {
        $dir = Join-Path $scriptDir "templates/$f"
        if (Test-Link $dir) { Stop-Bootstrap "refusing to follow symlink: $dir" }
    }
    foreach ($f in $shimFiles + $hookFiles) {
        $src = Get-SourcePath $f
        if (Test-Link $src) { Stop-Bootstrap "refusing to follow symlink: $src" }
        if (-not (Test-Path -LiteralPath $src -PathType Leaf)) { Stop-Bootstrap "the framework checkout is incomplete: $src is missing" }
    }
}

function Copy-Into {
    param([string]$Source, [string]$Path)
    $dst = Join-Path $root $Path
    New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
    Copy-Item -LiteralPath $Source -Destination $dst -Force
}

function Install-ManagedFile {
    param([string]$Path)
    Copy-Into (Get-SourcePath $Path) $Path
    if (($Path -like "*.sh" -or $Path -like ".githooks/*") -and (Get-Command chmod -ErrorAction SilentlyContinue)) {
        & chmod +x (Join-Path $root $Path)
    }
}

# Creates one project-owned file.
function Add-ProjectFile {
    param([string]$Path, [string]$Template)
    if (Test-Present $Path) { Write-Line "kept     $Path"; return }
    Copy-Into (Join-Path $scriptDir "templates/$Template") $Path
    Write-Added $Path
}

function Write-TextFile {
    param([string]$Path, [string]$Text)
    # UTF-8 without a BOM and with LF, in every PowerShell version.
    [System.IO.File]::WriteAllText((Join-Path $root $Path), $Text.Replace("`r`n", "`n"), (New-Object System.Text.UTF8Encoding $false))
}

# Hashes go through git so a CRLF checkout compares equal to an LF one.
# Nothing for a file the framework no longer has.
function Get-NewHash {
    param([string]$Path)
    $src = Get-SourcePath $Path
    if (Test-Path -LiteralPath $src) { return Invoke-GitQuiet -C $root hash-object "--path=$Path" $src }
}
function Get-LocalHash { param([string]$Path) return Invoke-GitQuiet -C $root hash-object -- $Path }

$script:lockHashes = @{}
$script:lockCommit = ""
function Read-Lock {
    $full = Join-Path $root $lockPath
    if (-not (Test-Path $full)) { return }
    foreach ($line in (Get-Content $full)) {
        $first, $second = ($line + " ") -split ' ', 2
        $second = $second.Trim()
        if ($first -ceq "framework") { $script:lockCommit = $second }
        elseif ($first -ne "#" -and $second) { $script:lockHashes[$second] = $first }
    }
}

# True when the file is exactly as some version of the framework shipped it.
# Repositories set up before framework.lock existed are recognised by looking
# for the content in the framework's own history.
function Test-Unchanged {
    param([string]$Path)
    $have = Get-LocalHash $Path
    if (-not $have) { return $false }
    if ($have -ceq (Get-NewHash $Path) -or $have -ceq $script:lockHashes[$Path]) { return $true }
    return ($null -ne (Invoke-GitQuiet -C $frameworkRoot cat-file -e $have))
}

# The newest release in this checkout. The repository starts on that one, so it
# must be a release that works with the scripts installed here.
$script:release = ""
function Find-Release {
    $script:release = Invoke-GitQuiet -C $frameworkRoot describe --tags --abbrev=0 --match "v[0-9]*" HEAD
    if ($script:release -cmatch '^v[0-9]+\.[0-9]+\.[0-9]+$' -and
        $null -ne (Invoke-GitQuiet -C $frameworkRoot cat-file -e "$($script:release):tools/ai-bootstrap/templates/shim/workflow.sh")) { return }
    $old = if ($script:release) { " ($($script:release) is too old)" } else { "" }
    Stop-Bootstrap "this framework checkout has no release to use$old; run in ${frameworkRoot}: git pull --tags"
}

function Write-Version {
    Write-TextFile $versionFile "$($script:release)`n"
    Write-Added "$versionFile ($($script:release))"
}

# Claude Code reads its hooks from a settings file that belongs to the project,
# so an existing one is only reported on, never changed.
function Write-ClaudeHooksNote {
    $file = Join-Path $root ".claude/settings.json"
    if (-not (Test-Path $file) -or -not [System.IO.File]::ReadAllText($file).Contains("tools/workflow/hook.sh")) {
        Write-Line "missing  the workflow's hooks in .claude/settings.json (Claude Code only); copy them from $(Join-Path $scriptDir "templates/claude-settings.json")"
    }
}

function Invoke-WorkflowDoctor {
    Write-Step "What is left to do (workflow doctor):"
    if (-not (Get-Module -ListAvailable powershell-yaml)) {
        Write-Line "install the module the PowerShell engine needs: Install-Module powershell-yaml -Scope CurrentUser"
        Write-Line "then run: ./tools/workflow/workflow.ps1 doctor"
        return
    }
    $shell = (Get-Process -Id $PID).Path
    Push-Location $root
    try {
        $ErrorActionPreference = "Continue"
        & $shell -NoProfile -File (Join-Path $root "tools/workflow/workflow.ps1") doctor | Out-Null
    } finally { Pop-Location }
}

# ---- init --------------------------------------------------------------------

# True when a file with one of these names is anywhere in the repository. The
# :(glob) prefix also stops PowerShell expanding a pattern in the current folder.
function Test-RepoFile {
    $specs = @($args | ForEach-Object { ":(glob)**/$_" })
    return [bool](@(Invoke-GitQuiet -C $root ls-files -co --exclude-standard @specs | Where-Object { $_ }).Count)
}

function Add-TechDecisions {
    if (Test-Present ".tech-decisions.yml") { Write-Line "kept     .tech-decisions.yml"; return }
    $languages = @(); $toolchain = "null"
    if (Test-RepoFile "Cargo.toml") { $languages += "rust"; $toolchain = "rust" }
    if (Test-RepoFile "*.csproj" "*.sln" "*.slnx") { $languages += "csharp"; if ($toolchain -eq "null") { $toolchain = "dotnet" } }
    if (Test-RepoFile "package.json") {
        if (Test-RepoFile "tsconfig.json") { $languages += "typescript" } else { $languages += "javascript" }
        if ($toolchain -eq "null") { $toolchain = "typescript" }
    }
    if (Test-RepoFile "pyproject.toml" "setup.py" "requirements.txt") { $languages += "python" }
    if (Test-RepoFile "go.mod") { $languages += "go" }
    $list = $languages -join ", "
    $text = [System.IO.File]::ReadAllText((Join-Path $scriptDir "templates/tech-decisions.yml")).Replace("`r`n", "`n")
    $text = $text.Replace("`nlanguages: []`n", "`nlanguages: [$list]`n").Replace("`n  default: null`n", "`n  default: $toolchain`n")
    Write-TextFile ".tech-decisions.yml" $text
    $shown = if ($list) { $list } else { "none found" }
    Write-Added ".tech-decisions.yml (languages: $shown; toolchain: $toolchain)"
}

function Add-Hooks {
    $current = Invoke-GitQuiet -C $root config --get core.hooksPath
    if (-not $current) {
        $gitDir = Invoke-GitQuiet -C $root rev-parse --git-common-dir
        if (-not [System.IO.Path]::IsPathRooted($gitDir)) { $gitDir = Join-Path $root $gitDir }
        $hooksDir = Join-Path $gitDir "hooks"
        if (@(Get-ChildItem $hooksDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike "*.sample" }).Count -gt 0) { $current = $hooksDir }
    }
    if ($current -and $current -cne ".githooks") {
        Write-Line "kept     your git hooks in $current"
        Write-Line "         to run the workflow's checks there, call in pre-commit: bash tools/workflow/hook.sh commit"
        Write-Line "         and in pre-push: bash tools/workflow/hook.sh push"
        return
    }
    foreach ($f in $hookFiles) {
        if (Test-Present $f) { Write-Line "kept     $f" } else { Install-ManagedFile $f; Write-Added $f }
    }
    & git -C $root config core.hooksPath .githooks
    if ($LASTEXITCODE -ne 0) { Stop-Bootstrap "could not set core.hooksPath" }
    Write-Line "set      core.hooksPath to .githooks (local to this clone)"
}

function Invoke-BootstrapInit {
    Write-Step "Setting up $root"
    if ((Test-Present "tools/workflow/workflow.sh") -or (Test-Present "tools/workflow/workflow.ps1")) {
        Write-Line "kept     tools/workflow/; run update to bring it up to date"
    } else {
        foreach ($f in $shimFiles) {
            if (Test-Present $f) { Stop-Bootstrap "$f already exists and is not the framework's; move it, then run init again" }
        }
        if (-not (Test-Present $versionFile)) { Find-Release }
        Add-Hooks
        foreach ($f in $shimFiles) { Install-ManagedFile $f }
        Write-Added "tools/workflow/ (runs the workflow engine)"
        if (Test-Present $versionFile) { Write-Line "kept     $versionFile" } else { Write-Version }
    }
    Add-TechDecisions
    Add-ProjectFile "AGENTS.md" "AGENTS.md"
    Add-ProjectFile "docs/adr/ADR_TEMPLATE.md" "ADR_TEMPLATE.md"
    Add-ProjectFile ".llm/tasks.md" "tasks.md"
    Add-ProjectFile ".claude/settings.json" "claude-settings.json"
    Write-ClaudeHooksNote
    Invoke-WorkflowDoctor
    Write-Step "``./tools/workflow/workflow.ps1 doc files`` explains each file. Review them, then commit."
}

# ---- update ------------------------------------------------------------------

# The files of a copied engine that are still here. framework.lock lists what was
# installed; the rest is for repositories from before it existed.
function Get-CopiedFiles {
    $names = @("README.md", "checklists.md", "files.md", "migrate-assertions.sh", "migrate-assertions.ps1") | ForEach-Object { "tools/workflow/$_" }
    $names += @($script:lockHashes.Keys | Where-Object { $_ -cmatch '^tools/workflow/(lib/)?[A-Za-z0-9_-][A-Za-z0-9._-]*$' })
    $names += @(Get-ChildItem (Join-Path $root "tools/workflow/lib") -Force -ErrorAction SilentlyContinue | ForEach-Object { "tools/workflow/lib/$($_.Name)" })
    $names = [string[]]@($names | Select-Object -Unique | Where-Object { $shimFiles -cnotcontains $_ -and (Test-Present $_) })
    [Array]::Sort($names, [StringComparer]::Ordinal)  # same order as the bash version
    return $names
}

# Refuses to go back to older scripts than the repository has.
function Assert-Checkout {
    $used = $script:lockCommit
    if (Test-Present $versionFile) { $used = "$(Get-Content (Join-Path $root $versionFile) -TotalCount 1)".TrimEnd() }
    if ($used -cnotmatch '^(v[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]{40})$') { return }
    $commit = Invoke-GitQuiet -C $frameworkRoot rev-parse --verify "$used^{commit}"
    if ($commit) {
        if ($commit -ceq (Invoke-GitQuiet -C $frameworkRoot rev-parse HEAD)) { return }
        if ($null -eq (Invoke-GitQuiet -C $frameworkRoot merge-base --is-ancestor HEAD $commit)) { return }
    } elseif (-not $used.StartsWith("v")) { return }  # an engine copied from a local commit can be unknown here; a release can't
    Stop-Bootstrap "your framework checkout is older than the version this repository uses; run in ${frameworkRoot}: git pull --tags"
}

function Invoke-BootstrapUpdate {
    if (-not ((Test-Present "tools/workflow/workflow.sh") -or (Test-Present "tools/workflow/workflow.ps1"))) {
        Stop-Bootstrap "the workflow is not set up here; run init first"
    }
    Read-Lock
    Assert-Checkout
    # Files are removed below, so they must really be in this repository.
    foreach ($f in @("tools", "tools/workflow", "tools/workflow/lib", "workflow")) {
        if (Test-Link (Join-Path $root $f)) { Stop-Bootstrap "refusing to follow symlink: $f" }
    }
    $hasLock = Test-Present $lockPath
    $convert = $hasLock -or -not (Test-Present $versionFile)
    if (-not (Test-Present $versionFile)) { Find-Release }
    # Once converted, a file with one of those names is the repository's own.
    $copied = @(if ($convert) { Get-CopiedFiles })

    # Nothing is written until every file is known to be safe to replace or
    # remove, so a refused update never leaves a mix of versions behind.
    $changed = @($shimFiles + $copied | Where-Object { (Test-Present $_) -and -not (Test-Unchanged $_) })
    if ($changed.Count -gt 0 -and -not $DiscardLocal) {
        [Console]::Error.WriteLine("These workflow files have local changes, so nothing was updated:")
        foreach ($f in $changed) { [Console]::Error.WriteLine("  $f") }
        [Console]::Error.WriteLine("The originals are in $frameworkRoot, or in its git history")
        [Console]::Error.WriteLine("Move the changes into the framework, or drop them with: update -DiscardLocal")
        exit 1
    }

    Write-Step "Updating $root"
    $added = 0; $updated = 0
    if ($convert) {
        Write-Line "The engine is no longer copied into the repository: $versionFile names the release to download."
        if (-not (Test-Present $versionFile)) { Write-Version }
    }
    foreach ($f in $shimFiles + $hookFiles) {
        if (-not (Test-Present $f)) {
            # A hook is added only when it is new and the repository uses ours. The
            # list of what was installed tells a new one from one that was removed.
            if (($hookFiles -contains $f) -and (-not (Test-Present ".githooks/pre-commit") -or -not $hasLock -or $script:lockHashes[$f])) { continue }
            Install-ManagedFile $f; Write-Added $f; $added++
            continue
        }
        if ((Get-LocalHash $f) -ceq (Get-NewHash $f)) { continue }
        if (($shimFiles -contains $f) -or (Test-Unchanged $f)) {
            Install-ManagedFile $f; Write-Line "updated  $f"; $updated++
        } else {
            Write-Line "kept     $f (yours; it differs from the framework's)"
            Write-Line "         git diff --no-index $f $(Get-SourcePath $f)"
        }
    }
    if ($convert) {
        if (Test-Present "workflow/pipelines.yml") {
            if (Test-Unchanged "workflow/pipelines.yml") { $copied += "workflow/pipelines.yml" }
            else { Write-Line "kept     workflow/pipelines.yml (yours; it is used instead of the engine's)" }
        }
        foreach ($f in $copied) { Remove-Item -LiteralPath (Join-Path $root $f) -Force; Write-Line "removed  $f" }
        if ($hasLock) { Remove-Item -LiteralPath (Join-Path $root $lockPath) -Force }
        foreach ($f in @("tools/workflow/lib", "workflow")) {
            $dir = Join-Path $root $f
            if ((Test-Path -LiteralPath $dir) -and @(Get-ChildItem -LiteralPath $dir -Force).Count -eq 0) { Remove-Item -LiteralPath $dir }
        }
    }
    Write-Line "$updated updated, $added added, $($copied.Count) removed; your settings were not touched"
    Write-Line "This repository uses engine $(Get-Content (Join-Path $root $versionFile) -TotalCount 1). To change that, edit $versionFile or let Renovate do it."

    if (Test-Present ".tech-decisions.yml") {
        $template = Join-Path $scriptDir "templates/tech-decisions.yml"
        $have = @(Get-Content (Join-Path $root ".tech-decisions.yml"))
        foreach ($key in @("toolchains", "checks", "run", "mutation_targets", "criticality", "classify", "risk_paths")) {
            if (@($have | Where-Object { $_.StartsWith("${key}:", [StringComparison]::Ordinal) }).Count -eq 0) {
                Write-Line "missing  ${key}: in .tech-decisions.yml; copy it from $template"
            }
        }
    }
    Write-ClaudeHooksNote
    Invoke-WorkflowDoctor
}

Assert-Sources
if ($Command -eq "update") { Invoke-BootstrapUpdate } else { Invoke-BootstrapInit }
# doctor's exit code must not leak out: it reports, it doesn't fail the setup.
exit 0
