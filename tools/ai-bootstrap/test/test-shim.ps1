#!/usr/bin/env pwsh
# End-to-end tests for templates/shim/workflow.ps1, with a local repository as
# the source of the engine. Kept in step with test-shim.sh, except for the hooks,
# which always run in Bash. Exit code: 0 if every scenario passes.
$ErrorActionPreference = "Stop"

$sourceRoot = (Resolve-Path (Join-Path $PSScriptRoot "../../..")).Path
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) "shim-ps-$(Get-Random)"
New-Item -ItemType Directory -Path $scratch | Out-Null
$scratch = (Resolve-Path $scratch).Path
$env:GIT_CONFIG_GLOBAL = Join-Path $scratch "gitconfig"
$env:GIT_CONFIG_NOSYSTEM = "1"
git config --global user.email test@test.com
git config --global user.name test
git config --global init.defaultBranch main
git config --global core.autocrlf false
$env:WORKFLOW_ENGINE_DIR = $null; $env:WORKFLOW_ENGINE_VERSION = $null; $env:XDG_CACHE_HOME = $null

$script:pass = 0; $script:fail = 0
function Assert-Same([string]$Name, $Expected, $Actual) {
    if ("$Expected" -ceq "$Actual") { $script:pass++; Write-Host "  PASS: $Name" }
    else { $script:fail++; Write-Host "  FAIL: $Name"; Write-Host "        expected [$Expected], got [$Actual]" }
}
function Assert-Has([string]$Name, [string]$Text, [string]$Part) {
    if ($Text.Contains($Part)) { Assert-Same $Name y y } else { Assert-Same $Name "text containing: $Part" $Text }
}

# An engine that says which one it is, what it was given and where it runs.
function Set-Engine([string]$Dir, [string]$Name) {
    New-Item -ItemType Directory -Path "$Dir/tools/workflow" -Force | Out-Null
    @"
param([Parameter(Position = 0)][string]`$Command, [Parameter(ValueFromRemainingArguments = `$true)][string[]]`$Rest)
"$Name [`$Command|`$(`$Rest -join '|')] `$(Split-Path -Leaf (Get-Location)) index=`$env:GIT_INDEX_FILE"
if (`$Command -eq "fail") { exit 7 }
exit 0
"@ | Set-Content "$Dir/tools/workflow/workflow.ps1"
    git -C $Dir add -A; git -C $Dir commit -qm $Name
}
$shell = (Get-Process -Id $PID).Path
function Set-Version([string]$Text) { [System.IO.File]::WriteAllText("$repo/.workflow-version", $Text) }
function Invoke-Shim([string[]]$Options, [string]$From = $repo) {
    Push-Location $From
    try {
        $script:out = @(& $shell -NoProfile -File "$repo/tools/workflow/workflow.ps1" @Options 2>"$scratch/err") -join "`n"
        $script:code = $LASTEXITCODE
        $script:err = "$(Get-Content "$scratch/err" -Raw)"
    } finally { Pop-Location }
}
function Get-Cached([string]$Filter) { return @(Get-ChildItem $env:WORKFLOW_CACHE -Recurse -Force -Filter $Filter) }

try {
    $fw = "$scratch/framework"
    git init -q $fw
    Set-Engine $fw "one"; git -C $fw tag v1.0.0
    Set-Engine $fw "two"; git -C $fw tag -a v1.10.0 -m "an annotated tag"
    Set-Engine $fw "three"; $unreleased = git -C $fw rev-parse HEAD
    git clone -q --bare $fw "$scratch/source.git"
    $env:WORKFLOW_SOURCE = "$scratch/source.git"
    $env:WORKFLOW_CACHE = "$scratch/the cache"

    $repo = "$scratch/my repo"
    git init -q $repo
    New-Item -ItemType Directory -Path "$repo/tools/workflow", "$repo/sub" | Out-Null
    Copy-Item "$sourceRoot/tools/ai-bootstrap/templates/shim/*" "$repo/tools/workflow/"

    Write-Host "versions"
    Set-Version "v1.0.0`n"; Invoke-Shim "check", "--only", "a b"
    Assert-Same "01 runs the release that is named" "0 one [check|--only|a b] my repo index=" "$code $out"
    Assert-Has "02 and says that it downloads it" $err "workflow: downloading engine v1.0.0"
    Invoke-Shim "fail"; Assert-Same "03 the engine's exit code is kept" 7 $code
    Invoke-Shim "x" -From "$repo/sub"
    Assert-Same "04 the engine runs where it was called, without downloading again" "one [x|] sub index= " "$out $err"
    Set-Version "v1.10.0`r`n"; Invoke-Shim "x"; Assert-Same "05 an annotated tag, and Windows line endings" "0 two [x|] my repo index=" "$code $out"
    Set-Version $unreleased; Invoke-Shim "x"; Assert-Same "06 a full commit id" "0 three [x|] my repo index=" "$code $out"
    $results = ""
    # Fewer than in test-shim.sh, because each needs a new process.
    foreach ($bad in @("", "latest", "v1.0.0-rc.1", "v1.0.0`nv1.10.0")) { Set-Version $bad; Invoke-Shim "x"; $results += $code }
    Assert-Same "07 anything else is refused" "1111" $results
    Assert-Has "08 with JSON on stdout" $out '{"error":".workflow-version must hold one release'
    Remove-Item -Force "$repo/.workflow-version"; Invoke-Shim "x"
    Assert-Has "09 so is a missing file" "$code $out" '1 {"error":".workflow-version is missing'

    Write-Host "cache"
    Move-Item "$scratch/source.git" "$scratch/gone.git"
    Set-Version "v1.0.0`n"; Invoke-Shim "x"; Assert-Same "10 a cached engine needs no source" "0 one [x|] my repo index=" "$code $out"
    Set-Version "v1.11.0`n"; Invoke-Shim "x"
    Assert-Has "11 no other version is used instead" "$code $out" '1 {"error":"could not get engine v1.11.0 from'
    Move-Item "$scratch/gone.git" "$scratch/source.git"
    Assert-Same "14 a failed download leaves nothing behind" 0 (Get-Cached ".new.*").Count
    git init -q "$scratch/fork"; Set-Engine "$scratch/fork" "fork"; git -C "$scratch/fork" tag v1.0.0
    Set-Version "v1.0.0`n"
    $env:WORKFLOW_SOURCE = "$scratch/fork"; Invoke-Shim "x"
    Assert-Same "15 the same release of another source is kept apart" "fork [x|] my repo index=" $out
    $forkId = "$scratch/fork" | ForEach-Object { [System.IO.File]::WriteAllText("$scratch/id", $_); git hash-object "$scratch/id" }
    Assert-Same "15a in the same folder as workflow.sh uses" "True" (Test-Path "$env:WORKFLOW_CACHE/engines/$forkId/v1.0.0")
    $env:WORKFLOW_SOURCE = "$scratch/source.git"; Invoke-Shim "x"
    Assert-Same "16 in both directions" "one [x|] my repo index=" $out
    Remove-Item -Recurse -Force $env:WORKFLOW_CACHE
    $runs = @(1..4 | ForEach-Object {
        Start-Process $shell -ArgumentList "-NoProfile", "-File", "tools/workflow/workflow.ps1", "x" -WorkingDirectory $repo `
            -RedirectStandardOutput "$scratch/par.$_" -RedirectStandardError "$scratch/parerr.$_" -PassThru })
    $runs | Wait-Process
    $texts = @(1..4 | ForEach-Object { "$(Get-Content "$scratch/par.$_" -Raw)".Trim() } | Select-Object -Unique)
    Assert-Same "17 parallel first runs all work" "one [x|] my repo index=" ($texts -join "; ")
    Assert-Same "18 and leave one complete engine" "1 0" "$((Get-Cached ".engine-commit").Count) $((Get-Cached ".new.*").Count)"
    $env:WORKFLOW_ENGINE_DIR = $fw; Invoke-Shim "x"
    Assert-Same "19 WORKFLOW_ENGINE_DIR runs a checkout as it is" "three [x|] my repo index=" $out
    $env:WORKFLOW_ENGINE_DIR = $scratch; Invoke-Shim "x"
    Assert-Has "20 and says when there is no engine in it" $out '{"error":"there is no workflow engine in'
    $env:WORKFLOW_ENGINE_DIR = $null
    Invoke-Shim "x" -From $scratch
    Assert-Same "21 outside a repository it stops" '{"error":"not inside a git repository"}' $out

    Write-Host "git's variables"
    Remove-Item -Recurse -Force $env:WORKFLOW_CACHE
    $env:GIT_INDEX_FILE = "$repo/.git/other-index"
    try { Invoke-Shim "x" } finally { $env:GIT_INDEX_FILE = $null }
    Assert-Same "22 the engine sees them, the download doesn't" "0 one [x|] my repo index=$repo/.git/other-index False" "$code $out $(Test-Path "$repo/.git/other-index")"
} finally {
    Set-Location $sourceRoot
    Remove-Item -Recurse -Force $scratch -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "=== Results: $($script:pass) passed, $($script:fail) failed ==="
if ($script:fail -gt 0) { exit 1 }
exit 0
