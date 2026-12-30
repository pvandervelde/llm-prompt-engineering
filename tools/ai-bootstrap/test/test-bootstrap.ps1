#!/usr/bin/env pwsh
# End-to-end tests for bootstrap-ai-repo.ps1, run against scratch repositories.
# Kept in step with test-bootstrap.sh. Exit code: 0 if every scenario passes.
$ErrorActionPreference = "Stop"

$sourceRoot = (Resolve-Path (Join-Path $PSScriptRoot "../../..")).Path
$scratch = Join-Path ([System.IO.Path]::GetTempPath()) "bootstrap-ps-$(Get-Random)"
New-Item -ItemType Directory -Path $scratch | Out-Null
$scratch = (Resolve-Path $scratch).Path
$env:GIT_CONFIG_GLOBAL = Join-Path $scratch "gitconfig"
$env:GIT_CONFIG_NOSYSTEM = "1"
git config --global user.email test@test.com
git config --global user.name test
git config --global init.defaultBranch main
git config --global core.autocrlf false

$script:pass = 0; $script:fail = 0
function Assert-Same([string]$Name, $Expected, $Actual) {
    if ("$Expected" -ceq "$Actual") { $script:pass++; Write-Host "  PASS: $Name" }
    else { $script:fail++; Write-Host "  FAIL: $Name"; Write-Host "        expected [$Expected], got [$Actual]" }
}
function Assert-Has([string]$Name, [string]$Text, [string]$Part) {
    if ($Text.Contains($Part)) { Assert-Same $Name y y } else { Assert-Same $Name "text containing: $Part" $Text }
}

# A copy of the framework with its own history. v1.0.0 still copied the engine
# into repositories; v1.1.0 is the first release that is downloaded.
function Add-Text([string]$Path, [string]$Text) { [System.IO.File]::AppendAllText($Path, "$Text`n") }
function Save-Repo([string]$Dir, [string]$Message) { git -C $Dir add -A; git -C $Dir commit -qm $Message }
$fw = Join-Path $scratch "frame work"
$oldFw = Join-Path $scratch "old framework"
New-Item -ItemType Directory -Path "$fw/tools/ai-bootstrap/templates/hooks", "$fw/tools/workflow/lib", "$fw/workflow" | Out-Null
$oldFiles = @("tools/workflow/README.md", "tools/workflow/lib/run.sh", "tools/workflow/lib/state.sh", "tools/workflow/migrate-assertions.ps1",
    "tools/workflow/migrate-assertions.sh", "tools/workflow/workflow.sh", "tools/workflow/workflow.ps1", "tools/workflow/hook.sh", "workflow/pipelines.yml")
foreach ($f in $oldFiles) { Add-Text "$fw/$f" "# old $f" }
foreach ($f in @("pre-commit", "commit-msg")) { Add-Text "$fw/tools/ai-bootstrap/templates/hooks/$f" "# old $f" }
git init -q $fw; Save-Repo $fw "v1"; git -C $fw tag v1.0.0
$oldCommit = git -C $fw rev-parse HEAD
Copy-Item -Recurse -Force $fw $oldFw
Remove-Item -Recurse -Force "$fw/tools", "$fw/workflow"
New-Item -ItemType Directory -Path "$fw/tools/ai-bootstrap", "$fw/tools/workflow", "$fw/workflow" | Out-Null
Copy-Item "$sourceRoot/tools/ai-bootstrap/bootstrap-ai-repo.ps1" "$fw/tools/ai-bootstrap/"
Copy-Item -Recurse "$sourceRoot/tools/ai-bootstrap/templates" "$fw/tools/ai-bootstrap/templates"
Copy-Item "$sourceRoot/tools/workflow/*.*" "$fw/tools/workflow/"
Copy-Item -Recurse "$sourceRoot/tools/workflow/lib" "$fw/tools/workflow/lib"
Copy-Item "$sourceRoot/workflow/pipelines.yml" "$fw/workflow/"
Save-Repo $fw "v2"
$env:WORKFLOW_ENGINE_DIR = $null; $env:WORKFLOW_ENGINE_VERSION = $null
$env:WORKFLOW_SOURCE = $fw
$env:WORKFLOW_CACHE = Join-Path $scratch "cache"

function New-Repo([string]$Name) { $script:repo = Join-Path $scratch $Name; git init -q $script:repo }
$shell = (Get-Process -Id $PID).Path
function Invoke-Boot([string[]]$Options = @(), [string]$From = $script:repo) {
    Push-Location $From
    try {
        $script:out = @(& $shell -NoProfile -File "$fw/tools/ai-bootstrap/bootstrap-ai-repo.ps1" @Options 2>&1 | ForEach-Object { "$_" }) -join "`n"
        $script:code = $LASTEXITCODE
    } finally { Pop-Location }
}
function Get-Changes { return @(git -C $script:repo status --porcelain) -join "|" }
function Get-Text([string]$Path) { return [System.IO.File]::ReadAllText((Join-Path $script:repo $Path)) }
function Get-Files { return @(git -C $script:repo ls-files -co --exclude=.llm/ | Where-Object { $_ -notlike "src/*" -and (Test-Path "$script:repo/$_") }) }
function Join-Sorted([string[]]$Names) { [Array]::Sort($Names, [StringComparer]::Ordinal); return $Names -join " " }
# A repository set up by v1.0.0.
function New-OldRepo([string]$Name) {
    New-Repo $Name
    New-Item -ItemType Directory -Path "$repo/tools/workflow/lib", "$repo/workflow", "$repo/.githooks", "$repo/.claude" | Out-Null
    Copy-Item "$sourceRoot/tools/ai-bootstrap/templates/tech-decisions.yml" "$repo/.tech-decisions.yml"
    Copy-Item "$sourceRoot/tools/ai-bootstrap/templates/claude-settings.json" "$repo/.claude/settings.json"
    $lock = "# comment`nframework $oldCommit`n"
    foreach ($f in $oldFiles + ".githooks/pre-commit" + ".githooks/commit-msg") {
        Copy-Item "$oldFw/$($f.Replace(".githooks/", "tools/ai-bootstrap/templates/hooks/"))" "$repo/$f"
        $lock += "$(git hash-object "$repo/$f") $f`n"
    }
    [System.IO.File]::WriteAllText("$repo/tools/workflow/framework.lock", $lock)
    Save-Repo $repo "setup"
}

try {
    Write-Host "init"
    New-Repo "new repo"
    New-Item -ItemType Directory -Path "$repo/src/app" | Out-Null
    New-Item "$repo/src/app/App.slnx" | Out-Null
    Invoke-Boot
    Assert-Has "01 needs a release that can be downloaded" $out "error: this framework checkout has no release to use (v1.0.0 is too old)"
    Assert-Same "02 and writes nothing without one" "1 ?? src/" "$code $(Get-Changes)"
    git -C $fw tag v1.1.0
    Invoke-Boot -From "$repo/src/app"
    Assert-Same "03 works from a subfolder of a path with spaces" 0 $code
    Assert-Same "04 adds exactly the documented files" ".claude/settings.json .githooks/commit-msg .githooks/pre-commit .githooks/pre-push .tech-decisions.yml .workflow-version AGENTS.md docs/adr/ADR_TEMPLATE.md tools/workflow/hook.sh tools/workflow/workflow.ps1 tools/workflow/workflow.sh True" "$(Join-Sorted (Get-Files)) $(Test-Path "$repo/.llm/tasks.md")"
    Assert-Same "05 starts on the newest release" "v1.1.0`n" (Get-Text ".workflow-version")
    Assert-Has "06 finds a toolchain below the root" (Get-Text ".tech-decisions.yml") "toolchains:`n  default: dotnet`n"
    Assert-Has "07 downloads the engine" $out "OK    engine: this repository uses v1.1.0"
    Assert-Has "08 and ends with what is left to do" $out "FAIL  ci: no CI configuration found"
    Assert-Same "09 turns its hooks on" ".githooks" (git -C $repo config core.hooksPath)
    if ([System.IO.Path]::DirectorySeparatorChar -eq '/') {
        & test -x "$repo/tools/workflow/workflow.sh"
        Assert-Same "10 the installed script is executable" 0 $LASTEXITCODE
    }
    Push-Location $repo
    $next = & $shell -NoProfile -File tools/workflow/workflow.ps1 tasks next
    Pop-Location
    Assert-Has "11 the starter task file is valid" "$next" '"reason":"no-structured-tasks"'
    git -C $repo config core.hooksPath /dev/null; Save-Repo $repo "setup"; git -C $repo config core.hooksPath .githooks
    Invoke-Boot "init"
    Assert-Same "12 a second init changes nothing" "0 " "$code $(Get-Changes)"
    $installed = $repo

    New-Repo "existing"
    Add-Text "$repo/AGENTS.md" "mine"; Add-Text "$repo/.tech-decisions.yml" "languages: [mine]"
    New-Item -ItemType Directory -Path "$repo/.git/hooks" -Force | Out-Null
    Add-Text "$repo/.git/hooks/pre-push" "x"
    Invoke-Boot "init"
    Assert-Same "13 existing settings are kept" "mine`nlanguages: [mine]`n" ((Get-Text "AGENTS.md") + (Get-Text ".tech-decisions.yml"))
    Assert-Same "14 existing git hooks stay in charge" "0  False" "$code $(git -C $repo config core.hooksPath) $(Test-Path "$repo/.githooks")"

    New-Repo "husky"
    git -C $repo config core.hooksPath .husky
    New-Item -ItemType Directory -Path "$repo/tools/workflow" | Out-Null
    Add-Text "$repo/tools/workflow/hook.sh" "mine"
    Invoke-Boot "init"
    Assert-Same "15 init refuses to overwrite a file that is not the framework's" "1 mine`n" "$code $(Get-Text "tools/workflow/hook.sh")"
    Assert-Same "16 and writes nothing else" "?? tools/" (Get-Changes)
    Remove-Item "$repo/tools/workflow/hook.sh"
    Invoke-Boot "init"
    Assert-Same "17 another hooks folder is kept" ".husky" (git -C $repo config core.hooksPath)

    Write-Host "update a repository with a copied engine"
    New-OldRepo "clean"; Add-Text "$repo/tools/workflow/notes.md" "# mine"; Save-Repo $repo "notes"
    [System.IO.File]::WriteAllText("$repo/tools/workflow/README.md", (Get-Text "tools/workflow/README.md").Replace("`n", "`r`n"))
    git -C $repo config core.autocrlf true
    Invoke-Boot "update"
    git -C $repo config core.autocrlf false
    Assert-Same "18 leaves the scripts, the version, the hooks and other files" "0 .claude/settings.json .githooks/commit-msg .githooks/pre-commit .githooks/pre-push .tech-decisions.yml .workflow-version tools/workflow/hook.sh tools/workflow/notes.md tools/workflow/workflow.ps1 tools/workflow/workflow.sh" "$code $(Join-Sorted (Get-Files))"
    Assert-Same "19 no empty folders stay behind" "False False" "$(Test-Path "$repo/tools/workflow/lib") $(Test-Path "$repo/workflow")"
    Assert-Has "20 the engine works" $out "OK    engine: this repository uses v1.1.0"
    Save-Repo $repo "converted"; Invoke-Boot "update"
    Assert-Same "21 a second update changes nothing" "0 " "$code $(Get-Changes)"

    New-OldRepo "unlocked"; Remove-Item "$repo/tools/workflow/framework.lock"; Save-Repo $repo "unlocked"
    Invoke-Boot "update"
    Assert-Same "22 a repository from before framework.lock is recognised" "0 False" "$code $(Test-Path "$repo/tools/workflow/lib")"

    New-OldRepo "edited"
    Add-Text "$repo/tools/workflow/lib/run.sh" "# local"; Save-Repo $repo "local"
    Invoke-Boot "update"
    Assert-Same "23 a changed engine file stops the update before anything is written" "1 " "$code $(Get-Changes)"
    Assert-Has "24 and is named" $out "tools/workflow/lib/run.sh"
    Invoke-Boot "update", "-DiscardLocal"
    Assert-Same "25 -DiscardLocal removes it" "0 False" "$code $(Test-Path "$repo/tools/workflow/lib")"

    New-OldRepo "custom"
    Add-Text "$repo/workflow/pipelines.yml" "# local"; Add-Text "$repo/.githooks/pre-commit" "# local"
    [System.IO.File]::WriteAllText("$repo/.tech-decisions.yml", (Get-Text ".tech-decisions.yml").Replace("`nrun:`n", "`nwalk:`n"))
    [System.IO.File]::WriteAllText("$repo/.claude/settings.json", "{}")
    Save-Repo $repo "local"
    function Get-Mine { return -join (@("workflow/pipelines.yml", ".tech-decisions.yml", ".githooks/pre-commit", ".claude/settings.json") | ForEach-Object { Get-Text $_ }) }
    $before = Get-Mine
    Invoke-Boot "-Force"
    Assert-Same "26 customised files are kept, also with the old -Force" $before (Get-Mine)
    Assert-Has "27 and named" $out "kept     workflow/pipelines.yml (yours; it is used instead of the engine's)"
    Assert-Has "28 so is a hook" $out "kept     .githooks/pre-commit (yours; it differs from the framework's)"
    Assert-Has "29 a settings block the engine needs is reported" $out "missing  run: in .tech-decisions.yml"
    Assert-Has "30 missing Claude Code hooks are reported, not added" $out "missing  the workflow's hooks in .claude/settings.json"

    New-OldRepo "nohooks"; Remove-Item -Recurse -Force "$repo/.githooks"; Save-Repo $repo "local"
    Invoke-Boot "update"
    Assert-Same "31 removed hooks are not put back" "False" (Test-Path "$repo/.githooks")

    New-OldRepo "linkedlib"; Remove-Item -Recurse "$repo/tools/workflow/lib"
    $linked = $true
    try { New-Item -ItemType SymbolicLink -Path "$repo/tools/workflow/lib" -Target "$oldFw/tools/workflow/lib" | Out-Null } catch { $linked = $false }
    if ($linked) {
        Invoke-Boot "update"
        Assert-Has "32 nothing is removed through a symlink" "$code $out $(Test-Path "$oldFw/tools/workflow/lib/run.sh")" "1 error: refusing to follow symlink: tools/workflow/lib True"
    } else { Write-Host "  SKIP: 32, this account cannot create symlinks" }

    Write-Host "update a repository that downloads the engine"
    $repo = $installed
    Remove-Item "$repo/.githooks/pre-push"; git -C $repo config core.hooksPath /dev/null; Save-Repo $repo "without pre-push"
    Add-Text "$fw/tools/ai-bootstrap/templates/shim/workflow.sh" "# v3"; Add-Text "$fw/tools/ai-bootstrap/templates/hooks/pre-commit" "# v3"
    Save-Repo $fw "v3"; git -C $fw tag v1.2.0
    Invoke-Boot "update"
    Assert-Same "33 scripts and hooks are updated, the version and a removed hook are not" "0  M .githooks/pre-commit| M tools/workflow/workflow.sh" "$code $(Get-Changes)"
    Assert-Has "34 doctor sees scripts that don't belong to the engine" $out "WARN  engine: tools/workflow/workflow.sh differs"
    [System.IO.File]::WriteAllText("$repo/.workflow-version", "v1.2.0`n"); Save-Repo $repo "v1.2.0"
    git -C $fw checkout -q v1.1.0
    Invoke-Boot "update"
    Assert-Same "35 an older framework checkout is refused" "1 " "$code $(Get-Changes)"
    Assert-Has "36 and says why" $out "older than the version this repository uses"
    git -C $fw checkout -q main
    Add-Text "$repo/tools/workflow/hook.sh" "# local"
    Invoke-Boot "update"
    Assert-Has "37 a changed script stops the update" "$code $out" "1 These workflow files have local changes"

    Write-Host "safety"
    Invoke-Boot "init" -From $scratch
    Assert-Has "38 refuses outside a git repository" "$code $out" "1 error: not in a git repository"
    Invoke-Boot "init" -From $fw
    Assert-Has "39 refuses to run on the framework itself" "$code $out" "1 error: this is the framework's own repository"
    New-Repo "linked"
    Add-Text "$scratch/secret" "secret"
    Remove-Item "$fw/tools/ai-bootstrap/templates/shim/hook.sh"
    $linked = $true
    try { New-Item -ItemType SymbolicLink -Path "$fw/tools/ai-bootstrap/templates/shim/hook.sh" -Target "$scratch/secret" | Out-Null } catch { $linked = $false }
    if ($linked) {
        Invoke-Boot "init"
        Assert-Has "40 never follows a symlink in the framework" "$code $out" "1 error: refusing to follow symlink"
        Assert-Same "41 and writes nothing" "" (Get-Changes)
    } else { Write-Host "  SKIP: 40-41, this account cannot create symlinks" }
} finally {
    Remove-Item -Recurse -Force $scratch -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "=== Results: $($script:pass) passed, $($script:fail) failed ==="
if ($script:fail -gt 0) { exit 1 }
exit 0
