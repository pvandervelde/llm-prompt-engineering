#!/usr/bin/env pwsh
# Runs the version of the workflow engine named in .workflow-version, and
# downloads it once per machine. Installed by bootstrap-ai-repo, so don't edit it
# here. Mirrors workflow.sh. For what the engine does: workflow.ps1 doc readme
#
#   .workflow-version    a release (v1.2.3) or a full commit id, on one line
#   WORKFLOW_ENGINE_DIR  run the engine in this framework checkout instead
#   WORKFLOW_SOURCE      download from this git URL instead
#   WORKFLOW_CACHE       keep downloaded engines in this folder instead
#
# There is no param block, so that $args reaches the engine unchanged.
$ErrorActionPreference = "Stop"
$defaultSource = "https://github.com/pvandervelde/llm-prompt-engineering"

# Errors look like the engine's own: JSON on stdout.
function Stop-Shim {
    param([string]$Message)
    [Console]::Error.WriteLine("workflow: $Message")
    [PSCustomObject]@{ error = $Message } | ConvertTo-Json -Compress
    exit 1
}

function Get-CacheDir {
    if ($env:WORKFLOW_CACHE) { return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($env:WORKFLOW_CACHE) }
    if ($env:OS -eq "Windows_NT" -and $env:LOCALAPPDATA) { return Join-Path $env:LOCALAPPDATA "agent-workflow" }
    if ($env:XDG_CACHE_HOME) { return Join-Path $env:XDG_CACHE_HOME "agent-workflow" }
    return Join-Path $HOME ".cache/agent-workflow"
}

# The same id for a source as workflow.sh makes with git hash-object.
function Get-SourceId {
    param([string]$Source)
    $text = [System.Text.Encoding]::UTF8.GetBytes($Source)
    $sha = [System.Security.Cryptography.SHA1]::Create()
    $hash = $sha.ComputeHash([byte[]]([System.Text.Encoding]::ASCII.GetBytes("blob $($text.Length)`0") + $text))
    return -join ($hash | ForEach-Object { $_.ToString("x2") })
}

# Runs git with its messages on stderr. True when it succeeds.
function Invoke-ShimGit {
    $ErrorActionPreference = "Continue"  # Windows PowerShell makes stderr an error
    & git @args 2>&1 | ForEach-Object { [Console]::Error.WriteLine("$_") }
    return ($LASTEXITCODE -eq 0)
}

# The folder is renamed into place when complete, so that parallel runs never
# see half an engine.
function Get-Engine {
    param([string]$Source, [string]$Version, [string]$Target)
    $ref = if ($Version.StartsWith("v")) { "refs/tags/$Version" } else { $Version }
    $parent = Split-Path -Parent $Target
    $tmp = Join-Path $parent (".new." + [System.IO.Path]::GetRandomFileName())
    # A git hook runs with variables that point git at the target repository.
    # Only the engine needs those, so they are put back afterwards.
    $saved = @{}
    foreach ($name in @(& git rev-parse --local-env-vars) + "GIT_TERMINAL_PROMPT") {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name)
        Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
    }
    $env:GIT_TERMINAL_PROMPT = "0"
    try {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
        if (-not (Invoke-ShimGit init -q "--template=" $tmp)) { return $false }
        if (-not (Invoke-ShimGit -C $tmp -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 fetch -q --depth 1 "--" $Source $ref)) { return $false }
        if (-not (Invoke-ShimGit -C $tmp -c core.hooksPath=/dev/null -c core.autocrlf=false -c advice.detachedHead=false checkout -q FETCH_HEAD)) { return $false }
        $commit = & git -C $tmp rev-parse HEAD
        [System.IO.File]::WriteAllText((Join-Path $tmp ".engine-commit"), "$commit`n")
        Remove-Item -LiteralPath (Join-Path $tmp ".git") -Recurse -Force
        # Fails when another run got there first, which is just as good.
        try { [System.IO.Directory]::Move($tmp, $Target) } catch { Write-Verbose "$_" }
        return (Test-Path -LiteralPath (Join-Path $Target ".engine-commit"))
    } finally {
        Remove-Item -LiteralPath "Env:GIT_TERMINAL_PROMPT" -ErrorAction SilentlyContinue
        foreach ($name in $saved.Keys) { if ($saved[$name]) { Set-Item -LiteralPath "Env:$name" -Value $saved[$name] } }
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

if ($env:WORKFLOW_ENGINE_DIR) {
    $engine = $env:WORKFLOW_ENGINE_DIR
    $env:WORKFLOW_ENGINE_VERSION = $engine
} else {
    $root = & { $ErrorActionPreference = "Continue"; git rev-parse --show-toplevel 2>$null }
    if (-not $root) { Stop-Shim "not inside a git repository" }
    $file = Join-Path $root ".workflow-version"
    if (-not (Test-Path -LiteralPath $file)) { Stop-Shim ".workflow-version is missing; it names the engine release to run, such as v1.2.3" }
    $version = [System.IO.File]::ReadAllText($file).TrimEnd()
    if ($version -cnotmatch '^(v[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]{40})$') {
        Stop-Shim ".workflow-version must hold one release, such as v1.2.3, or one full commit id"
    }

    $source = if ($env:WORKFLOW_SOURCE) { $env:WORKFLOW_SOURCE } else { $defaultSource }
    $engines = Join-Path (Get-CacheDir) "engines"
    # Another source can have a different release with the same name.
    if ($source -cne $defaultSource) { $engines = Join-Path $engines (Get-SourceId $source) }
    $engine = Join-Path $engines $version
    $commitFile = Join-Path $engine ".engine-commit"

    if (-not (Test-Path -LiteralPath $commitFile)) {
        [Console]::Error.WriteLine("workflow: downloading engine $version")
        if (-not (Get-Engine $source $version $engine)) { Stop-Shim "could not get engine $version from $source" }
    }
    $env:WORKFLOW_ENGINE_VERSION = "$version ($([System.IO.File]::ReadAllText($commitFile).Substring(0, 12)))"
}

$entry = Join-Path $engine "tools/workflow/workflow.ps1"
if (-not (Test-Path -LiteralPath $entry)) { Stop-Shim "there is no workflow engine in $engine" }
& $entry @args
exit $LASTEXITCODE
