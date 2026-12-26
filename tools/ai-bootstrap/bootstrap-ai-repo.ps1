#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Sets up a repository for the agent workflow, and keeps it up to date.
.DESCRIPTION
    Mirrors bootstrap-ai-repo.sh. See README.md in this directory. Run it from
    anywhere inside the repository to configure.
.PARAMETER Command
    init (default) adds whatever is missing. update brings framework files up
    to date.
.PARAMETER DiscardLocal
    With update: replace engine files even if they were changed locally.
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
$lockPath = "tools/workflow/framework.lock"
$toplevel = Invoke-GitQuiet rev-parse --show-toplevel
if (-not $toplevel) { Stop-Bootstrap "not in a git repository; run git init first" }
$root = (Resolve-Path $toplevel).Path
if ($root -eq $frameworkRoot) { Stop-Bootstrap "this is the framework's own repository; run it from the repository you want to set up" }

# ---- managed files -----------------------------------------------------------
# engine: never edited in a project, replaced by update.
# shared: may be customised; update replaces it only while it is unchanged.

$engineFiles = @(
    "tools/workflow/workflow.sh", "tools/workflow/workflow.ps1", "tools/workflow/hook.sh",
    "tools/workflow/migrate-assertions.sh", "tools/workflow/migrate-assertions.ps1",
    "tools/workflow/README.md", "tools/workflow/checklists.md", "tools/workflow/files.md")
$libNames = [string[]]@(Get-ChildItem (Join-Path $frameworkRoot "tools/workflow/lib") -Force | ForEach-Object { $_.Name })
[Array]::Sort($libNames, [StringComparer]::Ordinal)  # same order as the bash version
$engineFiles += @($libNames | ForEach-Object { "tools/workflow/lib/$_" })
$hookFiles = @(".githooks/pre-commit", ".githooks/commit-msg", ".githooks/pre-push")
$managedFiles = $engineFiles + "workflow/pipelines.yml" + $hookFiles

function Get-SourcePath {
    param([string]$Path)
    if ($Path -like ".githooks/*") { return Join-Path $scriptDir "templates/hooks/$(Split-Path -Leaf $Path)" }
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
    if (Test-Link (Join-Path $frameworkRoot "tools/workflow/lib")) { Stop-Bootstrap "refusing to follow symlink: tools/workflow/lib" }
    foreach ($f in $managedFiles) {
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
function Get-NewHash { param([string]$Path) return Invoke-GitQuiet -C $root hash-object "--path=$Path" (Get-SourcePath $Path) }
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

function Write-Lock {
    $commit = Invoke-GitQuiet -C $frameworkRoot rev-parse HEAD
    if (-not $commit) { $commit = "unknown" }
    $lines = @(
        "# Written by bootstrap-ai-repo. Commit it, don't edit it: ``workflow doctor`` compares files with it.",
        "framework $commit")
    # A hook that was installed and then removed stays listed, so that update can
    # tell it from a new one and doesn't bring it back.
    foreach ($f in $managedFiles) { if ((Test-Present $f) -or ($hookFiles -contains $f -and $script:lockHashes[$f])) { $lines += "$(Get-NewHash $f) $f" } }
    Write-TextFile $lockPath (($lines -join "`n") + "`n")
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
        Write-Line "kept     the workflow engine; run update to bring it up to date"
    } else {
        foreach ($f in $engineFiles) {
            if (Test-Present $f) { Stop-Bootstrap "$f already exists and is not the framework's; move it, then run init again" }
        }
        Add-Hooks
        foreach ($f in $engineFiles) { Install-ManagedFile $f }
        Write-Added "tools/workflow/ (the workflow engine)"
        if (Test-Present "workflow/pipelines.yml") { Write-Line "kept     workflow/pipelines.yml" }
        else { Install-ManagedFile "workflow/pipelines.yml"; Write-Added "workflow/pipelines.yml" }
        Write-Lock
        Write-Added $lockPath
    }
    Add-TechDecisions
    Add-ProjectFile "AGENTS.md" "AGENTS.md"
    Add-ProjectFile "docs/adr/ADR_TEMPLATE.md" "ADR_TEMPLATE.md"
    Add-ProjectFile ".llm/tasks.md" "tasks.md"
    Add-ProjectFile ".claude/settings.json" "claude-settings.json"
    Write-ClaudeHooksNote
    Invoke-WorkflowDoctor
    Write-Step "tools/workflow/files.md explains each file. Review them, then commit."
}

# ---- update ------------------------------------------------------------------

function Invoke-BootstrapUpdate {
    if (-not ((Test-Present "tools/workflow/workflow.sh") -or (Test-Present "tools/workflow/workflow.ps1"))) {
        Stop-Bootstrap "the workflow is not set up here; run init first"
    }
    Read-Lock
    $head = Invoke-GitQuiet -C $frameworkRoot rev-parse HEAD
    if ($script:lockCommit -and $head -and $script:lockCommit -cne $head -and
        $null -ne (Invoke-GitQuiet -C $frameworkRoot merge-base --is-ancestor HEAD $script:lockCommit)) {
        Stop-Bootstrap "your framework checkout is older than the version this repository uses; pull it first"
    }

    # Nothing is written until every engine file is known to be safe to replace,
    # so a refused update never leaves a mix of versions behind.
    $changed = @($engineFiles | Where-Object { (Test-Present $_) -and -not (Test-Unchanged $_) })
    if ($changed.Count -gt 0 -and -not $DiscardLocal) {
        [Console]::Error.WriteLine("These engine files have local changes, so nothing was updated:")
        foreach ($f in $changed) { [Console]::Error.WriteLine("  $f") }
        [Console]::Error.WriteLine("See the differences with: git diff --no-index <file> $frameworkRoot/<file>")
        [Console]::Error.WriteLine("Move the changes into the framework, or drop them with: update -DiscardLocal")
        exit 1
    }

    Write-Step "Updating $root"
    $added = 0; $updated = 0
    foreach ($f in $managedFiles) {
        if (-not (Test-Present $f)) {
            # A hook is added only when it is new and the repository uses ours.
            if (($hookFiles -contains $f) -and (-not (Test-Present ".githooks/pre-commit") -or $script:lockHashes[$f])) { continue }
            Install-ManagedFile $f; Write-Added $f; $added++
            continue
        }
        $new = Get-NewHash $f
        if ((Get-LocalHash $f) -ceq $new) { continue }
        if (($engineFiles -contains $f) -or (Test-Unchanged $f)) {
            Install-ManagedFile $f; Write-Line "updated  $f"; $updated++
        } elseif ($script:lockHashes[$f] -ceq $new) {
            Write-Line "kept     $f (yours; the framework's version has not changed)"
        } else {
            Write-Line "kept     $f (yours, but the framework's version changed; merge what you need)"
            Write-Line "         git diff --no-index $f $(Get-SourcePath $f)"
        }
    }
    Write-Lock
    Write-Line "$updated updated, $added added; your settings were not touched"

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
