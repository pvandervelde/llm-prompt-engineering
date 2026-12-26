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

# A copy of the framework with its own history, so versions can move forward.
$fw = Join-Path $scratch "frame work"
New-Item -ItemType Directory -Path "$fw/tools/ai-bootstrap", "$fw/tools/workflow", "$fw/workflow" | Out-Null
Copy-Item "$sourceRoot/tools/ai-bootstrap/bootstrap-ai-repo.ps1" "$fw/tools/ai-bootstrap/"
Copy-Item -Recurse "$sourceRoot/tools/ai-bootstrap/templates" "$fw/tools/ai-bootstrap/templates"
Copy-Item "$sourceRoot/tools/workflow/*.*" "$fw/tools/workflow/"
Copy-Item -Recurse "$sourceRoot/tools/workflow/lib" "$fw/tools/workflow/lib"
Copy-Item "$sourceRoot/workflow/pipelines.yml" "$fw/workflow/"
function Save-Repo([string]$Dir, [string]$Message) { git -C $Dir add -A; git -C $Dir commit -qm $Message }
git init -q $fw; Save-Repo $fw "v1"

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
function Add-Text([string]$Path, [string]$Text) { [System.IO.File]::AppendAllText($Path, "$Text`n") }

try {
    Write-Host "init"
    New-Repo "new repo"
    New-Item -ItemType Directory -Path "$repo/src/app" | Out-Null
    New-Item "$repo/src/app/App.slnx" | Out-Null
    Invoke-Boot -From "$repo/src/app"
    Assert-Same "01 works from a subfolder of a path with spaces" 0 $code
    $engine = @(git -C $fw ls-files tools/workflow)
    $names = [string[]]@(git -C $repo ls-files -co | Where-Object { $_ -notlike "src/*" -and $engine -cnotcontains $_ })
    [Array]::Sort($names, [StringComparer]::Ordinal)
    Assert-Same "02 adds exactly the documented files" ".claude/settings.json .githooks/commit-msg .githooks/pre-commit .githooks/pre-push .llm/tasks.md .tech-decisions.yml AGENTS.md docs/adr/ADR_TEMPLATE.md tools/workflow/framework.lock workflow/pipelines.yml" ($names -join " ")
    Assert-Has "03 finds a toolchain below the root" (Get-Text ".tech-decisions.yml") "toolchains:`n  default: dotnet`n"
    Assert-Has "04 ends with what is left to do" $out "FAIL  ci: no CI configuration found"
    Assert-Same "05 turns its hooks on" ".githooks" (git -C $repo config core.hooksPath)
    if ([System.IO.Path]::DirectorySeparatorChar -eq '/') {
        & test -x "$repo/tools/workflow/workflow.sh"
        Assert-Same "06 the installed engine is executable" 0 $LASTEXITCODE
    }
    Push-Location $repo
    $next = & $shell -NoProfile -File tools/workflow/workflow.ps1 tasks next
    Pop-Location
    Assert-Has "07 the starter task file is valid" "$next" '"reason":"no-structured-tasks"'
    git -C $repo config core.hooksPath /dev/null; Save-Repo $repo "setup"; git -C $repo config core.hooksPath .githooks
    Invoke-Boot "init"
    Assert-Same "08 a second init changes nothing" "0 " "$code $(Get-Changes)"

    New-Repo "existing"
    Add-Text "$repo/AGENTS.md" "mine"; Add-Text "$repo/.tech-decisions.yml" "languages: [mine]"
    New-Item -ItemType Directory -Path "$repo/.git/hooks" -Force | Out-Null
    Add-Text "$repo/.git/hooks/pre-push" "x"
    Invoke-Boot "init"
    Assert-Same "09 existing settings are kept" "mine`nlanguages: [mine]`n" ((Get-Text "AGENTS.md") + (Get-Text ".tech-decisions.yml"))
    Assert-Same "10 existing git hooks stay in charge" "0  False" "$code $(git -C $repo config core.hooksPath) $(Test-Path "$repo/.githooks")"

    New-Repo "husky"
    git -C $repo config core.hooksPath .husky
    New-Item -ItemType Directory -Path "$repo/tools/workflow" | Out-Null
    Add-Text "$repo/tools/workflow/README.md" "mine"
    Invoke-Boot "init"
    Assert-Same "11 init refuses to overwrite a file that is not the framework's" "1 mine`n" "$code $(Get-Text "tools/workflow/README.md")"
    Assert-Same "12 and writes nothing else" "?? tools/" (Get-Changes)
    Remove-Item "$repo/tools/workflow/README.md"
    Invoke-Boot "init"
    Assert-Same "13 another hooks folder is kept" ".husky" (git -C $repo config core.hooksPath)

    Write-Host "update"
    New-Repo "old"
    Invoke-Boot "init"
    git -C $repo config core.hooksPath /dev/null; Save-Repo $repo "setup"
    $old = $repo
    foreach ($copy in @("unlocked", "edited", "custom")) { Copy-Item -Recurse -Force $old (Join-Path $scratch $copy) }
    $v1 = git -C $fw rev-parse HEAD
    Add-Text "$fw/tools/workflow/workflow.sh" "# v2"; Add-Text "$fw/workflow/pipelines.yml" "# v2"
    Add-Text "$fw/tools/ai-bootstrap/templates/hooks/pre-commit" "# v2"; Add-Text "$fw/tools/workflow/lib/new.sh" "# new"
    Save-Repo $fw "v2"
    Invoke-Boot "update"
    Assert-Same "14 unchanged files are updated, new ones added, nothing else touched" "0  M .githooks/pre-commit| M tools/workflow/framework.lock| M tools/workflow/workflow.sh| M workflow/pipelines.yml|?? tools/workflow/lib/new.sh" "$code $(Get-Changes)"

    $repo = Join-Path $scratch "unlocked"
    Remove-Item "$repo/tools/workflow/framework.lock"
    Invoke-Boot "update"
    Assert-Has "15 a repository from before framework.lock is recognised" $out "updated  tools/workflow/workflow.sh"

    $repo = Join-Path $scratch "edited"
    Add-Text "$repo/tools/workflow/lib/run.sh" "# local"; Save-Repo $repo "local"
    Invoke-Boot "update"
    Assert-Same "16 a changed engine file stops the update before anything is written" "1 " "$code $(Get-Changes)"
    Assert-Has "17 and is named" $out "tools/workflow/lib/run.sh"
    Invoke-Boot "update", "-DiscardLocal"
    Assert-Same "18 -DiscardLocal replaces it" "0 False" "$code $((Get-Text "tools/workflow/lib/run.sh").Contains("# local"))"

    $repo = Join-Path $scratch "custom"
    Add-Text "$repo/workflow/pipelines.yml" "# local"
    [System.IO.File]::WriteAllText("$repo/.tech-decisions.yml", (Get-Text ".tech-decisions.yml").Replace("`nrun:`n", "`nwalk:`n"))
    Remove-Item -Recurse -Force "$repo/.githooks"
    Save-Repo $repo "local"
    $before = (Get-Text "workflow/pipelines.yml") + (Get-Text ".tech-decisions.yml")
    Invoke-Boot "-Force"
    Assert-Same "19 customised files are kept, also with the old -Force" $before ((Get-Text "workflow/pipelines.yml") + (Get-Text ".tech-decisions.yml"))
    Assert-Has "20 a framework change to a customised file is reported" $out "workflow/pipelines.yml (yours, but the framework's version changed"
    Assert-Has "21 a settings block the engine needs is reported" $out "missing  run: in .tech-decisions.yml"
    Assert-Same "22 removed hooks are not put back" "False" (Test-Path "$repo/.githooks")
    Invoke-Boot "update"
    Assert-Has "23 the same change is reported only once" $out "the framework's version has not changed"

    $repo = $old; Save-Repo $repo "v2"
    [System.IO.File]::WriteAllText("$repo/tools/workflow/workflow.ps1", (Get-Text "tools/workflow/workflow.ps1").Replace("`n", "`r`n"))
    git -C $repo config core.autocrlf true
    Invoke-Boot "update"
    Assert-Same "24 Windows line endings are not a local change" 0 $code
    git -C $repo config core.autocrlf false; git -C $repo checkout -q -- .
    git -C $fw checkout -q $v1
    Invoke-Boot "update"
    Assert-Same "25 an older framework checkout is refused" "1 " "$code $(Get-Changes)"
    Assert-Has "26 and says why" $out "older than the version this repository uses"
    git -C $fw checkout -q main

    # The version before pre-push existed: its files and its lock lack that hook.
    New-Repo "hooks"; Invoke-Boot "init"
    Remove-Item "$repo/.githooks/pre-push"
    $lock = @(Get-Content "$repo/tools/workflow/framework.lock" | Where-Object { $_ -notlike "*pre-push" })
    [System.IO.File]::WriteAllText("$repo/tools/workflow/framework.lock", ($lock -join "`n") + "`n")
    [System.IO.File]::WriteAllText("$repo/.claude/settings.json", "{}")
    Invoke-Boot "update"
    Assert-Same "27 a hook that is new in the framework is added" "True" (Test-Path "$repo/.githooks/pre-push")
    Assert-Has "28 missing Claude Code hooks are reported, not added" "$out $(Get-Text ".claude/settings.json")" "missing  the workflow's hooks in .claude/settings.json"
    Remove-Item "$repo/.githooks/pre-push"
    Invoke-Boot "update"; Invoke-Boot "update"
    Assert-Same "29 a hook that was removed is not put back" "False" (Test-Path "$repo/.githooks/pre-push")

    Write-Host "safety"
    Invoke-Boot "init" -From $scratch
    Assert-Has "30 refuses outside a git repository" "$code $out" "1 error: not in a git repository"
    Invoke-Boot "init" -From $fw
    Assert-Has "31 refuses to run on the framework itself" "$code $out" "1 error: this is the framework's own repository"
    New-Repo "linked"
    Add-Text "$scratch/secret" "secret"
    $linked = $true
    try { New-Item -ItemType SymbolicLink -Path "$fw/tools/workflow/lib/link.sh" -Target "$scratch/secret" | Out-Null } catch { $linked = $false }
    if ($linked) {
        Invoke-Boot "init"
        Assert-Has "32 never follows a symlink in the framework" "$code $out" "1 error: refusing to follow symlink"
        Assert-Same "33 and writes nothing" "" (Get-Changes)
    } else { Write-Host "  SKIP: 32-33, this account cannot create symlinks" }
} finally {
    Remove-Item -Recurse -Force $scratch -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "=== Results: $($script:pass) passed, $($script:fail) failed ==="
if ($script:fail -gt 0) { exit 1 }
exit 0
